-- Applied to hosted TABANG on 2026-12-22 as migration
-- 20261222120510_secure_drive_interest_workflows.
-- Keep privileged helpers in the non-API private schema; expose only
-- authenticated SECURITY INVOKER wrappers through public/PostgREST.

CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon;
GRANT USAGE ON SCHEMA private TO authenticated;

CREATE OR REPLACE FUNCTION private.drive_interest_summary()
RETURNS TABLE (
  drive_id uuid,
  interested_count bigint,
  is_interested boolean
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
  SELECT
    d.id AS drive_id,
    COUNT(i.user_id)::bigint AS interested_count,
    COALESCE(BOOL_OR(i.user_id = auth.uid()), false) AS is_interested
  FROM public.blood_drives AS d
  LEFT JOIN public.drive_interests AS i ON i.drive_id = d.id
  WHERE auth.uid() IS NOT NULL
    AND d.approval = 'approved'::public.drive_approval
  GROUP BY d.id;
$$;

REVOKE ALL ON FUNCTION private.drive_interest_summary() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.drive_interest_summary() TO authenticated;

CREATE OR REPLACE FUNCTION public.drive_interest_summary()
RETURNS TABLE (
  drive_id uuid,
  interested_count bigint,
  is_interested boolean
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public, private, pg_temp
AS $$
  SELECT * FROM private.drive_interest_summary();
$$;

REVOKE ALL ON FUNCTION public.drive_interest_summary() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.drive_interest_summary() TO authenticated;

CREATE OR REPLACE FUNCTION private.toggle_drive_interest(p_drive_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
  v_drive public.blood_drives%ROWTYPE;
  v_profile public.profiles%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT * INTO v_drive
  FROM public.blood_drives
  WHERE id = p_drive_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'drive_not_found';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.drive_interests
    WHERE drive_id = p_drive_id AND user_id = auth.uid()
  ) THEN
    DELETE FROM public.drive_interests
    WHERE drive_id = p_drive_id AND user_id = auth.uid();
    RETURN false;
  END IF;

  SELECT * INTO v_profile
  FROM public.profiles
  WHERE id = auth.uid() AND deleted_at IS NULL;

  IF NOT FOUND
     OR v_profile.role <> 'donor'::public.user_role
     OR v_profile.status = 'suspended'::public.account_status THEN
    RAISE EXCEPTION 'donor_registration_required';
  END IF;

  IF v_drive.approval <> 'approved'::public.drive_approval
     OR NOT v_drive.is_open_for_registration
     OR v_drive.ends_at <= now() THEN
    RAISE EXCEPTION 'drive_registration_closed';
  END IF;

  INSERT INTO public.drive_interests (drive_id, user_id)
  VALUES (p_drive_id, auth.uid())
  ON CONFLICT (drive_id, user_id) DO NOTHING;

  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION private.toggle_drive_interest(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.toggle_drive_interest(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.toggle_drive_interest(p_drive_id uuid)
RETURNS boolean
LANGUAGE sql
VOLATILE
SECURITY INVOKER
SET search_path = public, private, pg_temp
AS $$
  SELECT private.toggle_drive_interest(p_drive_id);
$$;

REVOKE ALL ON FUNCTION public.toggle_drive_interest(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.toggle_drive_interest(uuid) TO authenticated;

DROP POLICY IF EXISTS drive_interests_write ON public.drive_interests;
CREATE POLICY drive_interests_write
ON public.drive_interests
FOR INSERT
TO authenticated
WITH CHECK (
  user_id = auth.uid()
  AND EXISTS (
    SELECT 1
    FROM public.profiles AS p
    WHERE p.id = auth.uid()
      AND p.deleted_at IS NULL
      AND p.role = 'donor'::public.user_role
      AND p.status <> 'suspended'::public.account_status
  )
  AND EXISTS (
    SELECT 1
    FROM public.blood_drives AS d
    WHERE d.id = drive_id
      AND d.approval = 'approved'::public.drive_approval
      AND d.is_open_for_registration
      AND d.ends_at > now()
  )
);

NOTIFY pgrst, 'reload schema';
