-- Allow request owners to correct their own request while it is still awaiting
-- chapter review. The owner cannot edit reviewed, rejected or completed requests.

CREATE OR REPLACE FUNCTION public.requester_update_request(
  p_request_id uuid,
  p_patient_alias text,
  p_blood_type public.blood_type,
  p_component public.blood_component,
  p_units_needed smallint,
  p_hospital text,
  p_barangay text,
  p_urgency public.request_urgency,
  p_scheduled_for timestamptz,
  p_note text,
  p_post_to_donor_network boolean
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_role public.user_role;
  v_request public.requests;
  v_hospital text;
  v_local_slot timestamp without time zone;
  v_allowed_hours smallint[];
  v_stock_count integer := 0;
  v_source public.request_source;
  v_changed_fields text[] := ARRAY[]::text[];
  v_actor_name text;
BEGIN
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT profile.role
  INTO v_role
  FROM public.profiles AS profile
  WHERE profile.id = v_actor_id
    AND profile.deleted_at IS NULL
    AND profile.status <> 'suspended'::public.account_status;
  IF NOT FOUND OR NOT EXISTS (
    SELECT 1 FROM public.role_capabilities AS capability
    WHERE capability.role = v_role
      AND capability.capability = 'request_blood'
      AND capability.allowed
  ) THEN
    RAISE EXCEPTION 'request_not_allowed';
  END IF;

  SELECT request.*
  INTO v_request
  FROM public.requests AS request
  WHERE request.id = p_request_id
    AND request.requester_id = v_actor_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'request_not_found_or_not_owned';
  END IF;
  IF v_request.status <> 'pending_review'::public.request_status THEN
    RAISE EXCEPTION 'request_no_longer_editable';
  END IF;

  IF p_request_id IS NULL
     OR length(btrim(coalesce(p_patient_alias, ''))) NOT BETWEEN 2 AND 80
     OR p_units_needed IS NULL
     OR p_units_needed NOT BETWEEN 1 AND 20
     OR nullif(btrim(coalesce(p_hospital, '')), '') IS NULL
     OR nullif(btrim(coalesce(p_barangay, '')), '') IS NULL
     OR p_blood_type IS NULL
     OR p_component IS NULL
     OR p_urgency IS NULL
     OR p_post_to_donor_network IS NULL
     OR length(coalesce(p_note, '')) > 1000 THEN
    RAISE EXCEPTION 'invalid_request_details';
  END IF;

  SELECT facility.name
  INTO v_hospital
  FROM public.facilities AS facility
  WHERE facility.is_active
    AND replace(facility.name, '—', '-') = replace(btrim(p_hospital), '—', '-')
  LIMIT 1;
  IF NOT FOUND OR NOT EXISTS (
    SELECT 1 FROM public.barangays AS barangay
    WHERE barangay.name = btrim(p_barangay)
  ) THEN
    RAISE EXCEPTION 'invalid_request_location';
  END IF;

  IF p_scheduled_for IS NULL OR p_scheduled_for <= now() THEN
    RAISE EXCEPTION 'invalid_schedule';
  END IF;

  v_local_slot := p_scheduled_for AT TIME ZONE 'Asia/Manila';
  SELECT CASE
    WHEN extract(isodow FROM v_local_slot)::integer = 6
      THEN settings.blood_bank_saturday_hours
    WHEN extract(isodow FROM v_local_slot)::integer BETWEEN 1 AND 5
      THEN settings.blood_bank_weekday_hours
    ELSE '{}'::smallint[]
  END
  INTO v_allowed_hours
  FROM public.chapter_settings AS settings
  WHERE settings.id = 1;

  IF v_allowed_hours IS NULL
     OR NOT (extract(hour FROM v_local_slot)::smallint = ANY(v_allowed_hours))
     OR date_trunc('hour', v_local_slot) <> v_local_slot THEN
    RAISE EXCEPTION 'outside_blood_bank_schedule';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.document_requirements AS requirement
    WHERE requirement.is_required
      AND NOT EXISTS (
        SELECT 1
        FROM public.request_documents AS document
        WHERE document.request_id = p_request_id
          AND document.kind = requirement.kind
      )
  ) THEN
    RAISE EXCEPTION 'required_documents_missing';
  END IF;

  SELECT count(*)
  INTO v_stock_count
  FROM public.blood_units AS unit
  WHERE unit.status = 'available'::public.unit_status
    AND unit.component = p_component
    AND unit.reserved_by IS NULL
    AND unit.expires_on > now()
    AND public.can_donate_component(unit.blood_type, p_blood_type, p_component)
    AND NOT EXISTS (
      SELECT 1 FROM public.request_units AS held
      WHERE held.barcode = unit.barcode AND held.released_at IS NULL
    );

  IF v_stock_count >= p_units_needed THEN
    v_source := 'blood_bank'::public.request_source;
  ELSIF p_post_to_donor_network THEN
    v_source := 'donor_network'::public.request_source;
  ELSE
    RAISE EXCEPTION 'insufficient_stock_donor_network_required';
  END IF;

  IF v_request.patient_alias IS DISTINCT FROM btrim(p_patient_alias) THEN
    v_changed_fields := array_append(v_changed_fields, 'patient reference');
  END IF;
  IF v_request.blood_type IS DISTINCT FROM p_blood_type THEN
    v_changed_fields := array_append(v_changed_fields, 'blood type');
  END IF;
  IF v_request.component IS DISTINCT FROM p_component THEN
    v_changed_fields := array_append(v_changed_fields, 'component');
  END IF;
  IF v_request.units_needed IS DISTINCT FROM p_units_needed THEN
    v_changed_fields := array_append(v_changed_fields, 'units needed');
  END IF;
  IF v_request.hospital IS DISTINCT FROM v_hospital THEN
    v_changed_fields := array_append(v_changed_fields, 'facility');
  END IF;
  IF v_request.barangay IS DISTINCT FROM btrim(p_barangay) THEN
    v_changed_fields := array_append(v_changed_fields, 'barangay');
  END IF;
  IF v_request.urgency IS DISTINCT FROM p_urgency THEN
    v_changed_fields := array_append(v_changed_fields, 'urgency');
  END IF;
  IF v_request.scheduled_for IS DISTINCT FROM p_scheduled_for THEN
    v_changed_fields := array_append(v_changed_fields, 'booked slot');
  END IF;
  IF v_request.note IS DISTINCT FROM nullif(btrim(coalesce(p_note, '')), '') THEN
    v_changed_fields := array_append(v_changed_fields, 'note');
  END IF;
  IF v_request.post_to_donor_network IS DISTINCT FROM p_post_to_donor_network THEN
    v_changed_fields := array_append(v_changed_fields, 'donor-network preference');
  END IF;
  IF v_request.source IS DISTINCT FROM v_source THEN
    v_changed_fields := array_append(v_changed_fields, 'request source');
  END IF;

  IF cardinality(v_changed_fields) = 0 THEN
    RETURN false;
  END IF;

  UPDATE public.requests
  SET patient_alias = btrim(p_patient_alias),
      blood_type = p_blood_type,
      component = p_component,
      units_needed = p_units_needed,
      hospital = v_hospital,
      barangay = btrim(p_barangay),
      urgency = p_urgency,
      scheduled_for = p_scheduled_for,
      note = nullif(btrim(coalesce(p_note, '')), ''),
      post_to_donor_network = p_post_to_donor_network,
      source = v_source,
      updated_at = now()
  WHERE id = p_request_id;

  SELECT coalesce(
    nullif(btrim(profile.full_name), ''),
    nullif(btrim(profile.alias), ''),
    'Requester'
  )
  INTO v_actor_name
  FROM public.profiles AS profile
  WHERE profile.id = v_actor_id;

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot, summary, metadata
  ) VALUES (
    'application'::public.activity_kind,
    v_actor_id,
    v_actor_id,
    v_actor_name,
    'Updated their blood request before chapter review: ' ||
      array_to_string(v_changed_fields, ', '),
    jsonb_build_object(
      'action', 'requester_update_request',
      'request_id', p_request_id,
      'changed_fields', to_jsonb(v_changed_fields)
    )
  );

  INSERT INTO public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  )
  SELECT
    staff.id,
    'request'::public.notification_kind,
    'Requester updated a blood request',
    v_actor_name || ' updated request ' ||
      coalesce(v_request.legacy_id, p_request_id::text) ||
      ' before chapter review. Changed: ' ||
      array_to_string(v_changed_fields, ', ') || '.',
    'requests',
    p_request_id
  FROM public.profiles AS staff
  WHERE staff.role IN (
      'staff'::public.user_role,
      'admin'::public.user_role
    )
    AND staff.status <> 'suspended'::public.account_status
    AND staff.deleted_at IS NULL;

  RETURN true;
END;
$function$;

ALTER FUNCTION public.requester_update_request(
  uuid,text,public.blood_type,public.blood_component,smallint,text,text,
  public.request_urgency,timestamptz,text,boolean
) OWNER TO postgres;
REVOKE ALL PRIVILEGES ON FUNCTION public.requester_update_request(
  uuid,text,public.blood_type,public.blood_component,smallint,text,text,
  public.request_urgency,timestamptz,text,boolean
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.requester_update_request(
  uuid,text,public.blood_type,public.blood_component,smallint,text,text,
  public.request_urgency,timestamptz,text,boolean
) TO authenticated;

NOTIFY pgrst, 'reload schema';
