-- Notify requesters when a request is rejected and provide a controlled
-- staff/admin action to restore a rejected request to the review queue.

CREATE OR REPLACE FUNCTION public.reject_request(
  p_request_id uuid,
  p_reason text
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

  IF nullif(btrim(coalesce(p_reason, '')), '') IS NULL THEN
    RAISE EXCEPTION 'reason_required';
  END IF;
  IF length(btrim(p_reason)) > 1000 THEN
    RAISE EXCEPTION 'rejection_reason_too_long';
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

  IF v_request.status NOT IN (
    'pending_review'::public.request_status,
    'open'::public.request_status,
    'matched'::public.request_status
  ) THEN
    RAISE EXCEPTION 'cannot_reject';
  END IF;

  SELECT coalesce(
    nullif(btrim(profile.full_name), ''),
    nullif(btrim(profile.alias), ''),
    'Chapter staff'
  )
  INTO v_actor_name
  FROM public.profiles AS profile
  WHERE profile.id = v_actor_id
    AND profile.deleted_at IS NULL;

  v_actor_name := coalesce(v_actor_name, 'Chapter staff');

  WITH released AS (
    UPDATE public.request_units
    SET released_at = now(),
        released_by = v_actor_id
    WHERE request_id = p_request_id
      AND released_at IS NULL
    RETURNING barcode
  )
  UPDATE public.blood_units AS unit
  SET status = CASE
        WHEN unit.expires_on <= now()
          THEN 'expired'::public.unit_status
        ELSE 'available'::public.unit_status
      END,
      reserved_by = NULL,
      reservation_note = NULL,
      reserved_at = NULL
  WHERE unit.barcode IN (SELECT barcode FROM released)
    AND unit.status = 'reserved'::public.unit_status
    AND unit.reserved_by = v_request.requester_id;

  UPDATE public.request_responses
  SET status = 'declined'::public.response_status,
      updated_at = now()
  WHERE request_id = p_request_id
    AND status IN (
      'pending'::public.response_status,
      'selected'::public.response_status
    );

  UPDATE public.requests
  SET status = 'rejected'::public.request_status,
      reviewed_by = v_actor_id,
      review_note = btrim(p_reason),
      updated_at = now()
  WHERE id = p_request_id;

  INSERT INTO public.request_status_history (
    request_id, from_status, to_status, actor_id, reason
  ) VALUES (
    p_request_id,
    v_request.status,
    'rejected'::public.request_status,
    v_actor_id,
    btrim(p_reason)
  );

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, summary, metadata
  ) VALUES (
    'request_rejected'::public.activity_kind,
    v_actor_id,
    v_request.requester_id,
    'Rejected request ' || coalesce(v_request.legacy_id, v_request.id::text)
      || ': ' || btrim(p_reason),
    jsonb_build_object('request_id', p_request_id)
  );

  -- The status-change trigger has already inserted one notification. Update
  -- that row with the reason and booked-slot context instead of creating a
  -- duplicate alert. Keep a fallback for suspended/deleted recipient profiles
  -- that the generic trigger intentionally skips.
  UPDATE public.notifications
  SET kind = 'request'::public.notification_kind,
      title = CASE
        WHEN v_request.scheduled_for IS NOT NULL THEN 'Booked slot rejected'
        ELSE 'Blood request rejected'
      END,
      body = v_actor_name ||
        CASE
          WHEN v_request.scheduled_for IS NOT NULL
            THEN ' rejected your booked slot for request '
          ELSE ' rejected your blood request '
        END ||
        coalesce(v_request.legacy_id, v_request.id::text)
        || '. Reason: ' || btrim(p_reason)
        || '. This request is now closed and read-only. Contact the chapter if you need it reviewed again.'
  WHERE user_id = v_request.requester_id
    AND entity_table = 'requests'
    AND entity_id = p_request_id
    AND title = 'Blood request needs changes'
    AND created_at >= transaction_timestamp();

  IF NOT FOUND THEN
    INSERT INTO public.notifications (
      user_id, kind, title, body, entity_table, entity_id
    ) VALUES (
      v_request.requester_id,
      'request'::public.notification_kind,
      CASE
        WHEN v_request.scheduled_for IS NOT NULL THEN 'Booked slot rejected'
        ELSE 'Blood request rejected'
      END,
      v_actor_name ||
        CASE
          WHEN v_request.scheduled_for IS NOT NULL
            THEN ' rejected your booked slot for request '
          ELSE ' rejected your blood request '
        END ||
        coalesce(v_request.legacy_id, v_request.id::text)
        || '. Reason: ' || btrim(p_reason)
        || '. This request is now closed and read-only. Contact the chapter if you need it reviewed again.',
      'requests',
      p_request_id
    );
  END IF;

  RETURN true;
END;
$function$;

ALTER FUNCTION public.reject_request(uuid, text) OWNER TO postgres;
REVOKE ALL PRIVILEGES
  ON FUNCTION public.reject_request(uuid, text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.reject_request(uuid, text)
  TO authenticated;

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
    AND profile.deleted_at IS NULL;

  v_actor_name := coalesce(v_actor_name, 'Chapter staff');

  UPDATE public.requests
  SET status = 'pending_review'::public.request_status,
      reviewed_by = NULL,
      review_note = NULL,
      updated_at = now()
  WHERE id = p_request_id;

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
