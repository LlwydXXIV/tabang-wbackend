-- Participant-owned message editing/deletion and per-user direct-thread hiding.

ALTER TABLE public.chat_messages
  ADD COLUMN IF NOT EXISTS edited_at timestamptz;

CREATE OR REPLACE FUNCTION public.edit_own_chat_message(
  p_message_id uuid,
  p_text text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_message public.chat_messages;
  v_flag public.moderation_flag := 'clean'::public.moderation_flag;
  v_reason text;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF p_message_id IS NULL OR p_text IS NULL
     OR length(btrim(p_text)) NOT BETWEEN 1 AND 4000 THEN
    RAISE EXCEPTION 'invalid_message';
  END IF;

  SELECT message.*
  INTO v_message
  FROM public.chat_messages AS message
  WHERE message.id = p_message_id
    AND message.sender_id = v_actor
    AND message.sent_as_chapter IS NOT TRUE
    AND message.deleted_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'message_not_found_or_not_editable';
  END IF;
  IF NOT public.is_chat_thread_member(v_message.thread_id) THEN
    RAISE EXCEPTION 'not_thread_member';
  END IF;

  SELECT classified.flag, classified.reason
  INTO v_flag, v_reason
  FROM public.classify_message(btrim(p_text)) AS classified;

  UPDATE public.chat_messages
  SET text = btrim(p_text),
      edited_at = now(),
      flag = coalesce(v_flag, 'clean'::public.moderation_flag),
      flag_reason = v_reason
  WHERE id = p_message_id;

  UPDATE public.chat_threads
  SET updated_at = now()
  WHERE id = v_message.thread_id;

  RETURN true;
END;
$function$;

ALTER FUNCTION public.edit_own_chat_message(uuid,text) OWNER TO postgres;
REVOKE ALL PRIVILEGES ON FUNCTION public.edit_own_chat_message(uuid,text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.edit_own_chat_message(uuid,text)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.delete_own_chat_message(
  p_message_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_message public.chat_messages;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT message.*
  INTO v_message
  FROM public.chat_messages AS message
  WHERE message.id = p_message_id
    AND message.sender_id = v_actor
    AND message.sent_as_chapter IS NOT TRUE
    AND message.deleted_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'message_not_found_or_not_deletable';
  END IF;
  IF NOT public.is_chat_thread_member(v_message.thread_id) THEN
    RAISE EXCEPTION 'not_thread_member';
  END IF;

  UPDATE public.chat_messages
  SET deleted_at = now()
  WHERE id = p_message_id;

  UPDATE public.chat_threads
  SET updated_at = now()
  WHERE id = v_message.thread_id;

  RETURN true;
END;
$function$;

ALTER FUNCTION public.delete_own_chat_message(uuid) OWNER TO postgres;
REVOKE ALL PRIVILEGES ON FUNCTION public.delete_own_chat_message(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.delete_own_chat_message(uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.hide_direct_chat_thread(
  p_thread_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_kind public.thread_kind;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT thread.kind
  INTO v_kind
  FROM public.chat_threads AS thread
  WHERE thread.id = p_thread_id
    AND public.is_chat_thread_member(thread.id)
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'thread_not_found_or_not_member';
  END IF;
  IF v_kind <> 'direct'::public.thread_kind THEN
    RAISE EXCEPTION 'only_direct_conversations_can_be_hidden';
  END IF;

  DELETE FROM public.chat_thread_members
  WHERE thread_id = p_thread_id
    AND user_id = v_actor;

  RETURN FOUND;
END;
$function$;

ALTER FUNCTION public.hide_direct_chat_thread(uuid) OWNER TO postgres;
REVOKE ALL PRIVILEGES ON FUNCTION public.hide_direct_chat_thread(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hide_direct_chat_thread(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
