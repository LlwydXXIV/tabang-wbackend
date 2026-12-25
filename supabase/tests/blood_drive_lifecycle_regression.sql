-- Local-only lifecycle regression test. Apply migrations 00100, 00200, and
-- 00300 to a disposable/local Supabase database before running this script.
-- It rolls back fixtures and must never be run against production.

BEGIN;

SELECT set_config('tabang.drive_test.staff_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.drive_test.admin_id', gen_random_uuid()::text, true);
SELECT set_config('tabang.drive_test.member_id', gen_random_uuid()::text, true);

INSERT INTO auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
  created_at, updated_at
)
VALUES
  (
    current_setting('tabang.drive_test.staff_id')::uuid,
    '00000000-0000-0000-0000-000000000000',
    'authenticated', 'authenticated',
    current_setting('tabang.drive_test.staff_id') || '@drive-test.invalid',
    '', now(), '{}', '{}', now(), now()
  ),
  (
    current_setting('tabang.drive_test.admin_id')::uuid,
    '00000000-0000-0000-0000-000000000000',
    'authenticated', 'authenticated',
    current_setting('tabang.drive_test.admin_id') || '@drive-test.invalid',
    '', now(), '{}', '{}', now(), now()
  ),
  (
    current_setting('tabang.drive_test.member_id')::uuid,
    '00000000-0000-0000-0000-000000000000',
    'authenticated', 'authenticated',
    current_setting('tabang.drive_test.member_id') || '@drive-test.invalid',
    '', now(), '{}', '{}', now(), now()
  );

UPDATE public.profiles
SET role = 'staff', status = 'verified'
WHERE id = current_setting('tabang.drive_test.staff_id')::uuid;
UPDATE public.profiles
SET role = 'admin', status = 'verified'
WHERE id = current_setting('tabang.drive_test.admin_id')::uuid;
UPDATE public.profiles
SET role = 'donor', status = 'verified'
WHERE id = current_setting('tabang.drive_test.member_id')::uuid;

CREATE FUNCTION pg_temp.assert_drive_error(p_statement text, p_message text)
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
    IF actual_message = p_message THEN
      RETURN;
    END IF;
    RAISE;
  END;
  RAISE EXCEPTION 'expected error "%" from statement: %', p_message, p_statement;
END;
$function$;

DO $rpc_privileges$
BEGIN
  IF has_function_privilege(
       'anon',
       'public.propose_drive(text,text,text,timestamptz,timestamptz,integer,numeric,numeric,text)',
       'EXECUTE'
     )
     OR NOT has_function_privilege(
       'authenticated',
       'public.propose_drive(text,text,text,timestamptz,timestamptz,integer,numeric,numeric,text)',
       'EXECUTE'
     ) THEN
    RAISE EXCEPTION 'propose_drive RPC grants are incorrect';
  END IF;
  IF has_function_privilege('anon', 'public.decide_drive(uuid,text,text)', 'EXECUTE')
     OR NOT has_function_privilege(
       'authenticated', 'public.decide_drive(uuid,text,text)', 'EXECUTE'
     ) THEN
    RAISE EXCEPTION 'decide_drive RPC grants are incorrect';
  END IF;
  IF has_function_privilege(
       'anon', 'public.approve_drive_with_thumbnail(uuid,text)', 'EXECUTE'
     )
     OR NOT has_function_privilege(
       'authenticated',
       'public.approve_drive_with_thumbnail(uuid,text)',
       'EXECUTE'
     ) THEN
    RAISE EXCEPTION 'approve_drive_with_thumbnail RPC grants are incorrect';
  END IF;
  IF has_function_privilege('anon', 'public.undo_drive(uuid,text)', 'EXECUTE')
     OR NOT has_function_privilege(
       'authenticated', 'public.undo_drive(uuid,text)', 'EXECUTE'
     ) THEN
    RAISE EXCEPTION 'undo_drive RPC grants are incorrect';
  END IF;
END;
$rpc_privileges$;

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claim.sub', current_setting('tabang.drive_test.staff_id'), true
);

DO $proposal_authorization$
DECLARE
  proposed public.blood_drives;
BEGIN
  proposed := public.propose_drive(
    'Lifecycle test drive', 'Test venue', 'Zone 1',
    now() + interval '10 days', now() + interval '10 days 6 hours',
    40, 6.8, 125.35, 'Bring shade tents'
  );
  PERFORM set_config('tabang.drive_test.drive_id', proposed.id::text, true);
  IF proposed.approval <> 'pending'::public.drive_approval
     OR proposed.proposed_by <> auth.uid()
     OR proposed.review_note <> 'Bring shade tents' THEN
    RAISE EXCEPTION 'staff proposal did not preserve its data and pending state';
  END IF;

  PERFORM pg_temp.assert_drive_error(
    format(
      'SELECT public.propose_drive(%L,%L,%L,%L::timestamptz,%L::timestamptz,%s)',
      ' ', 'Venue', 'Zone 1', now() + interval '10 days',
      now() + interval '10 days 6 hours', 4
    ),
    'invalid_drive_details'
  );
END;
$proposal_authorization$;

SELECT pg_temp.assert_drive_error(
  format(
    'SELECT public.approve_drive_with_thumbnail(%L::uuid, NULL)',
    current_setting('tabang.drive_test.drive_id')
  ),
  'admin_only'
);

SELECT set_config(
  'request.jwt.claim.sub', current_setting('tabang.drive_test.member_id'), true
);
SELECT set_config('tabang.drive_test.missing_id', gen_random_uuid()::text, true);
SELECT pg_temp.assert_drive_error(
  format(
    'SELECT public.propose_drive(%L,%L,%L,%L::timestamptz,%L::timestamptz,%s)',
    'Unauthorized drive', 'Venue', 'Zone 1', now() + interval '10 days',
    now() + interval '10 days 6 hours', 4
  ),
  'staff_only'
);
SELECT set_config(
  'request.jwt.claim.sub', current_setting('tabang.drive_test.missing_id'), true
);
SELECT pg_temp.assert_drive_error(
  format(
    'SELECT public.propose_drive(%L,%L,%L,%L::timestamptz,%L::timestamptz,%s)',
    'Missing account drive', 'Venue', 'Zone 1', now() + interval '10 days',
    now() + interval '10 days 6 hours', 4
  ),
  'staff_only'
);
SELECT pg_temp.assert_drive_error(
  format(
    'SELECT public.undo_drive(%L::uuid,%L)',
    current_setting('tabang.drive_test.drive_id'), 'withdraw'
  ),
  'account_unavailable'
);
SELECT set_config(
  'request.jwt.claim.sub', current_setting('tabang.drive_test.member_id'), true
);
SELECT pg_temp.assert_drive_error(
  format(
    'SELECT public.undo_drive(%L::uuid,%L)',
    current_setting('tabang.drive_test.drive_id'), 'withdraw'
  ),
  'drive_withdrawal_forbidden'
);

SELECT set_config(
  'request.jwt.claim.sub', current_setting('tabang.drive_test.staff_id'), true
);
SELECT pg_temp.assert_drive_error(
  format(
    'SELECT public.decide_drive(%L::uuid,%L)',
    current_setting('tabang.drive_test.drive_id'), 'approve'
  ),
  'admin_only'
);
SELECT pg_temp.assert_drive_error(
  format(
    'SELECT public.undo_drive(%L::uuid,%L)',
    current_setting('tabang.drive_test.drive_id'), 'approval'
  ),
  'admin_only'
);
RESET ROLE;

DO $invalid_staff_accounts$
DECLARE
  staff_id uuid := current_setting('tabang.drive_test.staff_id')::uuid;
BEGIN
  UPDATE public.profiles SET status = 'suspended' WHERE id = staff_id;
  PERFORM set_config('request.jwt.claim.sub', staff_id::text, true);
  PERFORM pg_temp.assert_drive_error(
    format(
      'SELECT public.propose_drive(%L,%L,%L,%L::timestamptz,%L::timestamptz,%s)',
      'Suspended drive', 'Venue', 'Zone 1', now() + interval '10 days',
      now() + interval '10 days 6 hours', 4
    ),
    'staff_only'
  );
  UPDATE public.profiles SET status = 'verified', deleted_at = now()
  WHERE id = staff_id;
  PERFORM pg_temp.assert_drive_error(
    format(
      'SELECT public.propose_drive(%L,%L,%L,%L::timestamptz,%L::timestamptz,%s)',
      'Deleted drive', 'Venue', 'Zone 1', now() + interval '10 days',
      now() + interval '10 days 6 hours', 4
    ),
    'staff_only'
  );
END;
$invalid_staff_accounts$;

UPDATE public.profiles
SET deleted_at = NULL, status = 'verified'
WHERE id = current_setting('tabang.drive_test.staff_id')::uuid;

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claim.sub', current_setting('tabang.drive_test.admin_id'), true
);

DO $decision_and_undo_transitions$
DECLARE
  drive_id uuid := current_setting('tabang.drive_test.drive_id')::uuid;
  drive public.blood_drives;
  reject_note_drive public.blood_drives;
  cancel_note_drive public.blood_drives;
  cancel_reason_drive public.blood_drives;
BEGIN
  drive := public.approve_drive_with_thumbnail(drive_id, NULL);
  IF drive.approval <> 'approved' THEN
    RAISE EXCEPTION 'pending drive was not approved';
  END IF;
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.decide_drive(%L::uuid,%L)', drive_id, 'approve'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.decide_drive(%L::uuid,%L)', drive_id, 'reject'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'withdraw'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'rejection'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'cancellation'),
    'drive_state_conflict'
  );

  drive := public.undo_drive(drive_id, 'approval');
  IF drive.approval <> 'pending'
     OR drive.review_note <> 'Bring shade tents' THEN
    RAISE EXCEPTION 'undo approval did not preserve the proposal note';
  END IF;
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'approval'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'rejection'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'cancellation'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.decide_drive(%L::uuid,%L)', drive_id, 'cancel'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.decide_drive(%L::uuid,%L)', drive_id, 'publish'),
    'invalid_drive_decision'
  );

  drive := public.decide_drive(drive_id, 'reject', 'Venue conflict');
  IF drive.approval <> 'rejected' OR drive.review_note <> 'Venue conflict' THEN
    RAISE EXCEPTION 'rejection reason did not replace the proposal note';
  END IF;
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.decide_drive(%L::uuid,%L)', drive_id, 'approve'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.decide_drive(%L::uuid,%L)', drive_id, 'cancel'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'cancellation'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'approval'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'unknown'),
    'invalid_drive_undo'
  );
  drive := public.undo_drive(drive_id, 'rejection');
  IF drive.approval <> 'pending' OR drive.review_note IS NOT NULL THEN
    RAISE EXCEPTION 'undo rejection did not clear the review note';
  END IF;
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'rejection'),
    'drive_state_conflict'
  );

  drive := public.decide_drive(drive_id, 'reject');
  IF drive.review_note IS NOT NULL THEN
    RAISE EXCEPTION 'omitted rejection reason should remain NULL';
  END IF;
  drive := public.undo_drive(drive_id, 'rejection');
  drive := public.decide_drive(drive_id, 'approve');
  drive := public.decide_drive(drive_id, 'cancel', 'Weather warning');
  IF drive.approval <> 'cancelled' OR drive.review_note <> 'Weather warning' THEN
    RAISE EXCEPTION 'cancellation reason was not stored';
  END IF;
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.decide_drive(%L::uuid,%L)', drive_id, 'cancel'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.decide_drive(%L::uuid,%L)', drive_id, 'approve'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.decide_drive(%L::uuid,%L)', drive_id, 'reject'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'approval'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'rejection'),
    'drive_state_conflict'
  );
  drive := public.undo_drive(drive_id, 'cancellation');
  IF drive.approval <> 'approved' OR drive.review_note IS NOT NULL THEN
    RAISE EXCEPTION 'undo cancellation did not restore and clear the note';
  END IF;
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'cancellation'),
    'drive_state_conflict'
  );
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', drive_id, 'rejection'),
    'drive_state_conflict'
  );

  drive := public.decide_drive(drive_id, 'cancel');
  IF drive.review_note IS NOT NULL THEN
    RAISE EXCEPTION 'omitted cancellation reason should remain NULL';
  END IF;
  drive := public.undo_drive(drive_id, 'cancellation');

  reject_note_drive := public.propose_drive(
    'Reject note preservation test', 'Test venue', 'Zone 2',
    now() + interval '16 days', now() + interval '16 days 5 hours', 16,
    NULL, NULL, 'Original proposal note'
  );
  IF reject_note_drive.review_note <> 'Original proposal note' THEN
    RAISE EXCEPTION 'rejection preservation fixture lacks its original note';
  END IF;
  reject_note_drive := public.decide_drive(reject_note_drive.id, 'reject');
  IF reject_note_drive.review_note <> 'Original proposal note' THEN
    RAISE EXCEPTION 'rejection without a reason did not preserve the proposal note';
  END IF;
  reject_note_drive := public.undo_drive(reject_note_drive.id, 'rejection');
  IF reject_note_drive.review_note IS NOT NULL THEN
    RAISE EXCEPTION 'undo rejection did not clear the preserved proposal note';
  END IF;

  cancel_note_drive := public.propose_drive(
    'Cancel note preservation test', 'Test venue', 'Zone 2',
    now() + interval '18 days', now() + interval '18 days 5 hours', 18,
    NULL, NULL, 'Original proposal note'
  );
  cancel_note_drive := public.decide_drive(cancel_note_drive.id, 'approve');
  IF cancel_note_drive.review_note <> 'Original proposal note' THEN
    RAISE EXCEPTION 'cancellation preservation fixture lost its original note';
  END IF;
  cancel_note_drive := public.decide_drive(cancel_note_drive.id, 'cancel');
  IF cancel_note_drive.review_note <> 'Original proposal note' THEN
    RAISE EXCEPTION 'cancellation without a reason did not preserve the proposal note';
  END IF;
  cancel_note_drive := public.undo_drive(cancel_note_drive.id, 'cancellation');
  IF cancel_note_drive.review_note IS NOT NULL THEN
    RAISE EXCEPTION 'undo cancellation did not clear the preserved proposal note';
  END IF;

  cancel_reason_drive := public.propose_drive(
    'Cancel reason replacement test', 'Test venue', 'Zone 2',
    now() + interval '20 days', now() + interval '20 days 5 hours', 20,
    NULL, NULL, 'Original proposal note'
  );
  cancel_reason_drive := public.decide_drive(cancel_reason_drive.id, 'approve');
  IF cancel_reason_drive.review_note <> 'Original proposal note' THEN
    RAISE EXCEPTION 'cancellation replacement fixture lost its original note';
  END IF;
  cancel_reason_drive := public.decide_drive(
    cancel_reason_drive.id, 'cancel', 'Weather warning'
  );
  IF cancel_reason_drive.review_note <> 'Weather warning' THEN
    RAISE EXCEPTION 'cancellation reason did not replace the proposal note';
  END IF;
  cancel_reason_drive := public.undo_drive(
    cancel_reason_drive.id, 'cancellation'
  );
  IF cancel_reason_drive.review_note IS NOT NULL THEN
    RAISE EXCEPTION 'undo cancellation did not clear the replacement reason';
  END IF;
END;
$decision_and_undo_transitions$;

DO $activity_events$
DECLARE
  drive_id uuid := current_setting('tabang.drive_test.drive_id')::uuid;
  admin_id uuid := current_setting('tabang.drive_test.admin_id')::uuid;
  expected_alias text;
  staff_alias text;
BEGIN
  SELECT alias INTO expected_alias FROM public.profiles WHERE id = admin_id;
  SELECT alias INTO staff_alias
  FROM public.profiles
  WHERE id = current_setting('tabang.drive_test.staff_id')::uuid;
  IF NOT EXISTS (
    SELECT 1
    FROM public.activity_events AS e
    WHERE e.kind = 'drive_update'::public.activity_kind
      AND e.actor_id = admin_id
      AND e.actor_alias_snapshot = expected_alias
      AND e.metadata ->> 'drive_id' = drive_id::text
      AND e.metadata ? 'transition'
      AND e.summary <> ''
  ) THEN
    RAISE EXCEPTION 'drive lifecycle activity event is missing its actor or metadata';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.activity_events AS e
    WHERE e.kind = 'drive_update'::public.activity_kind
      AND e.actor_id = current_setting('tabang.drive_test.staff_id')::uuid
      AND e.actor_alias_snapshot = staff_alias
      AND e.metadata ->> 'drive_id' = drive_id::text
      AND e.metadata ->> 'transition' = 'proposed'
      AND e.summary <> ''
  ) THEN
    RAISE EXCEPTION 'proposal activity event was not recorded';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.activity_events AS e
    WHERE e.kind = 'drive_update'::public.activity_kind
      AND e.actor_id = admin_id
      AND e.metadata ->> 'drive_id' = drive_id::text
      AND e.metadata ->> 'transition' = 'reject'
      AND e.metadata ->> 'reason' = 'Venue conflict'
  ) THEN
    RAISE EXCEPTION 'decision event omitted transition reason metadata';
  END IF;
END;
$activity_events$;

-- A proposer or another active admin-side account may withdraw a pending
-- proposal, matching the in-memory repository; other accounts are denied.
DO $withdraw_proposal$
DECLARE
  proposed public.blood_drives;
  withdrawn public.blood_drives;
  admin_withdrawn public.blood_drives;
BEGIN
  PERFORM set_config(
    'request.jwt.claim.sub', current_setting('tabang.drive_test.staff_id'), true
  );
  proposed := public.propose_drive(
    'Withdraw test drive', 'Test venue', 'Zone 2',
    now() + interval '12 days', now() + interval '12 days 5 hours', 12
  );
  withdrawn := public.undo_drive(proposed.id, 'withdraw');
  IF withdrawn.id <> proposed.id OR withdrawn.approval <> 'pending' THEN
    RAISE EXCEPTION 'withdraw did not return the deleted pending proposal';
  END IF;
  IF EXISTS (SELECT 1 FROM public.blood_drives WHERE id = proposed.id) THEN
    RAISE EXCEPTION 'withdraw left the pending proposal in the source table';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.activity_events AS e
    JOIN public.profiles AS actor ON actor.id = e.actor_id
    WHERE e.kind = 'drive_update'::public.activity_kind
      AND e.actor_id = current_setting('tabang.drive_test.staff_id')::uuid
      AND e.actor_alias_snapshot = actor.alias
      AND e.metadata ->> 'drive_id' = proposed.id::text
      AND e.metadata ->> 'transition' = 'withdraw'
      AND e.metadata ->> 'deleted' = 'true'
      AND e.summary <> ''
  ) THEN
    RAISE EXCEPTION 'withdraw activity event is missing or incomplete';
  END IF;
  PERFORM pg_temp.assert_drive_error(
    format('SELECT public.undo_drive(%L::uuid,%L)', proposed.id, 'withdraw'),
    'drive_not_found'
  );

  proposed := public.propose_drive(
    'Admin withdrawal test', 'Test venue', 'Zone 3',
    now() + interval '14 days', now() + interval '14 days 5 hours', 15
  );
  PERFORM set_config(
    'request.jwt.claim.sub', current_setting('tabang.drive_test.admin_id'), true
  );
  admin_withdrawn := public.undo_drive(proposed.id, 'withdraw');
  IF admin_withdrawn.id <> proposed.id THEN
    RAISE EXCEPTION 'admin could not withdraw a pending proposal';
  END IF;
END;
$withdraw_proposal$;

RESET ROLE;
ROLLBACK;
