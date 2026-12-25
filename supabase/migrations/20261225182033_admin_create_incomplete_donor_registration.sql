-- Let active chapter staff create a registration record when a member has
-- an incomplete donor profile but has not yet submitted an application.
-- The operation is idempotent per member and keeps the member's profile status
-- unchanged until the normal review workflow decides the application.

CREATE OR REPLACE FUNCTION public.admin_create_donor_application(
  p_user_id uuid
)
RETURNS public.donor_applications
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_actor public.profiles;
  v_subject public.profiles;
  v_application public.donor_applications;
  v_actor_name text;
  v_subject_name text;
BEGIN
  IF v_actor_id IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'staff_only';
  END IF;
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'applicant_required';
  END IF;

  SELECT profile.*
  INTO v_actor
  FROM public.profiles AS profile
  WHERE profile.id = v_actor_id
    AND profile.deleted_at IS NULL
    AND profile.status <> 'suspended'::public.account_status;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'staff_account_unavailable';
  END IF;

  -- Lock the member row so two staff members cannot create duplicate records.
  SELECT profile.*
  INTO v_subject
  FROM public.profiles AS profile
  WHERE profile.id = p_user_id
    AND profile.deleted_at IS NULL
    AND profile.status <> 'suspended'::public.account_status
    AND profile.role IN (
      'user'::public.user_role,
      'recipient'::public.user_role,
      'donor'::public.user_role
    )
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'applicant_not_available';
  END IF;

  SELECT application.*
  INTO v_application
  FROM public.donor_applications AS application
  WHERE application.user_id = p_user_id
    AND application.cancelled_at IS NULL
  ORDER BY application.submitted_at DESC
  LIMIT 1
  FOR UPDATE;
  IF FOUND THEN
    RETURN v_application;
  END IF;

  INSERT INTO public.donor_applications (
    user_id,
    status,
    has_existing_card,
    requested_documents,
    staff_note
  )
  VALUES (
    p_user_id,
    'pending'::public.donor_application_status,
    false,
    ARRAY[
      'Valid government or school ID',
      'Chapter interview and physical examination',
      'Blood typing and infection screening'
    ]::text[],
    'Created by chapter staff because no donor registration record was on file. '
      || 'Review the member profile and required documents before verification.'
  )
  RETURNING * INTO v_application;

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
    'application'::public.activity_kind,
    v_actor_id,
    p_user_id,
    v_actor_name,
    v_subject_name,
    v_actor_name || ' opened an incomplete donor registration for ' || v_subject_name,
    jsonb_build_object(
      'action', 'admin_create_donor_application',
      'application_id', v_application.id
    )
  );

  INSERT INTO public.notifications (
    user_id,
    kind,
    title,
    body,
    entity_table,
    entity_id
  )
  VALUES (
    p_user_id,
    'application'::public.notification_kind,
    'Donor registration record opened',
    v_actor_name || ' opened a donor registration record for your account. '
      || 'Check Donor Hub for the information and documents that may still be required.',
    'donor_applications',
    v_application.id
  );

  RETURN v_application;
END;
$function$;

ALTER FUNCTION public.admin_create_donor_application(uuid) OWNER TO postgres;
REVOKE ALL PRIVILEGES
  ON FUNCTION public.admin_create_donor_application(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.admin_create_donor_application(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
