-- Allow staff/admin to clear a drive thumbnail while preserving the
-- public drive record. The client removes the old Storage object after this
-- database transition succeeds.

CREATE OR REPLACE FUNCTION public.clear_blood_drive_thumbnail(
  p_drive_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_actor_name text;
  v_drive public.blood_drives;
BEGIN
  IF v_actor_id IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'staff_only';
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

  IF v_drive.photo_path IS NULL THEN
    RETURN false;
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

  UPDATE public.blood_drives
  SET photo_path = NULL
  WHERE id = p_drive_id;

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot, summary, metadata
  ) VALUES (
    'drive_update'::public.activity_kind,
    v_actor_id,
    v_drive.proposed_by,
    coalesce(v_actor_name, 'Chapter staff'),
    format('%s removed the thumbnail for drive "%s"',
      coalesce(v_actor_name, 'Chapter staff'), v_drive.title),
    jsonb_build_object(
      'drive_id', p_drive_id,
      'transition', 'thumbnail_removed',
      'thumbnail_attached', false
    )
  );

  RETURN true;
END;
$function$;

ALTER FUNCTION public.clear_blood_drive_thumbnail(uuid) OWNER TO postgres;
REVOKE ALL PRIVILEGES
  ON FUNCTION public.clear_blood_drive_thumbnail(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.clear_blood_drive_thumbnail(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
