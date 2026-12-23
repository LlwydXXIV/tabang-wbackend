import '../../core/models.dart';

/// Bundled fallback content for the debug Home preview when Supabase has no
/// published Home feed yet. Live demo equivalents are separately seeded and
/// explicitly labelled in Supabase; production builds never use this fallback.
class HomePreviewData {
  const HomePreviewData._();

  static const List<ContentItem> content = [
    ContentItem(
      id: 'PREVIEW-CNT-001',
      title: 'One Donation, Three Lives',
      subtitle:
          'A single donation can be separated into components that help different patients.',
      body:
          'A whole-blood donation may be separated into red cells, platelets '
          'and plasma for different patients. Every donation must be screened '
          'and processed by qualified blood-service personnel before use.',
      tag: 'WHY DONATE',
      category: ContentCategory.explore,
      imageAsset: 'assets/images/hero_donation.jpg',
    ),
    ContentItem(
      id: 'PREVIEW-CNT-002',
      title: 'Hydration Before Donating',
      subtitle:
          'Drink water before your appointment and follow the screening team’s instructions.',
      body:
          'Arrive well hydrated and follow the advice given by the blood-service '
          'team. Individual preparation needs can vary, so the screening team '
          'will confirm what is appropriate for your appointment.',
      tag: 'PRE-DONATION',
      category: ContentCategory.tips,
      imageAsset:
          'assets/images/Learn & Prepare/Hydration First Before Donating.jpg',
    ),
    ContentItem(
      id: 'PREVIEW-CNT-003',
      title: 'Eat Iron-Rich Foods',
      subtitle:
          'Include a variety of iron-containing foods as part of a balanced diet.',
      body:
          'Foods such as beans, leafy vegetables and meat can contribute iron '
          'to a balanced diet. Whether you are eligible to donate is determined '
          'by the blood-service team during screening.',
      tag: 'NUTRITION',
      category: ContentCategory.tips,
      imageAsset: 'assets/images/Learn & Prepare/Eat Iron-Rich Foods.jpg',
    ),
    ContentItem(
      id: 'PREVIEW-CNT-004',
      title: 'Post-Donation Rest & Recovery',
      subtitle:
          'Take it easy after donating and follow the instructions from staff.',
      body:
          'After donating, take the recovery time recommended by the staff, '
          'drink fluids and avoid strenuous activity as directed. Tell the '
          'team if you feel unwell before leaving the donation site.',
      tag: 'RECOVERY',
      category: ContentCategory.tips,
      imageAsset:
          'assets/images/Learn & Prepare/Post-Donation Rest & Recovery.jpg',
    ),
    ContentItem(
      id: 'PREVIEW-CNT-005',
      title: 'Donation Requirements',
      subtitle:
          'Age, weight and health requirements are checked during screening.',
      body:
          'Eligibility depends on current blood-service guidelines and an '
          'individual screening. Bring a valid identification document and '
          'answer the screening questions honestly. Staff make the final '
          'eligibility decision.',
      tag: 'CHECKLIST',
      category: ContentCategory.eligibility,
      imageAsset:
          'assets/images/Learn & Prepare/Basic Requirements = Age, Weight & Health.jpg',
    ),
    ContentItem(
      id: 'PREVIEW-CNT-006',
      title: 'Can I Donate If I Have a Tattoo?',
      subtitle:
          'Tattoo-related deferrals depend on the circumstances and current guidance.',
      body:
          'A tattoo does not have one universal deferral rule in every setting. '
          'The screening team will ask when and where it was done and apply '
          'the current blood-service guidelines before deciding whether you '
          'can donate.',
      tag: 'FAQ',
      category: ContentCategory.eligibility,
      imageAsset:
          'assets/images/Learn & Prepare/Can I Donate If I Got a Tattoo.jpg',
    ),
    ContentItem(
      id: 'PREVIEW-CNT-007',
      title: 'How Often Can You Donate?',
      subtitle:
          'The interval depends on the blood component and the applicable guidelines.',
      body:
          'Donation intervals differ by component, donor history and current '
          'blood-service policy. TABANG displays the recorded eligibility '
          'information; the blood-service team confirms when a donor may '
          'donate again.',
      tag: 'INTERVALS',
      category: ContentCategory.eligibility,
      imageAsset:
          'assets/images/Learn & Prepare/How Often Can You Donate.jpg',
    ),
    ContentItem(
      id: 'PREVIEW-CNT-008',
      title: 'Why TABANG Uses Private Identities',
      subtitle:
          'Donor and patient identities are protected until a permitted reveal.',
      body:
          'TABANG uses aliases on community-facing surfaces. Personal details '
          'are handled through the application’s identity-reveal process and '
          'access controls so people can coordinate without exposing private '
          'information to everyone.',
      tag: 'PRIVACY',
      category: ContentCategory.eligibility,
      imageAsset:
          'assets/images/Learn & Prepare/Why TABANG Never Shows Real Names.jpg',
    ),
    ContentItem(
      id: 'PREVIEW-CNT-009',
      title: 'A Community Donation Story',
      subtitle:
          'An illustrative example of how community coordination can help families.',
      body:
          'This is an illustrative sample story, not a report about a real '
          'patient or donor. It demonstrates the kind of community update '
          'that may appear here when the chapter publishes a verified story.',
      tag: 'SAMPLE STORY',
      category: ContentCategory.stories,
      imageAsset:
          "assets/images/Announcements & Stories/A stranger's donation saved my daughter's life.jpg",
    ),
    ContentItem(
      id: 'PREVIEW-CNT-010',
      title: 'Donor Milestone Spotlight',
      subtitle:
          'An illustrative profile celebrating consistency and voluntary donation.',
      body:
          'This is a fictional sample profile for layout preview only. Real '
          'donor spotlights should be published only with the donor’s consent '
          'and verified details.',
      tag: 'SAMPLE SPOTLIGHT',
      category: ContentCategory.stories,
      imageAsset:
          'assets/images/Announcements & Stories/daniel-article-1000x800px.png',
    ),
    ContentItem(
      id: 'PREVIEW-CNT-011',
      title: 'What to Bring on Donation Day',
      subtitle:
          'Bring identification and any documents requested by the donation site.',
      body:
          'Check the appointment instructions before travelling. Bring a '
          'valid identification document and any donor records requested by '
          'the site. Follow the screening team’s advice about meals, fluids '
          'and preparation.',
      tag: 'CHECKLIST',
      category: ContentCategory.tips,
      imageAsset:
          'assets/images/Learn & Prepare/What to Bring on Donation Day.jpg',
    ),
    ContentItem(
      id: 'PREVIEW-CNT-012',
      title: 'How Donation Helps the Community',
      subtitle:
          'Voluntary donation supports a safer and more dependable blood supply.',
      body:
          'Voluntary, unpaid donation is an important part of a safe and '
          'sustainable blood supply. Blood components support different types '
          'of patient care, and each donation is handled through established '
          'screening and processing procedures.',
      tag: 'WHY DONATE',
      category: ContentCategory.explore,
      imageAsset:
          'assets/images/Announcements & Stories/How Donation Helps the Whole Community.jpg',
    ),
    ContentItem(
      id: 'PREVIEW-CNT-013',
      title: 'Plan Your Recovery After Donating',
      subtitle:
          'Rest, hydrate and follow the aftercare advice from the donation team.',
      body:
          'Before leaving, make sure you understand the aftercare instructions '
          'provided by staff. Take the recommended rest, keep the donation '
          'site clean and seek advice from the blood-service team if you '
          'develop concerning symptoms.',
      tag: 'AFTERCARE',
      category: ContentCategory.tips,
      imageAsset:
          'assets/images/Learn & Prepare/Plan Your Recovery After Donation.jpg',
    ),
  ];

  /// Example drives are generated relative to today so the preview remains
  /// visually useful. They are closed and must never trigger a booking flow.
  static List<BloodDrive> drives(DateTime now) {
    DateTime atDay(int offset, int hour) {
      final day = DateTime(now.year, now.month, now.day)
          .add(Duration(days: offset));
      return DateTime(day.year, day.month, day.day, hour);
    }

    return [
      BloodDrive(
        id: 'PREVIEW-DRV-001',
        title: 'Digos City Gym Blood Drive',
        venue: 'Digos City Gymnasium, Zone 3',
        barangay: 'Zone 3',
        lat: 6.74378,
        lng: 125.35629,
        startsAt: atDay(4, 8),
        endsAt: atDay(4, 15),
        expectedDonors: 120,
        isOpenForRegistration: false,
        photoAsset:
            'assets/images/Blood Drives/Digos City Gym Blood Drive.jpg',
      ),
      BloodDrive(
        id: 'PREVIEW-DRV-002',
        title: 'Barangay Matti Health Drive',
        venue: 'Matti Covered Court',
        barangay: 'Matti',
        lat: 6.7683092,
        lng: 125.3078194,
        startsAt: atDay(8, 9),
        endsAt: atDay(8, 14),
        expectedDonors: 75,
        isOpenForRegistration: false,
        photoAsset:
            'assets/images/Blood Drives/Barangay Matti Health Drive.jpg',
      ),
      BloodDrive(
        id: 'PREVIEW-DRV-003',
        title: 'Cor Jesu College Campus Mobile Drive',
        venue: 'Cor Jesu College, Student Activity Center',
        barangay: 'Zone 2',
        lat: 6.75210,
        lng: 125.35365,
        startsAt: atDay(14, 10),
        endsAt: atDay(14, 16),
        expectedDonors: 150,
        isOpenForRegistration: false,
        photoAsset:
            'assets/images/Blood Drives/Cor Jesu College Campus Drive.jpg',
      ),
      BloodDrive(
        id: 'PREVIEW-DRV-004',
        title: 'Aplaya Coastal Community Drive',
        venue: 'Aplaya Barangay Hall',
        barangay: 'Aplaya',
        lat: 6.7365659,
        lng: 125.3775360,
        startsAt: atDay(5, 8),
        endsAt: atDay(5, 13),
        expectedDonors: 60,
        isOpenForRegistration: false,
        photoAsset:
            'assets/images/Blood Drives/Aplaya Community Drive.jpg',
      ),
      BloodDrive(
        id: 'PREVIEW-DRV-005',
        title: 'San Jose Community Bloodletting',
        venue: 'San Jose Barangay Hall',
        barangay: 'San Jose',
        lat: 6.7331466,
        lng: 125.3549049,
        startsAt: atDay(11, 9),
        endsAt: atDay(11, 17),
        expectedDonors: 95,
        isOpenForRegistration: false,
        photoAsset:
            'assets/images/Blood Drives/San Jose Community Bloodletting.jpg',
      ),
    ];
  }
}
