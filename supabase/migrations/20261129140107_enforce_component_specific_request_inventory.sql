-- Enforce component-specific inventory matching for request stock checks,
-- request source selection, and staff verification.
--
-- The Flutter inventory model already filters on exact BloodComponent equality.
-- These predicates make the server-side decisions use the same contract.

CREATE OR REPLACE FUNCTION public.get_request_stock_count(
  p_blood_type public.blood_type,
  p_component public.blood_component
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  RETURN (
    SELECT count(*)::integer
    FROM public.blood_units AS unit
    WHERE unit.status = 'available'::public.unit_status
      AND unit.component = p_component
      AND unit.reserved_by IS NULL
      AND unit.expires_on > now()
      AND public.can_donate_component(
        unit.blood_type, p_blood_type, p_component
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.request_units AS held
        WHERE held.barcode = unit.barcode
          AND held.released_at IS NULL
      )
  );
END;
$function$;



CREATE OR REPLACE FUNCTION public.submit_request(
  p_request_id uuid,
  p_patient_alias text,
  p_blood_type public.blood_type,
  p_component public.blood_component,
  p_units_needed smallint,
  p_hospital text,
  p_barangay text,
  p_urgency public.request_urgency,
  p_note text,
  p_scheduled_for timestamptz,
  p_post_to_donor_network boolean,
  p_documents jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_requester_id uuid := auth.uid();
  v_role public.user_role;
  v_hospital text;
  v_stock_count integer := 0;
  v_inventory_barcode text;
  v_source public.request_source;
  v_local_slot timestamp without time zone;
  v_allowed_hours smallint[];
  v_document jsonb;
  v_kind public.document_kind;
  v_extension text;
  v_expected_mime text;
  v_storage_path text;
  v_size bigint;
  v_required_kind public.document_kind;
  v_request public.requests;
BEGIN
  IF v_requester_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT profile.role
  INTO v_role
  FROM public.profiles AS profile
  WHERE profile.id = v_requester_id
    AND profile.deleted_at IS NULL
    AND profile.status <> 'suspended'::public.account_status;
  IF NOT FOUND OR NOT EXISTS (
    SELECT 1
    FROM public.role_capabilities AS capability
    WHERE capability.role = v_role
      AND capability.capability = 'request_blood'
      AND capability.allowed
  ) THEN
    RAISE EXCEPTION 'request_not_allowed';
  END IF;

  IF p_request_id IS NULL
     OR nullif(btrim(coalesce(p_patient_alias, '')), '') IS NULL
     OR p_units_needed IS NULL
     OR p_units_needed NOT BETWEEN 1 AND 20
     OR nullif(btrim(coalesce(p_hospital, '')), '') IS NULL
     OR nullif(btrim(coalesce(p_barangay, '')), '') IS NULL
     OR p_blood_type IS NULL
     OR p_component IS NULL
     OR p_urgency IS NULL
     OR p_post_to_donor_network IS NULL THEN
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

  IF p_documents IS NULL OR jsonb_typeof(p_documents) <> 'array' THEN
    RAISE EXCEPTION 'required_documents_missing';
  END IF;
  IF jsonb_array_length(p_documents) = 0 THEN
    RAISE EXCEPTION 'required_documents_missing';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements(p_documents) AS supplied(document)
    GROUP BY supplied.document ->> 'kind'
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION 'duplicate_document_kind';
  END IF;

  FOR v_required_kind IN
    SELECT requirement.kind
    FROM public.document_requirements AS requirement
    WHERE requirement.is_required
  LOOP
    IF NOT EXISTS (
      SELECT 1
      FROM jsonb_array_elements(p_documents) AS supplied(document)
      WHERE supplied.document ->> 'kind' = v_required_kind::text
    ) THEN
      RAISE EXCEPTION 'required_documents_missing';
    END IF;
  END LOOP;

  -- The inventory count and source choice use the same compatibility rule as
  -- the stock-count RPC. Lock matching units while taking the snapshot so an
  -- inventory status update cannot race this decision.
  FOR v_inventory_barcode IN
    SELECT unit.barcode
    FROM public.blood_units AS unit
    WHERE unit.status = 'available'::public.unit_status
      AND unit.component = p_component
      AND unit.reserved_by IS NULL
      AND unit.expires_on > now()
      AND public.can_donate_component(
        unit.blood_type, p_blood_type, p_component
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.request_units AS held
        WHERE held.barcode = unit.barcode
          AND held.released_at IS NULL
      )
    ORDER BY unit.barcode
    FOR UPDATE OF unit
  LOOP
    v_stock_count := v_stock_count + 1;
  END LOOP;

  IF v_stock_count >= p_units_needed THEN
    v_source := 'blood_bank'::public.request_source;
  ELSIF p_post_to_donor_network THEN
    v_source := 'donor_network'::public.request_source;
  ELSE
    RAISE EXCEPTION 'insufficient_stock_donor_network_required';
  END IF;

  -- Validate every uploaded object before creating any request rows. The
  -- request UUID and the authenticated user's folder are both part of its
  -- exact path; caller-supplied owner IDs are never accepted.
  FOR v_document IN SELECT value FROM jsonb_array_elements(p_documents)
  LOOP
    IF NOT EXISTS (
      SELECT 1 FROM public.document_requirements AS requirement
      WHERE requirement.kind::text = v_document ->> 'kind'
    ) THEN
      RAISE EXCEPTION 'invalid_document_kind';
    END IF;

    v_kind := (v_document ->> 'kind')::public.document_kind;
    v_extension := lower(substring(btrim(coalesce(v_document ->> 'file_name', '')) FROM '\.([^.]+)$'));
    v_expected_mime := CASE v_extension
      WHEN 'pdf' THEN 'application/pdf'
      WHEN 'jpg' THEN 'image/jpeg'
      WHEN 'jpeg' THEN 'image/jpeg'
      WHEN 'png' THEN 'image/png'
      ELSE NULL
    END;
    v_storage_path := v_requester_id::text || '/' || p_request_id::text ||
      '/' || v_kind::text || '.' || coalesce(v_extension, '');

    -- Prevent concurrent cleanup while this request attaches the file.
    PERFORM pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(v_storage_path, 0)
    );

    IF nullif(btrim(coalesce(v_document ->> 'file_name', '')), '') IS NULL
       OR position('/' IN v_document ->> 'file_name') > 0
       OR position(chr(92) IN v_document ->> 'file_name') > 0
       OR v_expected_mime IS NULL
       OR v_document ->> 'mime_type' IS DISTINCT FROM v_expected_mime
       OR v_document ->> 'storage_path' IS DISTINCT FROM v_storage_path
       OR coalesce(v_document ->> 'size_bytes', '') !~ '^[0-9]+$' THEN
      RAISE EXCEPTION 'invalid_document_metadata';
    END IF;

    v_size := (v_document ->> 'size_bytes')::bigint;
    IF v_size NOT BETWEEN 1 AND 8388608 THEN
      RAISE EXCEPTION 'invalid_document_metadata';
    END IF;

    -- Confirm the uploaded object exists.
    IF NOT EXISTS (
      SELECT 1
      FROM storage.objects AS object
      WHERE object.bucket_id = 'request-documents'
        AND object.name = v_storage_path
    ) THEN
      RAISE EXCEPTION 'request_document_upload_missing';
    END IF;

    -- Verify stored metadata against the submitted document metadata.
    IF NOT EXISTS (
      SELECT 1
      FROM storage.objects AS object
      WHERE object.bucket_id = 'request-documents'
        AND object.name = v_storage_path
        AND lower(coalesce(object.metadata ->> 'mimetype', ''))
            = lower(v_expected_mime)
        AND CASE
          WHEN coalesce(object.metadata ->> 'size', '') ~ '^[0-9]+$'
            THEN (object.metadata ->> 'size')::bigint
          WHEN coalesce(object.metadata ->> 'contentLength', '') ~ '^[0-9]+$'
            THEN (object.metadata ->> 'contentLength')::bigint
          ELSE NULL
        END = v_size
    ) THEN
      RAISE EXCEPTION 'request_document_metadata_mismatch';
    END IF;
  END LOOP;

  INSERT INTO public.requests (
    id, requester_id, patient_alias, blood_type, component, units_needed,
    hospital, barangay, urgency, source, note, scheduled_for,
    post_to_donor_network
  ) VALUES (
    p_request_id, v_requester_id, btrim(p_patient_alias), p_blood_type,
    p_component, p_units_needed, v_hospital, btrim(p_barangay),
    p_urgency, v_source, nullif(btrim(coalesce(p_note, '')), ''),
    p_scheduled_for, p_post_to_donor_network
  ) RETURNING * INTO v_request;

  FOR v_document IN SELECT value FROM jsonb_array_elements(p_documents)
  LOOP
    v_kind := (v_document ->> 'kind')::public.document_kind;
    v_extension := lower(substring(btrim(v_document ->> 'file_name') FROM '\.([^.]+)$'));
    v_storage_path := v_requester_id::text || '/' || p_request_id::text || '/' || v_kind::text || '.' || v_extension;

    INSERT INTO public.request_documents (
      request_id, kind, file_name, storage_path, mime_type, size_bytes,
      uploaded_by
    ) VALUES (
      p_request_id, v_kind, btrim(v_document ->> 'file_name'),
      v_storage_path, v_document ->> 'mime_type',
      (v_document ->> 'size_bytes')::bigint, v_requester_id
    );
  END LOOP;

  INSERT INTO public.request_status_history (
    request_id, from_status, to_status, actor_id
  ) VALUES (
    p_request_id, NULL, 'pending_review'::public.request_status, v_requester_id
  );

  INSERT INTO public.activity_events (
    kind, actor_id, subject_id, summary, metadata
  ) VALUES (
    'request_submitted'::public.activity_kind,
    v_requester_id,
    v_requester_id,
    'Submitted a blood request',
    jsonb_build_object('request_id', p_request_id, 'source', v_source)
  );

  RETURN to_jsonb(v_request);
END;
$function$;



create or replace function public.verify_request(
  p_request_id uuid,
  p_unit_ids text[] default '{}'
)
returns boolean
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  r public.requests;
  b text;
  u public.blood_units;
begin
  if not public.is_staff() then raise exception 'staff_only'; end if;

  select * into r from public.requests where id = p_request_id for update;
  if r.id is null then raise exception 'request_not_found'; end if;
  if r.status <> 'pending_review' then raise exception 'not_pending_review'; end if;

  if (
    select count(distinct d.kind)
    from public.request_documents d
    where d.request_id = p_request_id
      and d.kind in ('doctors_form','transfusion_slip','patient_id')
  ) < 3 then
    raise exception 'required_documents_missing';
  end if;

  -- Inventory holds are only meaningful for blood-bank requests. Donor-network
  -- requests are fulfilled by donor responses, not by held bags.
  if r.source <> 'blood_bank' and coalesce(array_length(p_unit_ids, 1), 0) > 0 then
    raise exception 'unit_holds_only_for_blood_bank';
  end if;

  if r.source = 'blood_bank'
     and coalesce(array_length(p_unit_ids, 1), 0) <> r.units_needed then
    raise exception 'request_inventory_quantity_mismatch';
  end if;

  foreach b in array coalesce(p_unit_ids, '{}') loop
    select * into u from public.blood_units where barcode = b for update;
    if u.barcode is null then raise exception 'unit_not_found:%', b; end if;
    if u.status <> 'available' or u.reserved_by is not null or u.expires_on <= now() then
      raise exception 'unit_unavailable:%', b;
    end if;
    -- The stored product must match the requested component before blood-type compatibility is checked.
    if u.component <> r.component then
      raise exception 'incompatible_component:%', b;
    end if;
    if not public.can_donate_component(u.blood_type, r.blood_type, r.component) then
      raise exception 'incompatible_unit:%', b;
    end if;
    update public.blood_units
    set status = 'reserved', reserved_by = r.requester_id, reserved_at = now(),
        reservation_note = 'Blood-bank hold for ' || coalesce(r.legacy_id, r.id::text)
    where barcode = b;
    insert into public.request_units (request_id, barcode) values (p_request_id, b)
    on conflict do nothing;
  end loop;

  update public.requests
  set status = 'open', reviewed_by = auth.uid(), verified_at = now(),
      review_note = null, updated_at = now()
  where id = p_request_id;

  insert into public.request_status_history (request_id, from_status, to_status, actor_id)
  values (p_request_id, 'pending_review', 'open', auth.uid());

  insert into public.activity_events (kind, actor_id, subject_id, summary, metadata)
  values ('request_verified', auth.uid(), r.requester_id,
          'Verified request ' || coalesce(r.legacy_id, r.id::text),
          jsonb_build_object('request_id', p_request_id, 'units', p_unit_ids));

  return true;
end;
$$;
