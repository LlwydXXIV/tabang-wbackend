-- Route in-app feedback to an active chapter staff account.
-- The hosted chapter_settings row does not yet have a dedicated chapter
-- account id, so use the first verified staff/admin profile as the inbox.
CREATE OR REPLACE FUNCTION public.submit_chapter_feedback(
  p_category text,
  p_message text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_support_user_id uuid;
  v_thread_id uuid;
  v_message text := NULLIF(btrim(p_message), '');
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  IF p_category IS NULL OR p_category NOT IN (
    'System issue',
    'Data correction',
    'Feedback or suggestion',
    'Report a problem'
  ) THEN
    RAISE EXCEPTION 'invalid_feedback_category';
  END IF;

  IF v_message IS NULL OR length(v_message) < 5 OR length(v_message) > 3900 THEN
    RAISE EXCEPTION 'invalid_feedback_message';
  END IF;

  SELECT p.id
    INTO v_support_user_id
  FROM public.profiles AS p
  WHERE p.id <> v_actor
    AND p.role IN ('staff'::public.user_role, 'admin'::public.user_role)
    AND p.status = 'verified'::public.account_status
    AND p.deleted_at IS NULL
  ORDER BY
    CASE WHEN p.role = 'admin'::public.user_role THEN 0 ELSE 1 END,
    p.created_at ASC
  LIMIT 1;

  IF v_support_user_id IS NULL THEN
    RAISE EXCEPTION 'support_not_available';
  END IF;

  v_thread_id := public.get_or_create_thread(
    v_support_user_id,
    '[' || p_category || '] ' || v_message
  );

  RETURN v_thread_id;
END;
$$;

REVOKE ALL ON FUNCTION public.submit_chapter_feedback(text, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_chapter_feedback(text, text)
  TO authenticated;
