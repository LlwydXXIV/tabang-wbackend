-- Restore Home stories and upcoming sample drives from HomePreviewData.
-- Every inserted drive is prominently marked SAMPLE and closed to registration.
-- These records are layout/test data, not real blood-drive announcements.

UPDATE public.content_items
SET is_published = true,
    updated_at = now()
WHERE legacy_id IN ('CNT-009', 'CNT-010')
  AND is_published IS DISTINCT FROM true;

INSERT INTO public.blood_drives (
  legacy_id, title, venue, barangay, starts_at, ends_at,
  expected_donors, is_open_for_registration, photo_path, lat, lng, approval
)
VALUES
(
  'PREVIEW-DRV-001',
  'SAMPLE — Digos City Gym Blood Drive',
  'SAMPLE DATA ONLY — Digos City Gymnasium, Zone 3',
  'Zone 3',
  (date_trunc('day', now() AT TIME ZONE 'Asia/Manila') + interval '4 days 08 hours') AT TIME ZONE 'Asia/Manila',
  (date_trunc('day', now() AT TIME ZONE 'Asia/Manila') + interval '4 days 15 hours') AT TIME ZONE 'Asia/Manila',
  120, false,
  'assets/images/Blood Drives/Digos City Gym Blood Drive.jpg',
  6.74378, 125.35629, 'approved'::public.drive_approval
),
(
  'PREVIEW-DRV-002',
  'SAMPLE — Barangay Matti Health Drive',
  'SAMPLE DATA ONLY — Matti Covered Court',
  'Matti',
  (date_trunc('day', now() AT TIME ZONE 'Asia/Manila') + interval '8 days 09 hours') AT TIME ZONE 'Asia/Manila',
  (date_trunc('day', now() AT TIME ZONE 'Asia/Manila') + interval '8 days 14 hours') AT TIME ZONE 'Asia/Manila',
  75, false,
  'assets/images/Blood Drives/Barangay Matti Health Drive.jpg',
  6.7683092, 125.3078194, 'approved'::public.drive_approval
),
(
  'PREVIEW-DRV-003',
  'SAMPLE — Cor Jesu College Campus Mobile Drive',
  'SAMPLE DATA ONLY — Cor Jesu College, Student Activity Center',
  'Zone 2',
  (date_trunc('day', now() AT TIME ZONE 'Asia/Manila') + interval '14 days 10 hours') AT TIME ZONE 'Asia/Manila',
  (date_trunc('day', now() AT TIME ZONE 'Asia/Manila') + interval '14 days 16 hours') AT TIME ZONE 'Asia/Manila',
  150, false,
  'assets/images/Blood Drives/Cor Jesu College Campus Drive.jpg',
  6.75210, 125.35365, 'approved'::public.drive_approval
),
(
  'PREVIEW-DRV-004',
  'SAMPLE — Aplaya Coastal Community Drive',
  'SAMPLE DATA ONLY — Aplaya Barangay Hall',
  'Aplaya',
  (date_trunc('day', now() AT TIME ZONE 'Asia/Manila') + interval '5 days 08 hours') AT TIME ZONE 'Asia/Manila',
  (date_trunc('day', now() AT TIME ZONE 'Asia/Manila') + interval '5 days 13 hours') AT TIME ZONE 'Asia/Manila',
  60, false,
  'assets/images/Blood Drives/Aplaya Community Drive.jpg',
  6.7365659, 125.3775360, 'approved'::public.drive_approval
),
(
  'PREVIEW-DRV-005',
  'SAMPLE — San Jose Community Bloodletting',
  'SAMPLE DATA ONLY — San Jose Barangay Hall',
  'San Jose',
  (date_trunc('day', now() AT TIME ZONE 'Asia/Manila') + interval '11 days 09 hours') AT TIME ZONE 'Asia/Manila',
  (date_trunc('day', now() AT TIME ZONE 'Asia/Manila') + interval '11 days 17 hours') AT TIME ZONE 'Asia/Manila',
  95, false,
  'assets/images/Blood Drives/San Jose Community Bloodletting.jpg',
  6.7331466, 125.3549049, 'approved'::public.drive_approval
)
ON CONFLICT (legacy_id) DO UPDATE SET
  title = EXCLUDED.title,
  venue = EXCLUDED.venue,
  barangay = EXCLUDED.barangay,
  starts_at = EXCLUDED.starts_at,
  ends_at = EXCLUDED.ends_at,
  expected_donors = EXCLUDED.expected_donors,
  is_open_for_registration = EXCLUDED.is_open_for_registration,
  photo_path = EXCLUDED.photo_path,
  lat = EXCLUDED.lat,
  lng = EXCLUDED.lng,
  approval = EXCLUDED.approval;

-- One explicitly labelled, public synthetic request for each of the eight
-- standard ABO/Rh blood groups. The demo account is an existing TABANG
-- account used for the earlier request test rows. No documents or inventory
-- holds are created by these synthetic donor-network rows.

DO $sample_requests$
BEGIN
  -- Fresh database resets apply migrations before auth/profile demo seeds. Skip
  -- these optional public test rows until the existing demo requester exists.
  IF EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = 'b40859a4-90f1-47bc-843e-fe964c0c8204'::uuid
  ) THEN
INSERT INTO public.requests (
  legacy_id, requester_id, patient_alias, blood_type, component,
  units_needed, units_fulfilled, hospital, barangay, urgency, status,
  source, note, scheduled_for, post_to_donor_network, created_at, updated_at
)
VALUES
(
  'SAMPLE-REQ-A_POS',
  'b40859a4-90f1-47bc-843e-fe964c0c8204',
  'SAMPLE ONLY · A+', 'A_POS', 'WHOLE_BLOOD',
  1, 0, 'TABANG DEMO FACILITY — SYNTHETIC DATA', 'Zone 1',
  'routine', 'open', 'donor_network',
  'SAMPLE DATA ONLY. Fictional request used to verify the A+ blood-type filter. Not a real patient or transfusion need.',
  NULL, true, now() - interval '8 minutes', now()
),
(
  'SAMPLE-REQ-A_NEG',
  'b40859a4-90f1-47bc-843e-fe964c0c8204',
  'SAMPLE ONLY · A−', 'A_NEG', 'WHOLE_BLOOD',
  1, 0, 'TABANG DEMO FACILITY — SYNTHETIC DATA', 'Zone 2',
  'routine', 'open', 'donor_network',
  'SAMPLE DATA ONLY. Fictional request used to verify the A− blood-type filter. Not a real patient or transfusion need.',
  NULL, true, now() - interval '7 minutes', now()
),
(
  'SAMPLE-REQ-B_POS',
  'b40859a4-90f1-47bc-843e-fe964c0c8204',
  'SAMPLE ONLY · B+', 'B_POS', 'WHOLE_BLOOD',
  1, 0, 'TABANG DEMO FACILITY — SYNTHETIC DATA', 'Zone 3',
  'routine', 'open', 'donor_network',
  'SAMPLE DATA ONLY. Fictional request used to verify the B+ blood-type filter. Not a real patient or transfusion need.',
  NULL, true, now() - interval '6 minutes', now()
),
(
  'SAMPLE-REQ-B_NEG',
  'b40859a4-90f1-47bc-843e-fe964c0c8204',
  'SAMPLE ONLY · B−', 'B_NEG', 'WHOLE_BLOOD',
  1, 0, 'TABANG DEMO FACILITY — SYNTHETIC DATA', 'Aplaya',
  'routine', 'open', 'donor_network',
  'SAMPLE DATA ONLY. Fictional request used to verify the B− blood-type filter. Not a real patient or transfusion need.',
  NULL, true, now() - interval '5 minutes', now()
),
(
  'SAMPLE-REQ-AB_POS',
  'b40859a4-90f1-47bc-843e-fe964c0c8204',
  'SAMPLE ONLY · AB+', 'AB_POS', 'WHOLE_BLOOD',
  1, 0, 'TABANG DEMO FACILITY — SYNTHETIC DATA', 'Cogon',
  'routine', 'open', 'donor_network',
  'SAMPLE DATA ONLY. Fictional request used to verify the AB+ blood-type filter. Not a real patient or transfusion need.',
  NULL, true, now() - interval '4 minutes', now()
),
(
  'SAMPLE-REQ-AB_NEG',
  'b40859a4-90f1-47bc-843e-fe964c0c8204',
  'SAMPLE ONLY · AB−', 'AB_NEG', 'WHOLE_BLOOD',
  1, 0, 'TABANG DEMO FACILITY — SYNTHETIC DATA', 'Goma',
  'routine', 'open', 'donor_network',
  'SAMPLE DATA ONLY. Fictional request used to verify the AB− blood-type filter. Not a real patient or transfusion need.',
  NULL, true, now() - interval '3 minutes', now()
),
(
  'SAMPLE-REQ-O_POS',
  'b40859a4-90f1-47bc-843e-fe964c0c8204',
  'SAMPLE ONLY · O+', 'O_POS', 'WHOLE_BLOOD',
  1, 0, 'TABANG DEMO FACILITY — SYNTHETIC DATA', 'Dawis',
  'routine', 'open', 'donor_network',
  'SAMPLE DATA ONLY. Fictional request used to verify the O+ blood-type filter. Not a real patient or transfusion need.',
  NULL, true, now() - interval '2 minutes', now()
),
(
  'SAMPLE-REQ-O_NEG',
  'b40859a4-90f1-47bc-843e-fe964c0c8204',
  'SAMPLE ONLY · O−', 'O_NEG', 'WHOLE_BLOOD',
  1, 0, 'TABANG DEMO FACILITY — SYNTHETIC DATA', 'Ruparan',
  'routine', 'open', 'donor_network',
  'SAMPLE DATA ONLY. Fictional request used to verify the O− blood-type filter. Not a real patient or transfusion need.',
  NULL, true, now() - interval '1 minute', now()
)
ON CONFLICT (legacy_id) DO UPDATE SET
  requester_id = EXCLUDED.requester_id,
  patient_alias = EXCLUDED.patient_alias,
  blood_type = EXCLUDED.blood_type,
  component = EXCLUDED.component,
  units_needed = EXCLUDED.units_needed,
  units_fulfilled = EXCLUDED.units_fulfilled,
  hospital = EXCLUDED.hospital,
  barangay = EXCLUDED.barangay,
  urgency = EXCLUDED.urgency,
  status = EXCLUDED.status,
  source = EXCLUDED.source,
  note = EXCLUDED.note,
  scheduled_for = EXCLUDED.scheduled_for,
  post_to_donor_network = EXCLUDED.post_to_donor_network,
  deleted_at = NULL,
  cancelled_at = NULL,
  fulfilled_at = NULL,
  updated_at = now();
  END IF;
END;
$sample_requests$;