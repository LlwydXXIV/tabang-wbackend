-- Staff donor-registration edits must use the same Manila date rules as
-- applicant submissions. PostgreSQL current_date may still be yesterday UTC.

CREATE OR REPLACE FUNCTION public.admin_update_donor_application(
  p_application_id uuid,
  p_has_existing_card boolean,
  p_card_number text DEFAULT NULL,
  p_preferred_visit date DEFAULT NULL,
  p_note text DEFAULT NULL,
  p_staff_note text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_application public.donor_applications;
  v_actor public.profiles;
  v_subject public.profiles;
  v_actor_name text;
  v_subject_name text;
  v_today date := (now() AT TIME ZONE 'Asia/Manila')::date;
BEGIN
  IF NOT public.is_staff() THEN
    RAISE EXCEPTION 'staff_only';
  END IF;
  IF length(coalesce(p_card_number, '')) > 100
     OR length(coalesce(p_note, '')) > 1000
     OR length(coalesce(p_staff_note, '')) > 1000 THEN
    RAISE EXCEPTION 'donor_application_field_too_long';
  END IF;
  IF p_preferred_visit IS NOT NULL AND p_preferred_visit < v_today THEN
    RAISE EXCEPTION 'preferred_visit_in_past';
  END IF;

  SELECT *
  INTO v_application
  FROM public.donor_applications
  WHERE id = p_application_id
  FOR UPDATE;
  IF v_application.id IS NULL THEN
    RAISE EXCEPTION 'donor_application_not_found';
  END IF;

  SELECT *
  INTO v_actor
  FROM public.profiles
  WHERE id = auth.uid() AND deleted_at IS NULL;
  SELECT *
  INTO v_subject
  FROM public.profiles
  WHERE id = v_application.user_id AND deleted_at IS NULL;
  IF v_subject.id IS NULL THEN
    RAISE EXCEPTION 'applicant_not_found';
  END IF;

  v_actor_name := coalesce(
    nullif(btrim(v_actor.full_name), ''),
    nullif(btrim(v_actor.alias), ''),
    'Chapter staff'
  );
  v_subject_name := coalesce(
    nullif(btrim(v_subject.full_name), ''),
    nullif(btrim(v_subject.alias), ''),
    'Applicant'
  );

  UPDATE public.donor_applications
  SET has_existing_card = p_has_existing_card,
      card_number = CASE
        WHEN p_has_existing_card THEN nullif(btrim(p_card_number), '')
        ELSE NULL
      END,
      preferred_visit = p_preferred_visit,
      note = nullif(btrim(p_note), ''),
      staff_note = nullif(btrim(p_staff_note), ''),
      updated_at = now()
  WHERE id = p_application_id;

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot,
    subject_alias_snapshot, summary, metadata
  ) VALUES (
    'application'::public.activity_kind,
    auth.uid(),
    v_application.user_id,
    v_actor_name,
    v_subject_name,
    v_actor_name || ' edited donor registration for ' || v_subject_name,
    jsonb_build_object(
      'action', 'admin_edit_donor_application',
      'application_id', p_application_id
    )
  );

  INSERT INTO public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) VALUES (
    v_application.user_id,
    'application'::public.notification_kind,
    'Donor registration details updated',
    v_actor_name ||
      ' updated information in your donor registration. Open Donor Hub to review the changes.',
    'donor_applications',
    p_application_id
  );
  RETURN true;
END;
$function$;

ALTER FUNCTION public.admin_update_donor_application(
  uuid, boolean, text, date, text, text
) OWNER TO postgres;
REVOKE ALL PRIVILEGES ON FUNCTION public.admin_update_donor_application(
  uuid, boolean, text, date, text, text
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_update_donor_application(
  uuid, boolean, text, date, text, text
) TO authenticated;

NOTIFY pgrst, 'reload schema';
