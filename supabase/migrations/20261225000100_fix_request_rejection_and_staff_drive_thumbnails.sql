-- Keep rejection safe when a held unit expires before staff review it.
-- A rejected request must never return expired stock to Available.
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

  -- Release this request's holds atomically. Expired units become Expired,
  -- never Available, and unrelated reservations are not touched.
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

-- Staff and admins can attach or replace a thumbnail on a pending or approved
-- drive. The approval decision itself remains administrator-only.
DROP POLICY IF EXISTS blood_drive_thumbnails_admin_insert ON storage.objects;
DROP POLICY IF EXISTS blood_drive_thumbnails_staff_insert ON storage.objects;
CREATE POLICY blood_drive_thumbnails_staff_insert
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'blood-drive-thumbnails'
    AND public.is_staff()
  );

DROP POLICY IF EXISTS blood_drive_thumbnails_admin_delete ON storage.objects;
DROP POLICY IF EXISTS blood_drive_thumbnails_staff_delete ON storage.objects;
CREATE POLICY blood_drive_thumbnails_staff_delete
  ON storage.objects
  FOR DELETE
  TO authenticated
  USING (
    bucket_id = 'blood-drive-thumbnails'
    AND public.is_staff()
  );

CREATE OR REPLACE FUNCTION public.set_blood_drive_thumbnail(
  p_drive_id uuid,
  p_photo_path text
)
RETURNS public.blood_drives
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'storage', 'pg_temp'
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_actor_alias text;
  v_drive public.blood_drives;
  v_result public.blood_drives;
  v_object_path text;
BEGIN
  IF v_actor_id IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'staff_only';
  END IF;

  IF p_photo_path IS NULL OR btrim(p_photo_path) = '' THEN
    RAISE EXCEPTION 'drive_thumbnail_required';
  END IF;

  SELECT profile.alias
  INTO v_actor_alias
  FROM public.profiles AS profile
  WHERE profile.id = v_actor_id
    AND profile.deleted_at IS NULL
    AND profile.status <> 'suspended'::public.account_status;
  IF v_actor_alias IS NULL THEN
    RAISE EXCEPTION 'account_unavailable';
  END IF;

  SELECT drive.*
  INTO v_drive
  FROM public.blood_drives AS drive
  WHERE drive.id = p_drive_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'drive_not_found';
  END IF;

  IF v_drive.approval NOT IN (
    'pending'::public.drive_approval,
    'approved'::public.drive_approval
  ) THEN
    RAISE EXCEPTION 'drive_state_conflict';
  END IF;

  IF left(
    p_photo_path,
    length('blood-drive-thumbnails/' || p_drive_id::text || '/')
  ) <> 'blood-drive-thumbnails/' || p_drive_id::text || '/' THEN
    RAISE EXCEPTION 'invalid_drive_thumbnail_path';
  END IF;

  v_object_path := substring(
    p_photo_path FROM length('blood-drive-thumbnails/') + 1
  );
  IF v_object_path !~ (
    '^' || p_drive_id::text || '/[0-9]+[.](jpg|jpeg|png|webp)$'
  ) THEN
    RAISE EXCEPTION 'invalid_drive_thumbnail_path';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM storage.objects AS object
    WHERE object.bucket_id = 'blood-drive-thumbnails'
      AND object.name = v_object_path
  ) THEN
    RAISE EXCEPTION 'drive_thumbnail_not_found';
  END IF;

  UPDATE public.blood_drives
  SET photo_path = p_photo_path
  WHERE id = p_drive_id
  RETURNING * INTO v_result;

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot, summary, metadata
  ) VALUES (
    'drive_update'::public.activity_kind,
    v_actor_id,
    v_drive.proposed_by,
    v_actor_alias,
    format('Updated the thumbnail for the drive "%s"', v_drive.title),
    jsonb_build_object(
      'drive_id', v_drive.id,
      'transition', 'thumbnail_update',
      'thumbnail_attached', true
    )
  );

  RETURN v_result;
END;
$function$;

ALTER FUNCTION public.set_blood_drive_thumbnail(uuid, text) OWNER TO postgres;
REVOKE ALL PRIVILEGES
  ON FUNCTION public.set_blood_drive_thumbnail(uuid, text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.set_blood_drive_thumbnail(uuid, text)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
