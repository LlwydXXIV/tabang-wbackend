import 'models.dart';

/// Canonical Home feed shared by the in-memory repository, live fallback and
/// Supabase seed. Keeping one catalog prevents demo and production copy from
/// silently drifting apart.
class HomeContentCatalog {
  const HomeContentCatalog._();

  static const List<ContentItem> content = [
    ContentItem(
      id: 'CNT-001',
      title: 'One Donation, Three Lives',
      subtitle:
          'A whole-blood donation may be separated into components for different patients.',
      body:
          'A whole-blood donation may be separated into red cells, platelets '
          'and plasma, which can support different patient needs. Every '
          'donation must be screened, tested and processed by qualified '
          'blood-service personnel before it is released for use.',
      tag: 'WHY DONATE',
      category: ContentCategory.explore,
      imageAsset: 'assets/images/hero_donation.jpg',
    ),
    ContentItem(
      id: 'CNT-002',
      title: 'Hydration First Before Donating',
      subtitle:
          'Arrive well hydrated and follow the instructions given by the screening team.',
      body:
          'Drink water regularly before your appointment and follow the '
          'preparation advice provided by the blood-service team. Individual '
          'needs and appointment instructions can vary, so ask the screening '
          'staff if you are unsure what is appropriate for you.',
      tag: 'PRE-DONATION',
      category: ContentCategory.tips,
      imageAsset:
          'assets/images/Learn & Prepare/Hydration First Before Donating.jpg',
    ),
    ContentItem(
      id: 'CNT-003',
      title: 'Eat Iron-Rich Foods',
      subtitle:
          'Include a variety of iron-containing foods as part of a balanced diet.',
      body:
          'Beans, leafy vegetables, fortified foods and meat can contribute '
          'iron to a balanced diet. Food choices alone do not determine '
          'donation eligibility. The blood-service team will assess your '
          'health and follow the current screening guidelines.',
      tag: 'NUTRITION',
      category: ContentCategory.tips,
      imageAsset: 'assets/images/Learn & Prepare/Eat Iron-Rich Foods.jpg',
    ),
    ContentItem(
      id: 'CNT-004',
      title: 'Post-Donation Rest & Recovery',
      subtitle:
          'Take it easy after donating and follow the instructions from staff.',
      body:
          'After your donation, take the recovery time recommended by the '
          'staff, drink fluids and avoid strenuous activity as directed. '
          'Before leaving, make sure you understand your aftercare guidance '
          'and tell the team if you feel unwell.',
      tag: 'RECOVERY',
      category: ContentCategory.tips,
      imageAsset:
          'assets/images/Learn & Prepare/Post-Donation Rest & Recovery.jpg',
    ),
    ContentItem(
      id: 'CNT-005',
      title: 'Basic Requirements: Age, Weight & Health',
      subtitle:
          'Age, weight and health requirements are checked during screening.',
      body:
          'Donation eligibility depends on the current blood-service '
          'guidelines and an individual assessment. Requirements can vary '
          'with local policy and the type of donation. Bring a valid '
          'identification document, answer the screening questions honestly '
          'and let qualified staff make the final eligibility decision.',
      tag: 'CHECKLIST',
      category: ContentCategory.eligibility,
      imageAsset:
          'assets/images/Learn & Prepare/Basic Requirements = Age, Weight & Health.jpg',
    ),
    ContentItem(
      id: 'CNT-006',
      title: 'Can I Donate If I Got a Tattoo?',
      subtitle:
          'Tattoo-related deferrals depend on the circumstances and current guidance.',
      body:
          'A tattoo does not have one universal deferral rule for every '
          'setting. The screening team may ask when and where it was done '
          'and about the process used. Share the details honestly so staff '
          'can apply the current blood-service guidelines to your situation.',
      tag: 'FAQ',
      category: ContentCategory.eligibility,
      imageAsset:
          'assets/images/Learn & Prepare/Can I Donate If I Got a Tattoo.jpg',
    ),
    ContentItem(
      id: 'CNT-007',
      title: 'How Often Can You Donate?',
      subtitle:
          'The interval depends on the blood component, donor history and current guidelines.',
      body:
          'Donation intervals differ by component, donor history and current '
          'blood-service policy. Do not rely on a general schedule to decide '
          'when you are eligible. TABANG displays recorded eligibility '
          'information, and the blood-service team confirms when you may '
          'donate again.',
      tag: 'INTERVALS',
      category: ContentCategory.eligibility,
      imageAsset:
          'assets/images/Learn & Prepare/How Often Can You Donate.jpg',
    ),
    ContentItem(
      id: 'CNT-008',
      title: 'Why TABANG Never Shows Real Names',
      subtitle:
          'Donor and patient identities are protected until a permitted reveal.',
      body:
          'TABANG uses aliases on community-facing surfaces. Personal details '
          'are handled through access controls and the application’s '
          'identity-reveal process, so people can coordinate without '
          'unnecessarily exposing private information to everyone.',
      tag: 'PRIVACY',
      category: ContentCategory.eligibility,
      imageAsset:
          'assets/images/Learn & Prepare/Why TABANG Never Shows Real Names.jpg',
    ),
    ContentItem(
      id: 'CNT-009',
      title: "A stranger's donation saved my daughter's life.",
      subtitle:
          'A clearly labelled fictional example of how community coordination can help a family.',
      body:
          'SAMPLE STORY — This is a fictional scenario created for the Home '
          'page preview. It is not a report about a real patient, donor or '
          'transfusion. Real stories may be published only with the '
          'appropriate consent and verification.',
      tag: 'SAMPLE STORY',
      category: ContentCategory.stories,
      imageAsset:
          "assets/images/Announcements & Stories/A stranger's donation saved my daughter's life.jpg",
    ),
    ContentItem(
      id: 'CNT-010',
      title: 'Meet Mark: 50th Blood Donation Milestone',
      subtitle:
          'A fictional spotlight example showing how donor milestones could be shared.',
      body:
          'SAMPLE SPOTLIGHT — Mark is a fictional profile used for layout '
          'preview only. It does not describe a real donor or verified '
          'donation history. Any real donor spotlight must be shared with '
          'the donor’s consent and verified details.',
      tag: 'SAMPLE SPOTLIGHT',
      category: ContentCategory.stories,
      imageAsset:
          'assets/images/Announcements & Stories/daniel-article-1000x800px.png',
    ),
    ContentItem(
      id: 'CNT-011',
      title: 'What to Bring on Donation Day',
      subtitle:
          'Bring identification and any documents requested by the donation site.',
      body:
          'Check your appointment instructions before travelling. Bring a '
          'valid identification document and any donor records requested by '
          'the site. Follow the screening team’s advice about meals, fluids '
          'and preparation.',
      tag: 'CHECKLIST',
      category: ContentCategory.tips,
      imageAsset:
          'assets/images/Learn & Prepare/What to Bring on Donation Day.jpg',
    ),
    ContentItem(
      id: 'CNT-012',
      title: 'How Donation Helps the Whole Community',
      subtitle:
          'Voluntary donation supports a safer and more dependable blood supply.',
      body:
          'Voluntary, unpaid donation is an important part of a safe and '
          'sustainable blood supply. Blood components support different '
          'types of patient care, and every donation is handled through '
          'established screening, testing and processing procedures. '
          'Regular participation helps services plan for patient needs.',
      tag: 'WHY DONATE',
      category: ContentCategory.explore,
      imageAsset:
          'assets/images/Announcements & Stories/How Donation Helps the Whole Community.jpg',
    ),
    ContentItem(
      id: 'CNT-013',
      title: 'Plan Your Recovery After Donating',
      subtitle:
          'Rest, hydrate and follow the aftercare advice from the donation team.',
      body:
          'Before leaving the donation site, make sure you understand the '
          'aftercare instructions provided by staff. Take the recommended '
          'rest, follow their advice about activity and fluids, and contact '
          'the blood-service team if you have concerns after your visit.',
      tag: 'AFTERCARE',
      category: ContentCategory.tips,
      imageAsset:
          'assets/images/Learn & Prepare/Plan Your Recovery After Donation.jpg',
    ),
  ];
}
