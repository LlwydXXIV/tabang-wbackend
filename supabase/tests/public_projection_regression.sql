-- Local-only regression test. Run against a disposable/local Supabase database
-- after applying migrations 00100, 00200, 00300, 20261127000100 and
-- 20261222160000. The transaction rolls back
-- all fixtures and trigger effects. Do not run against production.

BEGIN;

SELECT set_config('tabang.test.donor_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.test.staff_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.test.approved_drive_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.test.pending_drive_id', gen_random_uuid()::text, true);

INSERT INTO auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
  created_at, updated_at
)
VALUES
  (
    current_setting('tabang.test.donor_id')::uuid,
    '00000000-0000-0000-0000-000000000000',
    'authenticated', 'authenticated',
    current_setting('tabang.test.donor_id') || '@projection-test.invalid',
    '', now(), '{}', '{"barangay":"Zone 1"}', now(), now()
  ),
  (
    current_setting('tabang.test.staff_id')::uuid,
    '00000000-0000-0000-0000-000000000000',
    'authenticated', 'authenticated',
    current_setting('tabang.test.staff_id') || '@projection-test.invalid',
    '', now(), '{}', '{"barangay":"Zone 1"}', now(), now()
  );

UPDATE public.profiles
SET role = 'donor',
    status = 'verified',
    blood_type = 'O_POS',
    birth_date = (current_date - interval '30 years')::date,
    weight_kg = 65,
    is_available = true,
    last_active_at = now(),
    blood_card_verified = true,
    share_barangay = true,
    barangay = 'Zone 1',
    total_donations = 7,
    last_donation_date = current_date - 100,
    last_donation_component = 'PACKED_RBC'
WHERE id = current_setting('tabang.test.donor_id')::uuid;

UPDATE public.profiles
SET role = 'staff', status = 'verified'
WHERE id = current_setting('tabang.test.staff_id')::uuid;

INSERT INTO public.blood_drives (
  id, title, venue, barangay, starts_at, ends_at, expected_donors,
  approval, proposed_by, review_note
)
VALUES
  (
    current_setting('tabang.test.approved_drive_id')::uuid,
    'Projection approved drive', 'Test venue', 'Zone 1',
    now() + interval '1 day', now() + interval '1 day 8 hours', 10,
    'approved', current_setting('tabang.test.staff_id')::uuid,
    'private review note'
  ),
  (
    current_setting('tabang.test.pending_drive_id')::uuid,
    'Projection pending drive', 'Test venue', 'Zone 1',
    now() + interval '2 days', now() + interval '2 days 8 hours', 10,
    'pending', current_setting('tabang.test.staff_id')::uuid,
    'private pending note'
  );

DO $schema_checks$
DECLARE
  actual_columns text[];
  expected_drive_columns constant text[] := ARRAY[
    'id', 'legacy_id', 'title', 'venue', 'barangay', 'starts_at', 'ends_at',
    'expected_donors', 'is_open_for_registration', 'photo_path', 'lat', 'lng',
    'approval', 'proposed_by', 'reviewed_by', 'review_note', 'created_at',
    'updated_at'
  ];
  expected_donor_columns constant text[] := ARRAY[
    'user_id', 'public_handle', 'blood_type', 'barangay', 'account_status',
    'blood_card_verified', 'is_available', 'last_donation_date',
    'last_donation_component', 'total_donations', 'last_active_at',
    'is_eligible', 'eligibility_blocker', 'eligible_from', 'days_remaining',
    'eligibility_reason', 'updated_at'
  ];
  expected_public_drive_columns constant text[] := ARRAY[
    'id', 'legacy_id', 'title', 'venue', 'barangay', 'starts_at', 'ends_at',
    'expected_donors', 'is_open_for_registration', 'photo_path', 'lat', 'lng',
    'approval'
  ];
  expected_public_donor_columns constant text[] := ARRAY[
    'user_id', 'blood_type', 'barangay'
  ];
  expected_chat_directory_columns constant text[] := ARRAY[
    'user_id', 'alias', 'role', 'barangay'
  ];
  publication_tables text[];
BEGIN
  SELECT array_agg(column_name::text ORDER BY ordinal_position)
  INTO actual_columns
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'blood_drives';

  IF actual_columns IS DISTINCT FROM expected_drive_columns THEN
    RAISE EXCEPTION 'blood_drives columns changed; review column privilege revocation';
  END IF;

  SELECT array_agg(column_name::text ORDER BY ordinal_position)
  INTO actual_columns
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'donor_directory';

  IF actual_columns IS DISTINCT FROM expected_donor_columns THEN
    RAISE EXCEPTION 'donor_directory columns changed; review column privilege revocation';
  END IF;

  SELECT array_agg(column_name::text ORDER BY ordinal_position)
  INTO actual_columns
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'donor_directory_public';

  IF actual_columns IS DISTINCT FROM expected_public_donor_columns THEN
    RAISE EXCEPTION 'donor_directory_public contains an unexpected column';
  END IF;

  SELECT array_agg(column_name::text ORDER BY ordinal_position)
  INTO actual_columns
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'blood_drives_public';

  IF actual_columns IS DISTINCT FROM expected_public_drive_columns THEN
    RAISE EXCEPTION 'blood_drives_public contains an unexpected column';
  END IF;

  SELECT array_agg(column_name::text ORDER BY ordinal_position)
  INTO actual_columns
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'chat_directory_public';

  IF actual_columns IS DISTINCT FROM expected_chat_directory_columns THEN
    RAISE EXCEPTION 'chat_directory_public contains unexpected or private columns';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'chat_directory_public'
      AND column_name IN (
        'full_name', 'first_name', 'middle_name', 'last_name',
        'email', 'phone', 'birth_date', 'weight_kg', 'blood_type',
        'suspension_reason', 'deleted_at', 'photo_path'
      )
  ) THEN
    RAISE EXCEPTION 'private profile data leaked into chat recipient projection';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'blood_drives_public'
      AND column_name IN ('proposed_by', 'reviewed_by', 'review_note', 'created_at', 'updated_at')
  ) THEN
    RAISE EXCEPTION 'internal blood drive columns leaked into public projection';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'donor_directory_public'
      AND column_name IN (
        'is_eligible', 'eligibility_blocker', 'eligible_from', 'days_remaining',
        'last_donation_date', 'last_donation_component', 'total_donations',
        'account_status', 'blood_card_verified', 'last_active_at'
      )
  ) THEN
    RAISE EXCEPTION 'private donor eligibility or history columns leaked';
  END IF;

  SELECT array_agg(format('%I.%I', schemaname, tablename) ORDER BY schemaname, tablename)
  INTO publication_tables
  FROM pg_publication_tables
  WHERE pubname = 'supabase_realtime';

  IF publication_tables IS DISTINCT FROM ARRAY[
    'public.blood_drives_public',
    'public.donor_directory_public',
    'public.request_public',
    'public.request_responses'
  ]::text[] THEN
    RAISE EXCEPTION 'unexpected supabase_realtime membership: %', publication_tables;
  END IF;

  IF has_table_privilege('anon', 'public.donor_directory_public', 'SELECT')
     OR has_table_privilege('anon', 'public.donor_directory', 'SELECT')
     OR has_table_privilege('anon', 'public.blood_drives', 'SELECT') THEN
    RAISE EXCEPTION 'anonymous role can select a donor or drive source table';
  END IF;

  IF NOT has_table_privilege('authenticated', 'public.donor_directory_public', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.donor_directory', 'SELECT')
     OR has_table_privilege('authenticated', 'public.blood_drives', 'SELECT') THEN
    RAISE EXCEPTION 'authenticated donor or drive grants do not match the intended boundary';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM information_schema.columns c
    WHERE c.table_schema = 'public'
      AND c.table_name = 'blood_drives'
      AND (
        has_column_privilege('anon', 'public.blood_drives', c.column_name, 'SELECT')
        OR has_column_privilege('authenticated', 'public.blood_drives', c.column_name, 'SELECT')
      )
  ) THEN
    RAISE EXCEPTION 'anon or authenticated retains a source-table column grant';
  END IF;

  IF has_function_privilege('anon', 'public.staff_blood_drives(public.drive_approval)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.staff_blood_drives(public.drive_approval)', 'EXECUTE') THEN
    RAISE EXCEPTION 'staff_blood_drives RPC grants are incorrect';
  END IF;

  IF has_table_privilege('anon', 'public.chat_directory_public', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.chat_directory_public', 'SELECT') THEN
    RAISE EXCEPTION 'chat directory grants must be authenticated-only';
  END IF;

  -- Existing RLS-scoped direct workflows retain authenticated table grants.
  IF NOT has_table_privilege('authenticated', 'public.drive_interests', 'INSERT')
     OR NOT has_table_privilege('authenticated', 'public.request_documents', 'INSERT')
     OR NOT has_table_privilege('authenticated', 'public.notifications', 'UPDATE')
     OR NOT has_table_privilege('authenticated', 'public.profile_tab_seen', 'INSERT')
     OR NOT has_table_privilege('authenticated', 'public.chapter_settings', 'UPDATE') THEN
    RAISE EXCEPTION 'an existing authenticated table workflow lost its grant';
  END IF;
END;
$schema_checks$;

DO $donor_initially_eligible$
DECLARE
  donor_id uuid := current_setting('tabang.test.donor_id')::uuid;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.donor_directory WHERE user_id = donor_id AND is_eligible
  ) THEN
    RAISE EXCEPTION 'eligible donor missing from internal directory';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.donor_directory_public WHERE user_id = donor_id
  ) THEN
    RAISE EXCEPTION 'eligible donor missing from public directory';
  END IF;
END;
$donor_initially_eligible$;

UPDATE public.profiles
SET weight_kg = 49
WHERE id = current_setting('tabang.test.donor_id')::uuid;

DO $donor_becomes_ineligible$
DECLARE
  donor_id uuid := current_setting('tabang.test.donor_id')::uuid;
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.donor_directory_public WHERE user_id = donor_id
  ) THEN
    RAISE EXCEPTION 'newly ineligible donor remains in public directory';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.donor_directory
    WHERE user_id = donor_id
      AND NOT is_eligible
      AND eligibility_blocker = 'underweight'
  ) THEN
    RAISE EXCEPTION 'internal donor directory lost underweight detail';
  END IF;
END;
$donor_becomes_ineligible$;

UPDATE public.profiles
SET weight_kg = 65, birth_date = NULL
WHERE id = current_setting('tabang.test.donor_id')::uuid;

DO $missing_age_stays_internal$
DECLARE
  donor_id uuid := current_setting('tabang.test.donor_id')::uuid;
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.donor_directory_public WHERE user_id = donor_id
  ) THEN
    RAISE EXCEPTION 'donor with missing birth date remains public';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.donor_directory
    WHERE user_id = donor_id
      AND eligibility_blocker = 'age_missing'
      AND eligibility_reason = 'Birth date not recorded'
  ) THEN
    RAISE EXCEPTION 'full missing-age detail was not retained internally';
  END IF;
END;
$missing_age_stays_internal$;

UPDATE public.profiles
SET birth_date = (current_date - interval '30 years')::date,
    share_barangay = false
WHERE id = current_setting('tabang.test.donor_id')::uuid;

DO $donor_becomes_eligible$
DECLARE
  donor_id uuid := current_setting('tabang.test.donor_id')::uuid;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.donor_directory_public
    WHERE user_id = donor_id AND barangay IS NULL
  ) THEN
    RAISE EXCEPTION 'eligible donor was not restored with barangay hidden';
  END IF;
END;
$donor_becomes_eligible$;

SET LOCAL ROLE anon;
DO $anonymous_access$
DECLARE
  approved_id uuid := current_setting('tabang.test.approved_drive_id')::uuid;
  pending_id uuid := current_setting('tabang.test.pending_drive_id')::uuid;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.blood_drives_public WHERE id = approved_id
  ) THEN
    RAISE EXCEPTION 'anonymous user cannot see an approved public drive';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.blood_drives_public WHERE id = pending_id
  ) THEN
    RAISE EXCEPTION 'anonymous user can see a pending drive';
  END IF;
  IF EXISTS (SELECT 1 FROM public.request_public) THEN
    RAISE EXCEPTION 'anonymous user can see authenticated-only requests';
  END IF;
END;
$anonymous_access$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', current_setting('tabang.test.donor_id'), true);
DO $authenticated_donor_access$
DECLARE
  donor_id uuid := current_setting('tabang.test.donor_id')::uuid;
  staff_id uuid := current_setting('tabang.test.staff_id')::uuid;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.donor_directory_public WHERE user_id = donor_id
  ) THEN
    RAISE EXCEPTION 'authenticated community user cannot see eligible donor projection';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.chat_directory_public
    WHERE user_id = staff_id AND alias IS NOT NULL AND role = 'staff'
  ) THEN
    RAISE EXCEPTION 'authenticated community user cannot see real Supabase chat contacts';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.chat_directory_public WHERE user_id = donor_id
  ) THEN
    RAISE EXCEPTION 'chat directory must not list the signed-in account';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.donor_directory WHERE user_id = donor_id
  ) THEN
    RAISE EXCEPTION 'non-staff user can see internal donor details';
  END IF;
  BEGIN
    PERFORM 1 FROM public.staff_blood_drives(NULL);
    RAISE EXCEPTION 'non-staff user executed staff_blood_drives';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'staff_only' THEN
      RAISE;
    END IF;
  END;
END;
$authenticated_donor_access$;

-- The picker hides accounts blocked in either direction even before the
-- get_or_create_thread RPC performs its own membership/block validation.
RESET ROLE;
INSERT INTO public.user_blocks (blocker_id, blocked_id)
VALUES (
  current_setting('tabang.test.donor_id')::uuid,
  current_setting('tabang.test.staff_id')::uuid
);
SET LOCAL ROLE authenticated;
DO $blocked_chat_contact_is_hidden$
DECLARE
  staff_id uuid := current_setting('tabang.test.staff_id')::uuid;
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.chat_directory_public WHERE user_id = staff_id
  ) THEN
    RAISE EXCEPTION 'blocked account remains visible in chat directory';
  END IF;
END;
$blocked_chat_contact_is_hidden$;
RESET ROLE;

SELECT set_config('request.jwt.claim.sub', current_setting('tabang.test.staff_id'), true);
DO $staff_access$
DECLARE
  donor_id uuid := current_setting('tabang.test.donor_id')::uuid;
  pending_id uuid := current_setting('tabang.test.pending_drive_id')::uuid;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.donor_directory
    WHERE user_id = donor_id
      AND total_donations = 7
      AND last_donation_date = current_date - 100
  ) THEN
    RAISE EXCEPTION 'staff cannot read internal donor history';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.staff_blood_drives('pending') WHERE id = pending_id
  ) THEN
    RAISE EXCEPTION 'staff RPC cannot read pending drive';
  END IF;
END;
$staff_access$;

RESET ROLE;
ROLLBACK;
