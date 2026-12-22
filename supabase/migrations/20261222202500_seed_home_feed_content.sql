-- Populate the Home feed's educational content in Supabase.
-- CNT-009 and CNT-010 are fictional preview stories and remain unpublished.
-- Existing rows are preserved by the legacy_id conflict guard.

INSERT INTO public.content_items (
  legacy_id, title, subtitle, body, tag, category, image_path, is_published
)
VALUES
(
  'CNT-002',
  'Hydration Before Donating',
  'Drink water before your appointment and follow the screening team’s instructions.',
  'Arrive well hydrated and follow the advice given by the blood-service team. Individual preparation needs can vary, so the screening team will confirm what is appropriate for your appointment.',
  'PRE-DONATION',
  'tips',
  'assets/images/Learn & Prepare/Hydration First Before Donating.jpg',
  true
),
(
  'CNT-003',
  'Eat Iron-Rich Foods',
  'Include a variety of iron-containing foods as part of a balanced diet.',
  'Foods such as beans, leafy vegetables and meat can contribute iron to a balanced diet. Whether you are eligible to donate is determined by the blood-service team during screening.',
  'NUTRITION',
  'tips',
  'assets/images/Learn & Prepare/Eat Iron-Rich Foods.jpg',
  true
),
(
  'CNT-004',
  'Post-Donation Rest & Recovery',
  'Take it easy after donating and follow the instructions from staff.',
  'After donating, take the recovery time recommended by the staff, drink fluids and avoid strenuous activity as directed. Tell the team if you feel unwell before leaving the donation site.',
  'RECOVERY',
  'tips',
  'assets/images/Learn & Prepare/Post-Donation Rest & Recovery.jpg',
  true
),
(
  'CNT-005',
  'Donation Requirements',
  'Age, weight and health requirements are checked during screening.',
  'Eligibility depends on current blood-service guidelines and an individual screening. Bring a valid identification document and answer the screening questions honestly. Staff make the final eligibility decision.',
  'CHECKLIST',
  'eligibility',
  'assets/images/Learn & Prepare/Basic Requirements = Age, Weight & Health.jpg',
  true
),
(
  'CNT-006',
  'Can I Donate If I Have a Tattoo?',
  'Tattoo-related deferrals depend on the circumstances and current guidance.',
  'A tattoo does not have one universal deferral rule in every setting. The screening team will ask when and where it was done and apply the current blood-service guidelines before deciding whether you can donate.',
  'FAQ',
  'eligibility',
  'assets/images/Learn & Prepare/Can I Donate If I Got a Tattoo.jpg',
  true
),
(
  'CNT-007',
  'How Often Can You Donate?',
  'The interval depends on the blood component and the applicable guidelines.',
  'Donation intervals differ by component, donor history and current blood-service policy. TABANG displays the recorded eligibility information; the blood-service team confirms when a donor may donate again.',
  'INTERVALS',
  'eligibility',
  'assets/images/Learn & Prepare/How Often Can You Donate.jpg',
  true
),
(
  'CNT-008',
  'Why TABANG Uses Private Identities',
  'Donor and patient identities are protected until a permitted reveal.',
  'TABANG uses aliases on community-facing surfaces. Personal details are handled through the application’s identity-reveal process and access controls so people can coordinate without exposing private information to everyone.',
  'PRIVACY',
  'eligibility',
  'assets/images/Learn & Prepare/Why TABANG Never Shows Real Names.jpg',
  true
),
(
  'CNT-009',
  'A Community Donation Story',
  'An illustrative example of how community coordination can help families.',
  'This is an illustrative sample story, not a report about a real patient or donor. It demonstrates the kind of community update that may appear here when the chapter publishes a verified story.',
  'SAMPLE STORY',
  'stories',
  'assets/images/Announcements & Stories/A stranger''s donation saved my daughter''s life.jpg',
  false
),
(
  'CNT-010',
  'Donor Milestone Spotlight',
  'An illustrative profile celebrating consistency and voluntary donation.',
  'This is a fictional sample profile for layout preview only. Real donor spotlights should be published only with the donor’s consent and verified details.',
  'SAMPLE SPOTLIGHT',
  'stories',
  'assets/images/Announcements & Stories/daniel-article-1000x800px.png',
  false
),
(
  'CNT-011',
  'What to Bring on Donation Day',
  'Bring identification and any documents requested by the donation site.',
  'Check the appointment instructions before travelling. Bring a valid identification document and any donor records requested by the site. Follow the screening team’s advice about meals, fluids and preparation.',
  'CHECKLIST',
  'tips',
  'assets/images/Learn & Prepare/What to Bring on Donation Day.jpg',
  true
),
(
  'CNT-012',
  'How Donation Helps the Community',
  'Voluntary donation supports a safer and more dependable blood supply.',
  'Voluntary, unpaid donation is an important part of a safe and sustainable blood supply. Blood components support different types of patient care, and each donation is handled through established screening and processing procedures.',
  'WHY DONATE',
  'explore',
  'assets/images/Announcements & Stories/How Donation Helps the Whole Community.jpg',
  true
),
(
  'CNT-013',
  'Plan Your Recovery After Donating',
  'Rest, hydrate and follow the aftercare advice from the donation team.',
  'Before leaving, make sure you understand the aftercare instructions provided by staff. Take the recommended rest, keep the donation site clean and seek advice from the blood-service team if you develop concerning symptoms.',
  'AFTERCARE',
  'tips',
  'assets/images/Learn & Prepare/Plan Your Recovery After Donation.jpg',
  true
)
ON CONFLICT (legacy_id) DO NOTHING;
