CREATE OR REPLACE FUNCTION public.verify_donor_card(
  p_user_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_actor_alias text;
  v_subject_alias text;
BEGIN
  IF v_actor_id IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'staff_only';
  END IF;

  SELECT alias
  INTO v_actor_alias
  FROM public.profiles
  WHERE id = v_actor_id
    AND deleted_at IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'staff_profile_unavailable';
  END IF;

  UPDATE public.profiles
  SET
    status = 'verified'::public.account_status,
    blood_card_verified = true
  WHERE id = p_user_id
    AND deleted_at IS NULL
    AND status IN (
      'unverified'::public.account_status,
      'verified'::public.account_status
    )
    AND blood_card_verified = false
  RETURNING alias INTO v_subject_alias;

  IF NOT FOUND THEN
    RETURN false;
  END IF;

  INSERT INTO public.activity_events (
    kind,
    actor_id,
    subject_id,
    actor_alias_snapshot,
    subject_alias_snapshot,
    summary,
    metadata
  )
  VALUES (
    'verification'::public.activity_kind,
    v_actor_id,
    p_user_id,
    v_actor_alias,
    v_subject_alias,
    'Verified the blood card for ' || v_subject_alias,
    jsonb_build_object('action', 'verify_donor_card')
  );

  RETURN true;
END;
$function$;


CREATE OR REPLACE FUNCTION public.unverify_donor_card(
  p_user_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_actor_alias text;
  v_subject_alias text;
BEGIN
  IF v_actor_id IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'staff_only';
  END IF;

  SELECT alias
  INTO v_actor_alias
  FROM public.profiles
  WHERE id = v_actor_id
    AND deleted_at IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'staff_profile_unavailable';
  END IF;

  UPDATE public.profiles
  SET
    status = 'unverified'::public.account_status,
    blood_card_verified = false
  WHERE id = p_user_id
    AND deleted_at IS NULL
    AND status = 'verified'::public.account_status
    AND blood_card_verified = true
    AND role NOT IN (
      'staff'::public.user_role,
      'admin'::public.user_role
    )
  RETURNING alias INTO v_subject_alias;

  IF NOT FOUND THEN
    RETURN false;
  END IF;

  INSERT INTO public.activity_events (
    kind,
    actor_id,
    subject_id,
    actor_alias_snapshot,
    subject_alias_snapshot,
    summary,
    metadata
  )
  VALUES (
    'verification'::public.activity_kind,
    v_actor_id,
    p_user_id,
    v_actor_alias,
    v_subject_alias,
    'Returned ' || v_subject_alias || ' to unverified review',
    jsonb_build_object('action', 'unverify_donor_card')
  );

  RETURN true;
END;
$function$;


REVOKE ALL PRIVILEGES
  ON FUNCTION public.verify_donor_card(uuid)
  FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE
  ON FUNCTION public.verify_donor_card(uuid)
  TO authenticated;


REVOKE ALL PRIVILEGES
  ON FUNCTION public.unverify_donor_card(uuid)
  FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE
  ON FUNCTION public.unverify_donor_card(uuid)
  TO authenticated;
