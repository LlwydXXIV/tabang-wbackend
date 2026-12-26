-- Permit the explicit staff-only restore RPC to make the one transition
-- that the rejected-request read-only trigger otherwise blocks.
CREATE OR REPLACE FUNCTION public.guard_rejected_request_read_only()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF OLD.status = 'rejected'::public.request_status THEN
    IF current_setting('tabang.restore_rejected_request', true) = 'on'
       AND auth.uid() IS NOT NULL
       AND public.is_staff()
       AND NEW.status = 'pending_review'::public.request_status THEN
      RETURN NEW;
    END IF;

    IF NEW.status NOT IN (
      'rejected'::public.request_status,
      'pending_review'::public.request_status
    ) THEN
      RAISE EXCEPTION 'request_rejected_read_only';
    END IF;

    IF NEW.status = 'rejected'::public.request_status
       AND (to_jsonb(NEW) - 'updated_at')
           IS DISTINCT FROM (to_jsonb(OLD) - 'updated_at')
    THEN
      RAISE EXCEPTION 'request_rejected_read_only';
    END IF;

    IF NEW.status = 'pending_review'::public.request_status
       AND (to_jsonb(NEW) - 'status' - 'updated_at' - 'reviewed_by' - 'review_note')
           IS DISTINCT FROM
           (to_jsonb(OLD) - 'status' - 'updated_at' - 'reviewed_by' - 'review_note')
    THEN
      RAISE EXCEPTION 'request_rejected_read_only';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.undo_reject_request(
  p_request_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_actor_name text;
  v_request public.requests;
BEGIN
  IF v_actor_id IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'staff_only';
  END IF;

  SELECT request.*
  INTO v_request
  FROM public.requests AS request
  WHERE request.id = p_request_id
    AND request.deleted_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'request_not_found';
  END IF;

  IF v_request.status <> 'rejected'::public.request_status THEN
    RAISE EXCEPTION 'request_not_rejected';
  END IF;

  SELECT coalesce(
    nullif(btrim(profile.full_name), ''),
    nullif(btrim(profile.alias), ''),
    'Chapter staff'
  )
  INTO v_actor_name
  FROM public.profiles AS profile
  WHERE profile.id = v_actor_id
    AND profile.deleted_at IS NULL
    AND profile.status <> 'suspended'::public.account_status;

  IF v_actor_name IS NULL THEN
    RAISE EXCEPTION 'staff_account_unavailable';
  END IF;

  -- This transaction-local flag is only set after the staff check and only
  -- around the status update below. Ordinary updates remain read-only.
  PERFORM set_config('tabang.restore_rejected_request', 'on', true);

  UPDATE public.requests
  SET status = 'pending_review'::public.request_status,
      reviewed_by = NULL,
      review_note = NULL,
      updated_at = now()
  WHERE id = p_request_id;

  PERFORM set_config('tabang.restore_rejected_request', 'off', true);

  INSERT INTO public.request_status_history (
    request_id, from_status, to_status, actor_id, reason
  ) VALUES (
    p_request_id,
    'rejected'::public.request_status,
    'pending_review'::public.request_status,
    v_actor_id,
    'Reopened by ' || v_actor_name
  );

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, summary, metadata
  ) VALUES (
    'request_reopened'::public.activity_kind,
    v_actor_id,
    v_request.requester_id,
    'Restored rejected request '
      || coalesce(v_request.legacy_id, v_request.id::text)
      || ' to the review queue',
    jsonb_build_object('request_id', p_request_id)
  );

  INSERT INTO public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) VALUES (
    v_request.requester_id,
    'request'::public.notification_kind,
    CASE
      WHEN v_request.scheduled_for IS NOT NULL THEN 'Booked slot restored'
      ELSE 'Blood request restored'
    END,
    v_actor_name ||
      CASE
        WHEN v_request.scheduled_for IS NOT NULL
          THEN ' restored your previously rejected booked slot. '
        ELSE ' restored your previously rejected blood request. '
      END
      || 'Your request is back in the chapter review queue.',
    'requests',
    p_request_id
  );

  RETURN true;
END;
$function$;

ALTER FUNCTION public.undo_reject_request(uuid) OWNER TO postgres;
REVOKE ALL PRIVILEGES
  ON FUNCTION public.undo_reject_request(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.undo_reject_request(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
