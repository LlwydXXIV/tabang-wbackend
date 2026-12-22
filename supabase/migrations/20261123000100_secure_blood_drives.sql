-- Keep public drive listings separate from staff review data.
-- Apply after the TABANG base schema has been installed.

CREATE TABLE IF NOT EXISTS public.blood_drives_public (
  id uuid PRIMARY KEY,
  legacy_id text,
  title text NOT NULL,
  venue text NOT NULL,
  barangay text NOT NULL,
  starts_at timestamp with time zone NOT NULL,
  ends_at timestamp with time zone NOT NULL,
  expected_donors integer NOT NULL,
  is_open_for_registration boolean NOT NULL DEFAULT true,
  photo_path text,
  lat numeric(9,6),
  lng numeric(9,6),
  approval public.drive_approval NOT NULL
);

DO $policy_cleanup$
DECLARE
  policy_name text;
BEGIN
  FOR policy_name IN
    SELECT policyname
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'blood_drives_public'
  LOOP
    EXECUTE format(
      'DROP POLICY %I ON public.blood_drives_public',
      policy_name
    );
  END LOOP;
END;
$policy_cleanup$;

-- Keep an earlier projection from retaining staff-only columns if it already
-- exists in the target database.
ALTER TABLE public.blood_drives_public
  DROP COLUMN IF EXISTS proposed_by,
  DROP COLUMN IF EXISTS reviewed_by,
  DROP COLUMN IF EXISTS review_note,
  DROP COLUMN IF EXISTS created_at,
  DROP COLUMN IF EXISTS updated_at;

ALTER TABLE public.blood_drives_public ENABLE ROW LEVEL SECURITY;

CREATE POLICY blood_drives_public_read
  ON public.blood_drives_public
  FOR SELECT
  TO anon, authenticated
  USING (approval = 'approved'::public.drive_approval);

REVOKE ALL PRIVILEGES ON TABLE public.blood_drives
  FROM PUBLIC, anon, authenticated;
REVOKE SELECT (
  id, legacy_id, title, venue, barangay, starts_at, ends_at,
  expected_donors, is_open_for_registration, photo_path, lat, lng,
  approval, proposed_by, reviewed_by, review_note, created_at, updated_at
) ON TABLE public.blood_drives
  FROM PUBLIC, anon, authenticated;
REVOKE ALL PRIVILEGES ON TABLE public.blood_drives_public
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.blood_drives_public
  TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.staff_blood_drives(
  p_approval public.drive_approval DEFAULT NULL
)
RETURNS SETOF public.blood_drives
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_staff() THEN
    RAISE EXCEPTION 'staff_only';
  END IF;

  RETURN QUERY
  SELECT d.*
  FROM public.blood_drives AS d
  WHERE p_approval IS NULL OR d.approval = p_approval
  ORDER BY d.starts_at ASC;
END;
$function$;

REVOKE ALL PRIVILEGES
  ON FUNCTION public.staff_blood_drives(public.drive_approval)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.staff_blood_drives(public.drive_approval)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.propose_drive(
  p_title text,
  p_venue text,
  p_barangay text,
  p_starts_at timestamp with time zone,
  p_ends_at timestamp with time zone,
  p_expected_donors integer,
  p_lat numeric DEFAULT NULL,
  p_lng numeric DEFAULT NULL,
  p_note text DEFAULT NULL
)
RETURNS public.blood_drives
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  acting_user uuid := auth.uid();
  acting_alias text;
  created_drive public.blood_drives;
BEGIN
  IF acting_user IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF NOT public.is_staff() THEN
    RAISE EXCEPTION 'staff_only';
  END IF;

  SELECT p.alias INTO acting_alias
  FROM public.profiles AS p
  WHERE p.id = acting_user
    AND p.deleted_at IS NULL
    AND p.status <> 'suspended'::public.account_status;
  IF acting_alias IS NULL THEN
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

  INSERT INTO public.blood_drives (
    title, venue, barangay, starts_at, ends_at, expected_donors,
    lat, lng, approval, proposed_by, review_note
  )
  VALUES (
    btrim(p_title), btrim(p_venue), btrim(p_barangay),
    p_starts_at, p_ends_at, p_expected_donors,
    p_lat, p_lng, 'pending'::public.drive_approval,
    acting_user, nullif(btrim(coalesce(p_note, '')), '')
  )
  RETURNING * INTO created_drive;

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot, summary, metadata
  )
  VALUES (
    'drive_update'::public.activity_kind,
    acting_user,
    NULL,
    acting_alias,
    format('Proposed the drive "%s" at %s', created_drive.title, created_drive.venue),
    jsonb_build_object(
      'drive_id', created_drive.id,
      'transition', 'proposed',
      'approval', created_drive.approval
    )
  );

  RETURN created_drive;
END;
$function$;

CREATE OR REPLACE FUNCTION public.decide_drive(
  p_drive_id uuid,
  p_decision text,
  p_reason text DEFAULT NULL
)
RETURNS public.blood_drives
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  acting_user uuid := auth.uid();
  acting_alias text;
  drive public.blood_drives;
  resulting_drive public.blood_drives;
  target_approval public.drive_approval;
  transition_summary text;
  reason_text text := nullif(btrim(coalesce(p_reason, '')), '');
BEGIN
  IF acting_user IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'admin_only';
  END IF;

  SELECT p.alias INTO acting_alias
  FROM public.profiles AS p
  WHERE p.id = acting_user
    AND p.deleted_at IS NULL
    AND p.status <> 'suspended'::public.account_status;
  IF acting_alias IS NULL THEN
    RAISE EXCEPTION 'account_unavailable';
  END IF;

  IF p_decision IS NULL
     OR p_decision NOT IN ('approve', 'reject', 'cancel') THEN
    RAISE EXCEPTION 'invalid_drive_decision';
  END IF;

  SELECT d.* INTO drive
  FROM public.blood_drives AS d
  WHERE d.id = p_drive_id
  FOR UPDATE;
  IF drive.id IS NULL THEN
    RAISE EXCEPTION 'drive_not_found';
  END IF;

  IF p_decision = 'approve' THEN
    IF drive.approval <> 'pending'::public.drive_approval THEN
      RAISE EXCEPTION 'drive_state_conflict';
    END IF;
    target_approval := 'approved'::public.drive_approval;
    transition_summary := 'Approved the drive';
    UPDATE public.blood_drives
    SET approval = target_approval, reviewed_by = acting_user
    WHERE id = p_drive_id
    RETURNING * INTO resulting_drive;
  ELSIF p_decision = 'reject' THEN
    IF drive.approval <> 'pending'::public.drive_approval THEN
      RAISE EXCEPTION 'drive_state_conflict';
    END IF;
    target_approval := 'rejected'::public.drive_approval;
    transition_summary := 'Rejected the drive';
    UPDATE public.blood_drives
    SET approval = target_approval,
        reviewed_by = acting_user,
        review_note = COALESCE(reason_text, drive.review_note)
    WHERE id = p_drive_id
    RETURNING * INTO resulting_drive;
  ELSE
    IF drive.approval <> 'approved'::public.drive_approval THEN
      RAISE EXCEPTION 'drive_state_conflict';
    END IF;
    target_approval := 'cancelled'::public.drive_approval;
    transition_summary := 'Cancelled the drive';
    UPDATE public.blood_drives
    SET approval = target_approval,
        reviewed_by = acting_user,
        review_note = COALESCE(reason_text, drive.review_note)
    WHERE id = p_drive_id
    RETURNING * INTO resulting_drive;
  END IF;

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot, summary, metadata
  )
  VALUES (
    'drive_update'::public.activity_kind,
    acting_user,
    drive.proposed_by,
    acting_alias,
    format('%s "%s"', transition_summary, drive.title),
    jsonb_build_object(
      'drive_id', drive.id,
      'transition', p_decision,
      'approval_from', drive.approval,
      'approval_to', resulting_drive.approval,
      'reason', reason_text
    )
  );

  RETURN resulting_drive;
END;
$function$;

CREATE OR REPLACE FUNCTION public.undo_drive(
  p_drive_id uuid,
  p_action text
)
RETURNS public.blood_drives
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  acting_user uuid := auth.uid();
  acting_alias text;
  drive public.blood_drives;
  resulting_drive public.blood_drives;
  target_approval public.drive_approval;
  transition_summary text;
BEGIN
  IF acting_user IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  IF p_action IN ('approval', 'rejection', 'cancellation') THEN
    IF NOT public.is_admin() THEN
      RAISE EXCEPTION 'admin_only';
    END IF;
  ELSIF p_action IS DISTINCT FROM 'withdraw' THEN
    RAISE EXCEPTION 'invalid_drive_undo';
  END IF;

  SELECT p.alias INTO acting_alias
  FROM public.profiles AS p
  WHERE p.id = acting_user
    AND p.deleted_at IS NULL
    AND p.status <> 'suspended'::public.account_status;
  IF acting_alias IS NULL THEN
    RAISE EXCEPTION 'account_unavailable';
  END IF;

  SELECT d.* INTO drive
  FROM public.blood_drives AS d
  WHERE d.id = p_drive_id
  FOR UPDATE;
  IF drive.id IS NULL THEN
    RAISE EXCEPTION 'drive_not_found';
  END IF;

  IF p_action = 'withdraw' THEN
    IF drive.proposed_by IS DISTINCT FROM acting_user
       AND NOT public.is_staff() THEN
      RAISE EXCEPTION 'drive_withdrawal_forbidden';
    END IF;
    IF drive.approval <> 'pending'::public.drive_approval THEN
      RAISE EXCEPTION 'drive_state_conflict';
    END IF;

    DELETE FROM public.blood_drives AS d
    WHERE d.id = p_drive_id
      AND d.approval = 'pending'::public.drive_approval
    RETURNING d.* INTO resulting_drive;
    IF resulting_drive.id IS NULL THEN
      RAISE EXCEPTION 'drive_state_conflict';
    END IF;
    transition_summary := 'Withdrew the proposed drive';
  ELSIF p_action = 'approval' THEN
    IF drive.approval <> 'approved'::public.drive_approval THEN
      RAISE EXCEPTION 'drive_state_conflict';
    END IF;
    target_approval := 'pending'::public.drive_approval;
    transition_summary := 'Returned the drive to the approval queue';
    UPDATE public.blood_drives
    SET approval = target_approval, reviewed_by = acting_user
    WHERE id = p_drive_id
    RETURNING * INTO resulting_drive;
  ELSIF p_action = 'rejection' THEN
    IF drive.approval <> 'rejected'::public.drive_approval THEN
      RAISE EXCEPTION 'drive_state_conflict';
    END IF;
    target_approval := 'pending'::public.drive_approval;
    transition_summary := 'Reopened the rejected drive';
    UPDATE public.blood_drives
    SET approval = target_approval,
        reviewed_by = acting_user,
        review_note = NULL
    WHERE id = p_drive_id
    RETURNING * INTO resulting_drive;
  ELSE
    IF drive.approval <> 'cancelled'::public.drive_approval THEN
      RAISE EXCEPTION 'drive_state_conflict';
    END IF;
    target_approval := 'approved'::public.drive_approval;
    transition_summary := 'Restored the cancelled drive';
    UPDATE public.blood_drives
    SET approval = target_approval,
        reviewed_by = acting_user,
        review_note = NULL
    WHERE id = p_drive_id
    RETURNING * INTO resulting_drive;
  END IF;

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot, summary, metadata
  )
  VALUES (
    'drive_update'::public.activity_kind,
    acting_user,
    drive.proposed_by,
    acting_alias,
    format('%s "%s"', transition_summary, drive.title),
    jsonb_build_object(
      'drive_id', drive.id,
      'transition', p_action,
      'approval_from', drive.approval,
      'approval_to', CASE
        WHEN p_action = 'withdraw' THEN NULL
        ELSE resulting_drive.approval::text
      END,
      'deleted', p_action = 'withdraw'
    )
  );

  RETURN resulting_drive;
END;
$function$;

REVOKE ALL PRIVILEGES
  ON FUNCTION public.propose_drive(
    text, text, text, timestamp with time zone, timestamp with time zone,
    integer, numeric, numeric, text
  )
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.propose_drive(
    text, text, text, timestamp with time zone, timestamp with time zone,
    integer, numeric, numeric, text
  )
  TO authenticated;

REVOKE ALL PRIVILEGES
  ON FUNCTION public.decide_drive(uuid, text, text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.decide_drive(uuid, text, text)
  TO authenticated;

REVOKE ALL PRIVILEGES
  ON FUNCTION public.undo_drive(uuid, text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.undo_drive(uuid, text)
  TO authenticated;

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

  IF TG_OP = 'UPDATE' THEN
    IF NEW.id IS DISTINCT FROM OLD.id THEN
      DELETE FROM public.blood_drives_public WHERE id = OLD.id;
    END IF;
  END IF;

  IF NEW.approval = 'approved'::public.drive_approval THEN
    INSERT INTO public.blood_drives_public AS existing (
      id, legacy_id, title, venue, barangay, starts_at, ends_at,
      expected_donors, is_open_for_registration, photo_path, lat, lng,
      approval
    )
    VALUES (
      NEW.id, NEW.legacy_id, NEW.title, NEW.venue, NEW.barangay,
      NEW.starts_at, NEW.ends_at, NEW.expected_donors,
      NEW.is_open_for_registration, NEW.photo_path, NEW.lat, NEW.lng,
      NEW.approval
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
      approval = EXCLUDED.approval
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
      existing.approval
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
      EXCLUDED.approval
    );
  ELSE
    DELETE FROM public.blood_drives_public WHERE id = NEW.id;
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS sync_blood_drives_public
  ON public.blood_drives;
CREATE TRIGGER sync_blood_drives_public
AFTER INSERT OR UPDATE OR DELETE ON public.blood_drives
FOR EACH ROW EXECUTE FUNCTION public.sync_blood_drives_public();

REVOKE ALL PRIVILEGES
  ON FUNCTION public.sync_blood_drives_public()
  FROM PUBLIC, anon, authenticated, service_role;

DELETE FROM public.blood_drives_public AS p
WHERE NOT EXISTS (
  SELECT 1
  FROM public.blood_drives AS d
  WHERE d.id = p.id
    AND d.approval = 'approved'::public.drive_approval
);

INSERT INTO public.blood_drives_public AS existing (
  id, legacy_id, title, venue, barangay, starts_at, ends_at,
  expected_donors, is_open_for_registration, photo_path, lat, lng, approval
)
SELECT
  id, legacy_id, title, venue, barangay, starts_at, ends_at,
  expected_donors, is_open_for_registration, photo_path, lat, lng, approval
FROM public.blood_drives
WHERE approval = 'approved'::public.drive_approval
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
  approval = EXCLUDED.approval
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
  existing.approval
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
  EXCLUDED.approval
);

DO $publication$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime'
      AND schemaname = 'public'
      AND tablename = 'blood_drives'
  ) THEN
    EXECUTE 'ALTER PUBLICATION supabase_realtime DROP TABLE public.blood_drives';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime'
      AND schemaname = 'public'
      AND tablename = 'blood_drives_public'
  ) THEN
    EXECUTE 'ALTER PUBLICATION supabase_realtime ADD TABLE public.blood_drives_public';
  END IF;
END;
$publication$;
