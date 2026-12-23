-- Keep the published Home feed identical to the canonical in-app catalog.
-- Medical eligibility and preparation copy deliberately defers to current
-- blood-service screening guidance instead of embedding fixed thresholds.
WITH catalog (
  legacy_id, title, subtitle, body, tag, category, image_path
) AS (
  VALUES
  (
    'CNT-001',
    'One Donation, Three Lives',
    'A whole-blood donation may be separated into components for different patients.',
    'A whole-blood donation may be separated into red cells, platelets and plasma, which can support different patient needs. Every donation must be screened, tested and processed by qualified blood-service personnel before it is released for use.',
    'WHY DONATE',
    'explore'::public.content_category,
    'assets/images/hero_donation.jpg'
  ),
  (
    'CNT-002',
    'Hydration First Before Donating',
    'Arrive well hydrated and follow the instructions given by the screening team.',
    'Drink water regularly before your appointment and follow the preparation advice provided by the blood-service team. Individual needs and appointment instructions can vary, so ask the screening staff if you are unsure what is appropriate for you.',
    'PRE-DONATION',
    'tips'::public.content_category,
    'assets/images/Learn & Prepare/Hydration First Before Donating.jpg'
  ),
  (
    'CNT-003',
    'Eat Iron-Rich Foods',
    'Include a variety of iron-containing foods as part of a balanced diet.',
    'Beans, leafy vegetables, fortified foods and meat can contribute iron to a balanced diet. Food choices alone do not determine donation eligibility. The blood-service team will assess your health and follow the current screening guidelines.',
    'NUTRITION',
    'tips'::public.content_category,
    'assets/images/Learn & Prepare/Eat Iron-Rich Foods.jpg'
  ),
  (
    'CNT-004',
    'Post-Donation Rest & Recovery',
    'Take it easy after donating and follow the instructions from staff.',
    'After your donation, take the recovery time recommended by the staff, drink fluids and avoid strenuous activity as directed. Before leaving, make sure you understand your aftercare guidance and tell the team if you feel unwell.',
    'RECOVERY',
    'tips'::public.content_category,
    'assets/images/Learn & Prepare/Post-Donation Rest & Recovery.jpg'
  ),
  (
    'CNT-005',
    'Basic Requirements: Age, Weight & Health',
    'Age, weight and health requirements are checked during screening.',
    'Donation eligibility depends on the current blood-service guidelines and an individual assessment. Requirements can vary with local policy and the type of donation. Bring a valid identification document, answer the screening questions honestly and let qualified staff make the final eligibility decision.',
    'CHECKLIST',
    'eligibility'::public.content_category,
    'assets/images/Learn & Prepare/Basic Requirements = Age, Weight & Health.jpg'
  ),
  (
    'CNT-006',
    'Can I Donate If I Got a Tattoo?',
    'Tattoo-related deferrals depend on the circumstances and current guidance.',
    'A tattoo does not have one universal deferral rule for every setting. The screening team may ask when and where it was done and about the process used. Share the details honestly so staff can apply the current blood-service guidelines to your situation.',
    'FAQ',
    'eligibility'::public.content_category,
    'assets/images/Learn & Prepare/Can I Donate If I Got a Tattoo.jpg'
  ),
  (
    'CNT-007',
    'How Often Can You Donate?',
    'The interval depends on the blood component, donor history and current guidelines.',
    'Donation intervals differ by component, donor history and current blood-service policy. Do not rely on a general schedule to decide when you are eligible. TABANG displays recorded eligibility information, and the blood-service team confirms when you may donate again.',
    'INTERVALS',
    'eligibility'::public.content_category,
    'assets/images/Learn & Prepare/How Often Can You Donate.jpg'
  ),
  (
    'CNT-008',
    'Why TABANG Never Shows Real Names',
    'Donor and patient identities are protected until a permitted reveal.',
    'TABANG uses aliases on community-facing surfaces. Personal details are handled through access controls and the application’s identity-reveal process, so people can coordinate without unnecessarily exposing private information to everyone.',
    'PRIVACY',
    'eligibility'::public.content_category,
    'assets/images/Learn & Prepare/Why TABANG Never Shows Real Names.jpg'
  ),
  (
    'CNT-009',
    'A stranger''s donation saved my daughter''s life.',
    'A clearly labelled fictional example of how community coordination can help a family.',
    'SAMPLE STORY — This is a fictional scenario created for the Home page preview. It is not a report about a real patient, donor or transfusion. Real stories may be published only with the appropriate consent and verification.',
    'SAMPLE STORY',
    'stories'::public.content_category,
    'assets/images/Announcements & Stories/A stranger''s donation saved my daughter''s life.jpg'
  ),
  (
    'CNT-010',
    'Meet Mark: 50th Blood Donation Milestone',
    'A fictional spotlight example showing how donor milestones could be shared.',
    'SAMPLE SPOTLIGHT — Mark is a fictional profile used for layout preview only. It does not describe a real donor or verified donation history. Any real donor spotlight must be shared with the donor’s consent and verified details.',
    'SAMPLE SPOTLIGHT',
    'stories'::public.content_category,
    'assets/images/Announcements & Stories/daniel-article-1000x800px.png'
  ),
  (
    'CNT-011',
    'What to Bring on Donation Day',
    'Bring identification and any documents requested by the donation site.',
    'Check your appointment instructions before travelling. Bring a valid identification document and any donor records requested by the site. Follow the screening team’s advice about meals, fluids and preparation.',
    'CHECKLIST',
    'tips'::public.content_category,
    'assets/images/Learn & Prepare/What to Bring on Donation Day.jpg'
  ),
  (
    'CNT-012',
    'How Donation Helps the Whole Community',
    'Voluntary donation supports a safer and more dependable blood supply.',
    'Voluntary, unpaid donation is an important part of a safe and sustainable blood supply. Blood components support different types of patient care, and every donation is handled through established screening, testing and processing procedures. Regular participation helps services plan for patient needs.',
    'WHY DONATE',
    'explore'::public.content_category,
    'assets/images/Announcements & Stories/How Donation Helps the Whole Community.jpg'
  ),
  (
    'CNT-013',
    'Plan Your Recovery After Donating',
    'Rest, hydrate and follow the aftercare advice from the donation team.',
    'Before leaving the donation site, make sure you understand the aftercare instructions provided by staff. Take the recommended rest, follow their advice about activity and fluids, and contact the blood-service team if you have concerns after your visit.',
    'AFTERCARE',
    'tips'::public.content_category,
    'assets/images/Learn & Prepare/Plan Your Recovery After Donation.jpg'
  )
)
UPDATE public.content_items AS current
SET title = catalog.title,
    subtitle = catalog.subtitle,
    body = catalog.body,
    tag = catalog.tag,
    category = catalog.category,
    image_path = catalog.image_path,
    is_published = true,
    updated_at = now()
FROM catalog
WHERE current.legacy_id = catalog.legacy_id;

DO $verify_home_catalog$
DECLARE
  catalog_count integer;
BEGIN
  SELECT count(*)
  INTO catalog_count
  FROM public.content_items
  WHERE legacy_id IN (
    'CNT-001', 'CNT-002', 'CNT-003', 'CNT-004', 'CNT-005',
    'CNT-006', 'CNT-007', 'CNT-008', 'CNT-009', 'CNT-010',
    'CNT-011', 'CNT-012', 'CNT-013'
  )
  AND is_published;

  IF catalog_count <> 13 THEN
    RAISE EXCEPTION 'Expected all 13 canonical Home items to be published; found %', catalog_count;
  END IF;
END;
$verify_home_catalog$;
