-- Donor self-service workflows. Profile role changes and application writes
-- must go through authenticated SECURITY DEFINER functions; no client table
-- write grants or RLS policy changes are introduced here.

CREATE OR REPLACE FUNCTION public.submit_donor_application(
  p_has_existing_card boolean,
  p_card_number text DEFAULT NULL,
  p_blood_type public.blood_type DEFAULT NULL,
  p_birth_date date DEFAULT NULL,
  p_weight_kg numeric DEFAULT NULL,
  p_preferred_visit date DEFAULT NULL,
  p_note text DEFAULT NULL
)
RETURNS public.donor_applications
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user public.profiles%ROWTYPE;
  v_application public.donor_applications%ROWTYPE;
  v_min_age integer;
  v_max_age integer;
  v_min_weight numeric;
  v_open_application_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT * INTO v_user
  FROM public.profiles
  WHERE id = auth.uid() AND deleted_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'profile_not_found';
  END IF;

  IF NOT (
    v_user.role IN ('user'::public.user_role, 'recipient'::public.user_role)
    OR (v_user.role = 'donor'::public.user_role AND NOT v_user.blood_card_verified)
  ) THEN
    RAISE EXCEPTION 'donor_registration_not_allowed';
  END IF;

  SELECT
    COALESCE((SELECT min_age FROM public.chapter_settings WHERE id = 1), 18),
    COALESCE((SELECT max_age FROM public.chapter_settings WHERE id = 1), 65),
    COALESCE((SELECT min_weight_kg FROM public.chapter_settings WHERE id = 1), 50)
  INTO v_min_age, v_max_age, v_min_weight;

  IF p_birth_date IS NULL
     OR p_birth_date > current_date - make_interval(years => v_min_age)
     OR p_birth_date < current_date - make_interval(years => v_max_age) THEN
    RAISE EXCEPTION 'donor_age_out_of_range';
  END IF;
  IF p_weight_kg IS NULL OR p_weight_kg < v_min_weight OR p_weight_kg > 300 THEN
    RAISE EXCEPTION 'donor_weight_out_of_range';
  END IF;
  IF p_preferred_visit IS NOT NULL AND p_preferred_visit < current_date THEN
    RAISE EXCEPTION 'preferred_visit_in_past';
  END IF;
  IF length(COALESCE(p_card_number, '')) > 100 OR length(COALESCE(p_note, '')) > 1000 THEN
    RAISE EXCEPTION 'donor_application_field_too_long';
  END IF;

  UPDATE public.profiles
  SET role = 'donor'::public.user_role,
      status = 'unverified'::public.account_status,
      blood_card_verified = false,
      blood_type = COALESCE(p_blood_type, v_user.blood_type),
      birth_date = p_birth_date,
      weight_kg = p_weight_kg,
      is_available = CASE
        WHEN v_user.role IN ('user'::public.user_role, 'recipient'::public.user_role)
          THEN true
        ELSE v_user.is_available
      END,
      updated_at = now()
  WHERE id = auth.uid();

  SELECT id INTO v_open_application_id
  FROM public.donor_applications
  WHERE user_id = auth.uid()
    AND status IN ('pending'::public.donor_application_status,
                   'documents_requested'::public.donor_application_status)
  ORDER BY submitted_at DESC
  LIMIT 1
  FOR UPDATE;

  IF v_open_application_id IS NOT NULL THEN
    UPDATE public.donor_applications
    SET submitted_at = now(),
        status = 'pending'::public.donor_application_status,
        has_existing_card = p_has_existing_card,
        card_number = CASE WHEN p_has_existing_card THEN NULLIF(btrim(p_card_number), '') ELSE NULL END,
        preferred_visit = p_preferred_visit,
        note = NULLIF(btrim(p_note), ''),
        requested_documents = CASE
          WHEN p_has_existing_card THEN ARRAY[
            'PRC blood donor card',
            'Valid government or school ID',
            'Chapter screening before the next donation'
          ]::text[]
          ELSE ARRAY[
            'Valid government or school ID',
            'Chapter interview and physical examination',
            'Blood typing and infection screening'
          ]::text[]
        END,
        staff_note = NULL,
        decided_by = NULL,
        decided_at = NULL,
        updated_at = now()
    WHERE id = v_open_application_id
    RETURNING * INTO v_application;
  ELSE
    INSERT INTO public.donor_applications (
      user_id, has_existing_card, card_number, preferred_visit, note, requested_documents
    ) VALUES (
      auth.uid(),
      p_has_existing_card,
      CASE WHEN p_has_existing_card THEN NULLIF(btrim(p_card_number), '') ELSE NULL END,
      p_preferred_visit,
      NULLIF(btrim(p_note), ''),
      CASE
        WHEN p_has_existing_card THEN ARRAY[
          'PRC blood donor card',
          'Valid government or school ID',
          'Chapter screening before the next donation'
        ]::text[]
        ELSE ARRAY[
          'Valid government or school ID',
          'Chapter interview and physical examination',
          'Blood typing and infection screening'
        ]::text[]
      END
    )
    RETURNING * INTO v_application;
  END IF;

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot, subject_alias_snapshot, summary
  ) VALUES (
    'application'::public.activity_kind, auth.uid(), auth.uid(),
    v_user.alias, v_user.alias, 'Submitted a donor registration'
  );

  PERFORM public.refresh_donor_directory(auth.uid());
  RETURN v_application;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_donor_availability(
  p_is_available boolean
)
RETURNS public.profiles
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_profile public.profiles%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  UPDATE public.profiles
  SET is_available = p_is_available,
      last_active_at = now(),
      updated_at = now()
  WHERE id = auth.uid()
    AND role = 'donor'::public.user_role
    AND deleted_at IS NULL
  RETURNING * INTO v_profile;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'donor_profile_required';
  END IF;

  PERFORM public.refresh_donor_directory(auth.uid());
  RETURN v_profile;
END;
$$;

CREATE OR REPLACE FUNCTION public.touch_last_active()
RETURNS public.profiles
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_profile public.profiles%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  UPDATE public.profiles
  SET last_active_at = now(), updated_at = now()
  WHERE id = auth.uid()
    AND role = 'donor'::public.user_role
    AND deleted_at IS NULL
  RETURNING * INTO v_profile;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'donor_profile_required';
  END IF;

  PERFORM public.refresh_donor_directory(auth.uid());
  RETURN v_profile;
END;
$$;

REVOKE ALL ON FUNCTION public.submit_donor_application(boolean, text, public.blood_type, date, numeric, date, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_donor_availability(boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.touch_last_active() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_donor_application(boolean, text, public.blood_type, date, numeric, date, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_donor_availability(boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.touch_last_active() TO authenticated;
