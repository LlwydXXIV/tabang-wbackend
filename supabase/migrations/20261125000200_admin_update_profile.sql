CREATE OR REPLACE FUNCTION public.admin_update_profile(
  p_user_id uuid,
  p_first_name text,
  p_middle_name text,
  p_last_name text,
  p_alias text,
  p_phone text,
  p_barangay text,
  p_blood_type public.blood_type,
  p_birth_date date,
  p_weight_kg numeric
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_actor_alias text;
  v_target public.profiles;
  v_changed_fields text[] := ARRAY[]::text[];
  v_blood_type_changed boolean;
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

  IF p_user_id = v_actor_id THEN
    RAISE EXCEPTION 'cannot_edit_own_profile';
  END IF;

  SELECT *
  INTO v_target
  FROM public.profiles
  WHERE id = p_user_id
    AND deleted_at IS NULL
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'profile_not_found';
  END IF;

  IF NOT public.is_admin()
     AND v_target.role NOT IN (
       'user'::public.user_role,
       'donor'::public.user_role,
       'recipient'::public.user_role
     ) THEN
    RAISE EXCEPTION 'not_allowed';
  END IF;

  IF nullif(btrim(p_first_name), '') IS NULL
     OR nullif(btrim(p_last_name), '') IS NULL
     OR nullif(btrim(p_alias), '') IS NULL
     OR nullif(btrim(p_phone), '') IS NULL
     OR nullif(btrim(p_barangay), '') IS NULL THEN
    RAISE EXCEPTION 'required_profile_field_missing';
  END IF;

  IF length(btrim(p_alias)) < 2 THEN
    RAISE EXCEPTION 'invalid_alias';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.profiles
    WHERE lower(alias) = lower(btrim(p_alias))
      AND id <> p_user_id
      AND deleted_at IS NULL
  ) THEN
    RAISE EXCEPTION 'alias_taken';
  END IF;

  IF p_birth_date > current_date THEN
    RAISE EXCEPTION 'invalid_birth_date';
  END IF;

  IF p_weight_kg IS NOT NULL
     AND (p_weight_kg <= 0 OR p_weight_kg > 300) THEN
    RAISE EXCEPTION 'invalid_weight';
  END IF;

  IF v_target.first_name IS DISTINCT FROM btrim(p_first_name) THEN
    v_changed_fields := array_append(v_changed_fields, 'first name');
  END IF;

  IF v_target.middle_name IS DISTINCT FROM nullif(btrim(p_middle_name), '') THEN
    v_changed_fields := array_append(v_changed_fields, 'middle name');
  END IF;

  IF v_target.last_name IS DISTINCT FROM btrim(p_last_name) THEN
    v_changed_fields := array_append(v_changed_fields, 'last name');
  END IF;

  IF v_target.alias IS DISTINCT FROM btrim(p_alias) THEN
    v_changed_fields := array_append(v_changed_fields, 'alias');
  END IF;

  IF v_target.phone IS DISTINCT FROM btrim(p_phone) THEN
    v_changed_fields := array_append(v_changed_fields, 'phone');
  END IF;

  IF v_target.barangay IS DISTINCT FROM btrim(p_barangay) THEN
    v_changed_fields := array_append(v_changed_fields, 'barangay');
  END IF;

  v_blood_type_changed :=
    v_target.blood_type IS DISTINCT FROM p_blood_type;

  IF v_blood_type_changed THEN
    v_changed_fields := array_append(v_changed_fields, 'blood type');
  END IF;

  IF v_target.birth_date IS DISTINCT FROM p_birth_date THEN
    v_changed_fields := array_append(v_changed_fields, 'birth date');
  END IF;

  IF v_target.weight_kg IS DISTINCT FROM p_weight_kg THEN
    v_changed_fields := array_append(v_changed_fields, 'weight');
  END IF;

  IF cardinality(v_changed_fields) = 0 THEN
    RETURN false;
  END IF;

  UPDATE public.profiles
  SET
    first_name = btrim(p_first_name),
    middle_name = nullif(btrim(p_middle_name), ''),
    last_name = btrim(p_last_name),
    alias = btrim(p_alias),
    phone = btrim(p_phone),
    barangay = btrim(p_barangay),
    blood_type = p_blood_type,
    birth_date = p_birth_date,
    weight_kg = p_weight_kg,
    blood_card_verified = CASE
      WHEN v_blood_type_changed THEN false
      ELSE blood_card_verified
    END,
    status = CASE
      WHEN v_blood_type_changed
       AND status = 'verified'::public.account_status
      THEN 'unverified'::public.account_status
      ELSE status
    END
  WHERE id = p_user_id;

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
    'profile'::public.activity_kind,
    v_actor_id,
    p_user_id,
    v_actor_alias,
    btrim(p_alias),
    'Updated profile details for ' || btrim(p_alias)
      || ': ' || array_to_string(v_changed_fields, ', '),
    jsonb_build_object(
      'action', 'admin_update_profile',
      'changed_fields', to_jsonb(v_changed_fields),
      'blood_type_changed', v_blood_type_changed
    )
  );

  RETURN true;
END;
$function$;

REVOKE ALL PRIVILEGES
  ON FUNCTION public.admin_update_profile(
    uuid, text, text, text, text, text, text,
    public.blood_type, date, numeric
  )
  FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE
  ON FUNCTION public.admin_update_profile(
    uuid, text, text, text, text, text, text,
    public.blood_type, date, numeric
  )
  TO authenticated;
