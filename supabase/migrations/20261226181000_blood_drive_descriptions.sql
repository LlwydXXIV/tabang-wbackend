-- Persist descriptions on staff proposals and keep the public projection in sync.

ALTER TABLE public.blood_drives
  ADD COLUMN IF NOT EXISTS description text;

ALTER TABLE public.blood_drives_public
  ADD COLUMN IF NOT EXISTS description text;

CREATE OR REPLACE FUNCTION public.sync_blood_drives_public()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF TG_OP = 'DELETE' THEN
    DELETE FROM public.blood_drives_public WHERE id = OLD.id;
    RETURN OLD;
  END IF;

  IF TG_OP = 'UPDATE' AND NEW.id IS DISTINCT FROM OLD.id THEN
    DELETE FROM public.blood_drives_public WHERE id = OLD.id;
  END IF;

  IF NEW.approval = 'approved'::public.drive_approval THEN
    INSERT INTO public.blood_drives_public AS existing (
      id, legacy_id, title, venue, barangay, starts_at, ends_at,
      expected_donors, is_open_for_registration, photo_path, lat, lng,
      approval, description
    )
    VALUES (
      NEW.id, NEW.legacy_id, NEW.title, NEW.venue, NEW.barangay,
      NEW.starts_at, NEW.ends_at, NEW.expected_donors,
      NEW.is_open_for_registration, NEW.photo_path, NEW.lat, NEW.lng,
      NEW.approval, NEW.description
    )
    ON CONFLICT (id) DO UPDATE SET
      legacy_id = EXCLUDED.legacy_id,
      title = EXCLUDED.title,
      venue = EXCLUDED.venue,
      barangay = EXCLUDED.barangay,
      starts_at = EXCLUDED.starts_at,
      ends_at = EXCLUDED.ends_at,
      expected_donors = EXCLUDED.expected_donors,
      is_open_for_registration = EXCLUDED.is_open_for_registration,
      photo_path = EXCLUDED.photo_path,
      lat = EXCLUDED.lat,
      lng = EXCLUDED.lng,
      approval = EXCLUDED.approval,
      description = EXCLUDED.description
    WHERE (
      existing.legacy_id,
      existing.title,
      existing.venue,
      existing.barangay,
      existing.starts_at,
      existing.ends_at,
      existing.expected_donors,
      existing.is_open_for_registration,
      existing.photo_path,
      existing.lat,
      existing.lng,
      existing.approval,
      existing.description
    ) IS DISTINCT FROM (
      EXCLUDED.legacy_id,
      EXCLUDED.title,
      EXCLUDED.venue,
      EXCLUDED.barangay,
      EXCLUDED.starts_at,
      EXCLUDED.ends_at,
      EXCLUDED.expected_donors,
      EXCLUDED.is_open_for_registration,
      EXCLUDED.photo_path,
      EXCLUDED.lat,
      EXCLUDED.lng,
      EXCLUDED.approval,
      EXCLUDED.description
    );
  ELSE
    DELETE FROM public.blood_drives_public WHERE id = NEW.id;
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.propose_drive_with_description(
  p_title text,
  p_venue text,
  p_barangay text,
  p_starts_at timestamptz,
  p_ends_at timestamptz,
  p_expected_donors integer,
  p_lat numeric DEFAULT NULL,
  p_lng numeric DEFAULT NULL,
  p_note text DEFAULT NULL,
  p_description text DEFAULT NULL
)
RETURNS public.blood_drives
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_actor_alias text;
  v_drive public.blood_drives;
  v_description text := nullif(btrim(coalesce(p_description, '')), '');
BEGIN
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF NOT public.is_staff() THEN
    RAISE EXCEPTION 'staff_only';
  END IF;

  SELECT profile.alias INTO v_actor_alias
  FROM public.profiles AS profile
  WHERE profile.id = v_actor_id
    AND profile.deleted_at IS NULL
    AND profile.status <> 'suspended'::public.account_status;
  IF v_actor_alias IS NULL THEN
    RAISE EXCEPTION 'account_unavailable';
  END IF;

  IF nullif(btrim(coalesce(p_title, '')), '') IS NULL
     OR nullif(btrim(coalesce(p_venue, '')), '') IS NULL
     OR nullif(btrim(coalesce(p_barangay, '')), '') IS NULL
     OR p_expected_donors IS NULL
     OR p_expected_donors <= 0
     OR p_starts_at IS NULL
     OR p_ends_at IS NULL
     OR p_ends_at <= p_starts_at THEN
    RAISE EXCEPTION 'invalid_drive_details';
  END IF;
  IF length(coalesce(v_description, '')) > 2000 THEN
    RAISE EXCEPTION 'drive_description_too_long';
  END IF;

  INSERT INTO public.blood_drives (
    title, venue, barangay, starts_at, ends_at, expected_donors,
    lat, lng, approval, proposed_by, review_note, description
  )
  VALUES (
    btrim(p_title), btrim(p_venue), btrim(p_barangay),
    p_starts_at, p_ends_at, p_expected_donors,
    p_lat, p_lng, 'pending'::public.drive_approval,
    v_actor_id, nullif(btrim(coalesce(p_note, '')), ''), v_description
  )
  RETURNING * INTO v_drive;

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot, summary, metadata
  )
  VALUES (
    'drive_update'::public.activity_kind,
    v_actor_id,
    NULL,
    v_actor_alias,
    format('Proposed the drive "%s" at %s', v_drive.title, v_drive.venue),
    jsonb_build_object(
      'drive_id', v_drive.id,
      'transition', 'proposed',
      'approval', v_drive.approval,
      'description_supplied', v_drive.description IS NOT NULL
    )
  );

  RETURN v_drive;
END;
$function$;

ALTER FUNCTION public.propose_drive_with_description(
  text,text,text,timestamptz,timestamptz,integer,numeric,numeric,text,text
) OWNER TO postgres;
REVOKE ALL PRIVILEGES ON FUNCTION public.propose_drive_with_description(
  text,text,text,timestamptz,timestamptz,integer,numeric,numeric,text,text
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.propose_drive_with_description(
  text,text,text,timestamptz,timestamptz,integer,numeric,numeric,text,text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.update_blood_drive_description(
  p_drive_id uuid,
  p_description text
)
RETURNS public.blood_drives
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_actor_alias text;
  v_drive public.blood_drives;
  v_description text := nullif(btrim(coalesce(p_description, '')), '');
BEGIN
  IF v_actor_id IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'staff_only';
  END IF;
  IF length(coalesce(v_description, '')) > 2000 THEN
    RAISE EXCEPTION 'drive_description_too_long';
  END IF;

  SELECT profile.alias INTO v_actor_alias
  FROM public.profiles AS profile
  WHERE profile.id = v_actor_id
    AND profile.deleted_at IS NULL
    AND profile.status <> 'suspended'::public.account_status;
  IF v_actor_alias IS NULL THEN
    RAISE EXCEPTION 'account_unavailable';
  END IF;

  UPDATE public.blood_drives
  SET description = v_description
  WHERE id = p_drive_id
  RETURNING * INTO v_drive;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'drive_not_found';
  END IF;

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot, summary, metadata
  )
  VALUES (
    'drive_update'::public.activity_kind,
    v_actor_id,
    v_drive.proposed_by,
    v_actor_alias,
    format('Updated the description for the drive "%s"', v_drive.title),
    jsonb_build_object(
      'drive_id', v_drive.id,
      'transition', 'description_update',
      'description_present', v_drive.description IS NOT NULL
    )
  );

  RETURN v_drive;
END;
$function$;

ALTER FUNCTION public.update_blood_drive_description(uuid,text) OWNER TO postgres;
REVOKE ALL PRIVILEGES ON FUNCTION public.update_blood_drive_description(uuid,text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_blood_drive_description(uuid,text)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
