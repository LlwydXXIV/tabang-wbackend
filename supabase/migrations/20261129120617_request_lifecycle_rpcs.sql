-- Persistent request submission, cancellation, and donor response operations.
-- Adds RPCs, an owner-scoped Storage cleanup policy, and response Realtime.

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


CREATE OR REPLACE FUNCTION public.cancel_request(p_request_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_actor_id uuid := auth.uid();
  v_request public.requests;
BEGIN
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT request.*
  INTO v_request
  FROM public.requests AS request
  WHERE request.id = p_request_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'request_not_found';
  END IF;
  IF v_request.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'request_not_found';
  END IF;

  IF v_request.requester_id <> v_actor_id AND NOT public.is_staff() THEN
    RAISE EXCEPTION 'not_allowed';
  END IF;

  IF v_request.status NOT IN (
    'pending_review'::public.request_status,
    'open'::public.request_status,
    'matched'::public.request_status
  ) THEN
    RAISE EXCEPTION 'cannot_cancel_request';
  END IF;

  WITH released AS (
    UPDATE public.request_units
    SET released_at = now(), released_by = v_actor_id
    WHERE request_id = p_request_id AND released_at IS NULL
    RETURNING barcode
  )
  UPDATE public.blood_units AS unit
  SET status = CASE
        WHEN COALESCE(unit.expires_on <= now(), false)
          THEN 'expired'::public.unit_status
        ELSE 'available'::public.unit_status
      END,
      reserved_by = NULL,
      reservation_note = NULL,
      reserved_at = NULL
  WHERE unit.barcode IN (SELECT barcode FROM released)
    AND unit.status = 'reserved'::public.unit_status
    AND unit.reserved_by = v_request.requester_id;

  UPDATE public.request_responses
  SET status = 'declined'::public.response_status,
      updated_at = now()
  WHERE request_id = p_request_id
    AND status IN (
      'pending'::public.response_status,
      'selected'::public.response_status
    );

  UPDATE public.requests
  SET status = 'cancelled'::public.request_status,
      cancelled_at = now(),
      updated_at = now()
  WHERE id = p_request_id;

  INSERT INTO public.request_status_history (
    request_id, from_status, to_status, actor_id
  ) VALUES (
    p_request_id, v_request.status,
    'cancelled'::public.request_status, v_actor_id
  );

  RETURN true;
END;
$function$;


CREATE OR REPLACE FUNCTION public.respond_to_request(
  p_request_id uuid,
  p_message text DEFAULT NULL
)
RETURNS public.request_responses
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_donor_id uuid := auth.uid();
  v_request public.requests;
  v_donor public.profiles;
  v_local_today date := (now() AT TIME ZONE 'Asia/Manila')::date;
  v_min_age integer;
  v_max_age integer;
  v_min_weight numeric(5,2);
  v_away_after_days integer;
  v_cooldown_days integer;
  v_response public.request_responses;
BEGIN
  IF v_donor_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  -- This lock serializes responses with cancellation and other responses for
  -- the same request. The unique(request_id, donor_id) index is a second guard.
  SELECT request.*
  INTO v_request
  FROM public.requests AS request
  WHERE request.id = p_request_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'request_not_found';
  END IF;

  IF v_request.requester_id = v_donor_id THEN
    RAISE EXCEPTION 'request_owner_cannot_respond';
  END IF;
  IF v_request.status <> 'open'::public.request_status
     OR v_request.deleted_at IS NOT NULL
     OR v_request.source <> 'donor_network'::public.request_source
     OR NOT v_request.post_to_donor_network
     OR v_request.units_fulfilled >= v_request.units_needed THEN
    RAISE EXCEPTION 'request_not_accepting_responses';
  END IF;

  SELECT profile.*
  INTO v_donor
  FROM public.profiles AS profile
  WHERE profile.id = v_donor_id
    AND profile.deleted_at IS NULL
  FOR SHARE;
  IF NOT FOUND OR v_donor.role <> 'donor'::public.user_role THEN
    RAISE EXCEPTION 'donor_only';
  END IF;

  SELECT settings.min_age, settings.max_age, settings.min_weight_kg,
         settings.away_after_days
  INTO v_min_age, v_max_age, v_min_weight, v_away_after_days
  FROM public.chapter_settings AS settings
  WHERE settings.id = 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'chapter_settings_missing';
  END IF;
  SELECT component.cooldown_days
  INTO v_cooldown_days
  FROM public.blood_components AS component
  WHERE component.code = v_request.component;
  IF v_cooldown_days IS NULL THEN
    RAISE EXCEPTION 'component_settings_missing';
  END IF;

  IF v_donor.status <> 'verified'::public.account_status
     OR NOT v_donor.blood_card_verified
     OR v_donor.blood_type IS NULL
     OR v_donor.birth_date IS NULL
     OR v_donor.birth_date > (v_local_today - make_interval(years => v_min_age))::date
     OR v_donor.birth_date < (v_local_today - make_interval(years => v_max_age))::date
     OR v_donor.weight_kg IS NULL
     OR v_donor.weight_kg < v_min_weight
     OR NOT v_donor.is_available
     OR (v_donor.last_active_at IS NOT NULL
         AND v_donor.last_active_at <= now() - make_interval(days => v_away_after_days))
     OR (v_donor.allowed_components IS NOT NULL
         AND NOT (v_request.component = ANY(v_donor.allowed_components)))
     OR (v_donor.last_donation_date IS NOT NULL
         AND v_donor.last_donation_date + v_cooldown_days > v_local_today) THEN
    RAISE EXCEPTION 'donor_not_eligible';
  END IF;

  IF NOT public.can_donate_component(
    v_donor.blood_type, v_request.blood_type, v_request.component
  ) THEN
    RAISE EXCEPTION 'incompatible_blood_type';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.request_responses AS existing
    WHERE existing.request_id = p_request_id
      AND existing.donor_id = v_donor_id
  ) THEN
    RAISE EXCEPTION 'duplicate_response';
  END IF;

  INSERT INTO public.request_responses (
    request_id, donor_id, donor_handle_snapshot, message, status
  ) VALUES (
    p_request_id, v_donor_id, v_donor.public_handle,
    nullif(btrim(coalesce(p_message, '')), ''),
    'pending'::public.response_status
  ) RETURNING * INTO v_response;

  INSERT INTO public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) VALUES (
    v_request.requester_id,
    'response'::public.notification_kind,
    'New donor response',
    v_donor.public_handle || ' responded to your blood request.',
    'requests',
    p_request_id
  );

  RETURN v_response;
END;
$function$;

-- Explicitly assign ownership of lifecycle RPCs to postgres.
ALTER FUNCTION public.get_request_stock_count(
  public.blood_type,
  public.blood_component
) OWNER TO postgres;

ALTER FUNCTION public.submit_request(
  uuid,
  text,
  public.blood_type,
  public.blood_component,
  smallint,
  text,
  text,
  public.request_urgency,
  text,
  timestamptz,
  boolean,
  jsonb
) OWNER TO postgres;

ALTER FUNCTION public.cancel_request(uuid)
  OWNER TO postgres;

ALTER FUNCTION public.respond_to_request(uuid, text)
  OWNER TO postgres;

REVOKE ALL PRIVILEGES ON FUNCTION public.get_request_stock_count(public.blood_type, public.blood_component)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_request_stock_count(public.blood_type, public.blood_component)
  TO authenticated;

REVOKE ALL PRIVILEGES ON FUNCTION public.submit_request(
  uuid, text, public.blood_type, public.blood_component, smallint, text, text,
  public.request_urgency, text, timestamptz, boolean, jsonb
)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.submit_request(
  uuid, text, public.blood_type, public.blood_component, smallint, text, text,
  public.request_urgency, text, timestamptz, boolean, jsonb
)
  TO authenticated;

REVOKE ALL PRIVILEGES ON FUNCTION public.cancel_request(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cancel_request(uuid)
  TO authenticated;

REVOKE ALL PRIVILEGES ON FUNCTION public.respond_to_request(uuid, text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.respond_to_request(uuid, text)
  TO authenticated;

-- These staff-side SECURITY DEFINER RPCs predate this migration. Remove their
-- default PUBLIC execute grants and expose them only to authenticated users;
-- each function still performs its own staff/admin authorization check.
REVOKE ALL PRIVILEGES ON FUNCTION public.verify_request(uuid, text[])
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.verify_request(uuid, text[])
  TO authenticated;

REVOKE ALL PRIVILEGES ON FUNCTION public.reject_request(uuid, text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.reject_request(uuid, text)
  TO authenticated;

REVOKE ALL PRIVILEGES ON FUNCTION public.mark_request_fulfilled(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.mark_request_fulfilled(uuid)
  TO authenticated;

-- Check document references without being restricted by the caller's
-- request_documents SELECT policy.
CREATE OR REPLACE FUNCTION public.can_delete_unattached_request_document(
  p_storage_path text
)
RETURNS boolean
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL OR p_storage_path IS NULL THEN
    RETURN false;
  END IF;

  -- Allow the file owner or active staff/admin to perform cleanup.
  IF NOT public.is_staff()
     AND (storage.foldername(p_storage_path))[1]
         IS DISTINCT FROM v_user_id::text THEN
    RETURN false;
  END IF;

  -- Use exactly the same lock as submit_request().
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_storage_path, 0)
  );

  -- VOLATILE PL/pgSQL obtains a fresh snapshot for this query after
  -- acquiring the lock, so committed document references are visible.
  RETURN NOT EXISTS (
    SELECT 1
    FROM public.request_documents AS document
    WHERE document.storage_path = p_storage_path
  );
END;
$function$;

-- Ensure the helper can check all document references despite RLS.
ALTER FUNCTION public.can_delete_unattached_request_document(text)
  OWNER TO postgres;

REVOKE ALL PRIVILEGES ON FUNCTION
  public.can_delete_unattached_request_document(text)
  FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION
  public.can_delete_unattached_request_document(text)
  TO authenticated;

-- Owners and active staff can delete uploaded files only when no
-- request document record references them.
DROP POLICY IF EXISTS request_documents_delete_unattached_own
  ON storage.objects;

CREATE POLICY request_documents_delete_unattached_own
  ON storage.objects
  FOR DELETE
  TO authenticated
  USING (
    bucket_id = 'request-documents'
    AND public.can_delete_unattached_request_document(name)
  );

-- Remove the previous broad staff policy.
-- Owners and authorized staff are handled by the cleanup helper above.
DROP POLICY IF EXISTS request_documents_delete
  ON storage.objects;

  -- Documents must belong to the authenticated requester's own folder.
DROP POLICY IF EXISTS request_documents_insert_own
  ON public.request_documents;

CREATE POLICY request_documents_insert_own
  ON public.request_documents
  FOR INSERT
  TO authenticated
  WITH CHECK (
    uploaded_by = auth.uid()
    AND (storage.foldername(storage_path))[1] = auth.uid()::text
    AND (storage.foldername(storage_path))[2] = request_id::text
    AND EXISTS (
      SELECT 1
      FROM public.requests AS request
      WHERE request.id = request_documents.request_id
        AND request.requester_id = auth.uid()
    )
  );

-- Requesters and donors can refresh their own response lists from the existing
-- RLS-scoped request_responses table. Keep all current publication members.
DO $publication$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime'
      AND schemaname = 'public'
      AND tablename = 'request_responses'
  ) THEN
    EXECUTE 'ALTER PUBLICATION supabase_realtime ADD TABLE public.request_responses';
  END IF;
END;
$publication$;
