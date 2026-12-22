-- Local-only regression test for migration 20261129120617.
-- Run against a disposable/local Supabase database after applying migrations.
-- The transaction rolls back all fixtures; do not run against production.

BEGIN;

SELECT set_config('tabang.request_test.owner_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.request_test.donor_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.request_test.member_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.request_test.staff_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.request_test.submit_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.request_test.response_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.request_test.closed_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.request_test.staff_cancel_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.request_test.unexpired_cancel_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.request_test.expired_cancel_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.request_test.unexpired_barcode', 'RQ-CANCEL-UNEXPIRED-' || gen_random_uuid()::text, true);
SELECT set_config('tabang.request_test.expired_barcode', 'RQ-CANCEL-EXPIRED-' || gen_random_uuid()::text, true);

INSERT INTO auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
  created_at, updated_at
)
VALUES
  (current_setting('tabang.request_test.owner_id')::uuid,
   '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   current_setting('tabang.request_test.owner_id') || '@request-test.invalid',
   '', now(), '{}', '{}', now(), now()),
  (current_setting('tabang.request_test.donor_id')::uuid,
   '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   current_setting('tabang.request_test.donor_id') || '@request-test.invalid',
   '', now(), '{}', '{}', now(), now()),
  (current_setting('tabang.request_test.member_id')::uuid,
   '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   current_setting('tabang.request_test.member_id') || '@request-test.invalid',
   '', now(), '{}', '{}', now(), now()),
  (current_setting('tabang.request_test.staff_id')::uuid,
   '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   current_setting('tabang.request_test.staff_id') || '@request-test.invalid',
   '', now(), '{}', '{}', now(), now());

UPDATE public.profiles
SET role = 'donor', status = 'verified', blood_type = 'O_NEG',
    birth_date = ((now() AT TIME ZONE 'Asia/Manila')::date - interval '30 years')::date,
    weight_kg = 65, is_available = true, last_active_at = now(),
    blood_card_verified = true, last_donation_date = NULL
WHERE id = current_setting('tabang.request_test.donor_id')::uuid;

UPDATE public.profiles
SET role = 'staff', status = 'verified'
WHERE id = current_setting('tabang.request_test.staff_id')::uuid;

-- Pick the next real slot from chapter_settings using the same Digos-local
-- weekday/Saturday hours that the RPC validates.
SELECT set_config(
  'tabang.request_test.slot',
  (
    SELECT slot.local_slot AT TIME ZONE 'Asia/Manila'
    FROM (
      SELECT date_trunc('day', now() AT TIME ZONE 'Asia/Manila')
             + days.day_offset * interval '1 day'
             + hours.hour_offset * interval '1 hour' AS local_slot
      FROM generate_series(0, 21) AS days(day_offset)
      CROSS JOIN generate_series(0, 23) AS hours(hour_offset)
    ) AS slot
    CROSS JOIN public.chapter_settings AS settings
    WHERE settings.id = 1
      AND slot.local_slot > (now() AT TIME ZONE 'Asia/Manila')
      AND date_trunc('hour', slot.local_slot) = slot.local_slot
      AND CASE extract(isodow FROM slot.local_slot)::integer
            WHEN 6 THEN extract(hour FROM slot.local_slot)::smallint = ANY(settings.blood_bank_saturday_hours)
            WHEN 7 THEN false
            ELSE extract(hour FROM slot.local_slot)::smallint = ANY(settings.blood_bank_weekday_hours)
          END
    ORDER BY slot.local_slot
    LIMIT 1
  )::text,
  true
);

-- Supply the three required private Storage objects for submit_request,
-- plus two objects for cleanup-policy regression tests.
INSERT INTO storage.objects (bucket_id, name, metadata)
VALUES
  (
    'request-documents',
    current_setting('tabang.request_test.owner_id') || '/' ||
      current_setting('tabang.request_test.submit_id') || '/doctors_form.pdf',
    '{"mimetype":"application/pdf","size":3}'
  ),
  (
    'request-documents',
    current_setting('tabang.request_test.owner_id') || '/' ||
      current_setting('tabang.request_test.submit_id') || '/transfusion_slip.pdf',
    '{"mimetype":"application/pdf","size":3}'
  ),
  (
    'request-documents',
    current_setting('tabang.request_test.owner_id') || '/' ||
      current_setting('tabang.request_test.submit_id') || '/patient_id.jpg',
    '{"mimetype":"image/jpeg","size":3}'
  ),
  (
    'request-documents',
    current_setting('tabang.request_test.owner_id') || '/cleanup-unattached.png',
    '{"mimetype":"image/png","size":3}'
  ),
  (
    'request-documents',
    current_setting('tabang.request_test.member_id') || '/cleanup-other-owner.png',
    '{"mimetype":"image/png","size":3}'
  );

INSERT INTO public.requests (
  id, requester_id, patient_alias, blood_type, component, units_needed,
  hospital, barangay, urgency, status, source, post_to_donor_network
)
VALUES
  (current_setting('tabang.request_test.response_id')::uuid,
   current_setting('tabang.request_test.owner_id')::uuid,
   'Response test patient', 'O_NEG', 'PACKED_RBC', 1,
   'Digos Provincial Hospital', 'Zone 2', 'urgent', 'open',
   'donor_network', true),
  (current_setting('tabang.request_test.closed_id')::uuid,
   current_setting('tabang.request_test.owner_id')::uuid,
   'Closed test patient', 'O_NEG', 'PACKED_RBC', 1,
   'Digos Provincial Hospital', 'Zone 2', 'urgent', 'cancelled',
   'donor_network', true),
  (current_setting('tabang.request_test.staff_cancel_id')::uuid,
   current_setting('tabang.request_test.owner_id')::uuid,
   'Staff cancellation patient', 'O_NEG', 'PACKED_RBC', 1,
   'Digos Provincial Hospital', 'Zone 2', 'urgent', 'pending_review',
   'donor_network', true),
  (current_setting('tabang.request_test.unexpired_cancel_id')::uuid,
   current_setting('tabang.request_test.owner_id')::uuid,
   'Unexpired unit cancellation patient', 'O_NEG', 'PACKED_RBC', 1,
   'Digos Provincial Hospital', 'Zone 2', 'urgent', 'pending_review',
   'donor_network', true),
  (current_setting('tabang.request_test.expired_cancel_id')::uuid,
   current_setting('tabang.request_test.owner_id')::uuid,
   'Expired unit cancellation patient', 'O_NEG', 'PACKED_RBC', 1,
   'Digos Provincial Hospital', 'Zone 2', 'urgent', 'pending_review',
   'donor_network', true);

INSERT INTO public.blood_units (
  barcode, blood_type, component, status, collected_on, expires_on,
  reserved_by, reservation_note, reserved_at
)
VALUES
  (current_setting('tabang.request_test.unexpired_barcode'),
   'O_NEG', 'PACKED_RBC', 'reserved', current_date, now() + interval '1 day',
   current_setting('tabang.request_test.owner_id')::uuid,
   'Regression test reservation', now()),
  (current_setting('tabang.request_test.expired_barcode'),
   'O_NEG', 'PACKED_RBC', 'reserved', current_date - 30, now() - interval '1 day',
   current_setting('tabang.request_test.owner_id')::uuid,
   'Regression test reservation', now());

INSERT INTO public.request_units (request_id, barcode)
VALUES
  (current_setting('tabang.request_test.unexpired_cancel_id')::uuid,
   current_setting('tabang.request_test.unexpired_barcode')),
  (current_setting('tabang.request_test.expired_cancel_id')::uuid,
   current_setting('tabang.request_test.expired_barcode'));

CREATE FUNCTION pg_temp.assert_request_error(p_statement text, p_expected text)
RETURNS void
LANGUAGE plpgsql
AS $function$
DECLARE
  actual_message text;
BEGIN
  BEGIN
    EXECUTE p_statement;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS actual_message = MESSAGE_TEXT;
    IF actual_message = p_expected THEN
      RETURN;
    END IF;
    RAISE;
  END;
  RAISE EXCEPTION 'expected error "%" from: %', p_expected, p_statement;
END;
$function$;

DO $rpc_privileges$
BEGIN
  IF has_function_privilege(
       'anon',
       'public.submit_request(uuid,text,public.blood_type,public.blood_component,smallint,text,text,public.request_urgency,text,timestamptz,boolean,jsonb)',
       'EXECUTE'
     ) OR NOT has_function_privilege(
       'authenticated',
       'public.submit_request(uuid,text,public.blood_type,public.blood_component,smallint,text,text,public.request_urgency,text,timestamptz,boolean,jsonb)',
       'EXECUTE'
     ) THEN
    RAISE EXCEPTION 'submit_request grants are incorrect';
  END IF;
  IF has_function_privilege('anon', 'public.cancel_request(uuid)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.cancel_request(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'cancel_request grants are incorrect';
  END IF;
  IF has_function_privilege('anon', 'public.respond_to_request(uuid,text)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.respond_to_request(uuid,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'respond_to_request grants are incorrect';
  END IF;
  IF has_function_privilege(
       'anon',
       'public.get_request_stock_count(public.blood_type,public.blood_component)',
       'EXECUTE'
     ) OR NOT has_function_privilege(
       'authenticated',
       'public.get_request_stock_count(public.blood_type,public.blood_component)',
       'EXECUTE'
     ) THEN
    RAISE EXCEPTION 'get_request_stock_count grants are incorrect';
  END IF;
  IF has_function_privilege('anon', 'public.verify_request(uuid,text[])', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.verify_request(uuid,text[])', 'EXECUTE') THEN
    RAISE EXCEPTION 'verify_request grants are incorrect';
  END IF;
  IF has_function_privilege('anon', 'public.reject_request(uuid,text)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.reject_request(uuid,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'reject_request grants are incorrect';
  END IF;
  IF has_function_privilege('anon', 'public.mark_request_fulfilled(uuid)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.mark_request_fulfilled(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'mark_request_fulfilled grants are incorrect';
  END IF;
END;
$rpc_privileges$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', current_setting('tabang.request_test.owner_id'), true);

DO $successful_submission$
DECLARE
  created jsonb;
BEGIN
  created := public.submit_request(
    current_setting('tabang.request_test.submit_id')::uuid,
    'Request test patient', 'O_NEG', 'PACKED_RBC', 1,
    'Philippine Red Cross — Davao del Sur Chapter', 'Zone 2', 'urgent', NULL,
    current_setting('tabang.request_test.slot')::timestamptz,
    true,
    jsonb_build_array(
      jsonb_build_object('kind','doctors_form','file_name','doctor.pdf','storage_path',current_setting('tabang.request_test.owner_id') || '/' || current_setting('tabang.request_test.submit_id') || '/doctors_form.pdf','mime_type','application/pdf','size_bytes',3),
      jsonb_build_object('kind','transfusion_slip','file_name','slip.pdf','storage_path',current_setting('tabang.request_test.owner_id') || '/' || current_setting('tabang.request_test.submit_id') || '/transfusion_slip.pdf','mime_type','application/pdf','size_bytes',3),
      jsonb_build_object('kind','patient_id','file_name','patient.jpg','storage_path',current_setting('tabang.request_test.owner_id') || '/' || current_setting('tabang.request_test.submit_id') || '/patient_id.jpg','mime_type','image/jpeg','size_bytes',3)
    )
  );
  IF created ->> 'requester_id' <> auth.uid()::text
     OR created ->> 'status' <> 'pending_review'
     OR created ->> 'hospital' <> 'Philippine Red Cross - Davao del Sur Chapter'
     OR NOT EXISTS (
       SELECT 1 FROM public.request_documents
       WHERE request_id = (created ->> 'id')::uuid
         AND uploaded_by = auth.uid()
     ) THEN
    RAISE EXCEPTION 'submitted request identity, status, or documents are incorrect';
  END IF;
END;
$successful_submission$;
-- Test Storage cleanup permissions as the authenticated request owner.
DO $storage_cleanup_policy$
DECLARE
  v_deleted_rows integer;

  v_own_path text :=
    current_setting('tabang.request_test.owner_id')
    || '/cleanup-unattached.png';

  v_other_path text :=
    current_setting('tabang.request_test.member_id')
    || '/cleanup-other-owner.png';

  v_attached_path text :=
    current_setting('tabang.request_test.owner_id')
    || '/'
    || current_setting('tabang.request_test.submit_id')
    || '/doctors_form.pdf';
BEGIN
  -- 1. Owner can delete their own unattached upload.
  IF NOT public.can_delete_unattached_request_document(v_own_path) THEN
    RAISE EXCEPTION 'owner cleanup incorrectly rejected unattached upload';
  END IF;

  DELETE FROM storage.objects
  WHERE bucket_id = 'request-documents'
    AND name = v_own_path;

  GET DIAGNOSTICS v_deleted_rows = ROW_COUNT;

  IF v_deleted_rows <> 1 THEN
    RAISE EXCEPTION 'owner could not delete their own unattached upload';
  END IF;

  -- 2. Owner cannot delete another user's upload.
  IF public.can_delete_unattached_request_document(v_other_path) THEN
    RAISE EXCEPTION 'cleanup allowed access to another user folder';
  END IF;

  DELETE FROM storage.objects
  WHERE bucket_id = 'request-documents'
    AND name = v_other_path;

  GET DIAGNOSTICS v_deleted_rows = ROW_COUNT;

  IF v_deleted_rows <> 0 THEN
    RAISE EXCEPTION 'owner deleted another user upload';
  END IF;

  -- 3. Owner cannot delete an upload attached to a submitted request.
  IF public.can_delete_unattached_request_document(v_attached_path) THEN
    RAISE EXCEPTION 'cleanup allowed deletion of an attached document';
  END IF;

  DELETE FROM storage.objects
  WHERE bucket_id = 'request-documents'
    AND name = v_attached_path;

  GET DIAGNOSTICS v_deleted_rows = ROW_COUNT;

  IF v_deleted_rows <> 0 THEN
    RAISE EXCEPTION 'owner deleted an attached request document';
  END IF;
END;
$storage_cleanup_policy$;

-- Test staff cleanup permissions.
SELECT set_config(
  'request.jwt.claim.sub',
  current_setting('tabang.request_test.staff_id'),
  true
);

DO $staff_storage_cleanup$
DECLARE
  v_deleted_rows integer;
  v_other_path text :=
    current_setting('tabang.request_test.member_id')
    || '/cleanup-other-owner.png';
  v_attached_path text :=
    current_setting('tabang.request_test.owner_id')
    || '/'
    || current_setting('tabang.request_test.submit_id')
    || '/doctors_form.pdf';
BEGIN
  -- Staff can delete another user's unattached upload.
  IF NOT public.can_delete_unattached_request_document(v_other_path) THEN
    RAISE EXCEPTION 'staff cleanup incorrectly rejected unattached upload';
  END IF;

  DELETE FROM storage.objects
  WHERE bucket_id = 'request-documents'
    AND name = v_other_path;

  GET DIAGNOSTICS v_deleted_rows = ROW_COUNT;

  IF v_deleted_rows <> 1 THEN
    RAISE EXCEPTION 'staff could not delete unattached upload';
  END IF;

  -- Staff cannot delete a document attached to a request.
  IF public.can_delete_unattached_request_document(v_attached_path) THEN
    RAISE EXCEPTION 'staff cleanup allowed deletion of attached document';
  END IF;

  DELETE FROM storage.objects
  WHERE bucket_id = 'request-documents'
    AND name = v_attached_path;

  GET DIAGNOSTICS v_deleted_rows = ROW_COUNT;

  IF v_deleted_rows <> 0 THEN
    RAISE EXCEPTION 'staff deleted an attached request document';
  END IF;
END;
$staff_storage_cleanup$;

SELECT set_config(
  'request.jwt.claim.sub',
  current_setting('tabang.request_test.staff_id'),
  true
);
SELECT pg_temp.assert_request_error(
  format(
    'SELECT public.submit_request(%L::uuid,%L,%L::public.blood_type,%L::public.blood_component,1,%L,%L,%L::public.request_urgency,NULL,%L::timestamptz,true,%L::jsonb)',
    gen_random_uuid(), 'Staff request', 'O_NEG', 'PACKED_RBC',
    'Digos Provincial Hospital', 'Zone 2', 'urgent',
    current_setting('tabang.request_test.slot'), '[]'
  ),
  'request_not_allowed'
);

SELECT set_config('request.jwt.claim.sub', current_setting('tabang.request_test.member_id'), true);
SELECT pg_temp.assert_request_error(
  format('SELECT public.cancel_request(%L::uuid)', current_setting('tabang.request_test.submit_id')),
  'not_allowed'
);

RESET ROLE;
UPDATE public.requests
SET status = 'fulfilled', fulfilled_at = now(), units_fulfilled = units_needed
WHERE id = current_setting('tabang.request_test.submit_id')::uuid;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', current_setting('tabang.request_test.owner_id'), true);
SELECT pg_temp.assert_request_error(
  format('SELECT public.cancel_request(%L::uuid)', current_setting('tabang.request_test.submit_id')),
  'cannot_cancel_request'
);

SELECT set_config('request.jwt.claim.sub', current_setting('tabang.request_test.donor_id'), true);
DO $successful_response$
DECLARE
  response public.request_responses;
BEGIN
  response := public.respond_to_request(
    current_setting('tabang.request_test.response_id')::uuid,
    'Available tomorrow'
  );
  IF response.donor_id <> auth.uid()
     OR response.status <> 'pending'::public.response_status
     OR (SELECT status FROM public.request_public WHERE id = response.request_id)
          <> 'open'::public.request_status THEN
    RAISE EXCEPTION 'response identity or request/response statuses are incorrect';
  END IF;
END;
$successful_response$;

SELECT pg_temp.assert_request_error(
  format('SELECT public.respond_to_request(%L::uuid,NULL)', current_setting('tabang.request_test.response_id')),
  'duplicate_response'
);

SELECT set_config('request.jwt.claim.sub', current_setting('tabang.request_test.member_id'), true);
SELECT pg_temp.assert_request_error(
  format('SELECT public.respond_to_request(%L::uuid,NULL)', current_setting('tabang.request_test.response_id')),
  'donor_only'
);

SELECT set_config('request.jwt.claim.sub', current_setting('tabang.request_test.donor_id'), true);
SELECT pg_temp.assert_request_error(
  format('SELECT public.respond_to_request(%L::uuid,NULL)', current_setting('tabang.request_test.closed_id')),
  'request_not_accepting_responses'
);

SELECT set_config('request.jwt.claim.sub', current_setting('tabang.request_test.owner_id'), true);
SELECT pg_temp.assert_request_error(
  format('SELECT public.respond_to_request(%L::uuid,NULL)', current_setting('tabang.request_test.response_id')),
  'request_owner_cannot_respond'
);

SELECT set_config('request.jwt.claim.sub', current_setting('tabang.request_test.staff_id'), true);
SELECT public.cancel_request(current_setting('tabang.request_test.staff_cancel_id')::uuid);

SELECT set_config('request.jwt.claim.sub', current_setting('tabang.request_test.owner_id'), true);
SELECT public.cancel_request(current_setting('tabang.request_test.response_id')::uuid);
SELECT public.cancel_request(current_setting('tabang.request_test.unexpired_cancel_id')::uuid);
SELECT public.cancel_request(current_setting('tabang.request_test.expired_cancel_id')::uuid);

DO $cancel_status_consistency$
BEGIN
  IF (SELECT status FROM public.requests
      WHERE id = current_setting('tabang.request_test.response_id')::uuid)
       <> 'cancelled'::public.request_status
     OR (SELECT status FROM public.request_responses
         WHERE request_id = current_setting('tabang.request_test.response_id')::uuid)
       <> 'declined'::public.response_status THEN
    RAISE EXCEPTION 'cancellation did not close its response consistently';
  END IF;
  IF (SELECT status FROM public.requests
      WHERE id = current_setting('tabang.request_test.staff_cancel_id')::uuid)
       <> 'cancelled'::public.request_status THEN
    RAISE EXCEPTION 'authorized staff could not cancel a request';
  END IF;
END;
$cancel_status_consistency$;

RESET ROLE;
DO $cancel_released_unit_expiry$
BEGIN
  IF NOT EXISTS (
       SELECT 1 FROM public.blood_units AS unit
       WHERE unit.barcode = current_setting('tabang.request_test.unexpired_barcode')
         AND unit.status = 'available'::public.unit_status
         AND unit.reserved_by IS NULL
         AND unit.reservation_note IS NULL
         AND unit.reserved_at IS NULL
     ) THEN
    RAISE EXCEPTION 'cancellation did not release the unexpired unit as available';
  END IF;
  IF NOT EXISTS (
       SELECT 1 FROM public.blood_units AS unit
       WHERE unit.barcode = current_setting('tabang.request_test.expired_barcode')
         AND unit.status = 'expired'::public.unit_status
         AND unit.reserved_by IS NULL
         AND unit.reservation_note IS NULL
         AND unit.reserved_at IS NULL
     ) THEN
    RAISE EXCEPTION 'cancellation did not preserve the expired unit status and clear reservation fields';
  END IF;
END;
$cancel_released_unit_expiry$;
ROLLBACK;
