import '../../core/home_content_catalog.dart';
import '../../core/models.dart';

/// Bundled fallback content for the debug Home preview when Supabase has no
/// published Home feed yet. Live demo equivalents are separately seeded and
/// explicitly labelled in Supabase; production builds never use this fallback.
class HomePreviewData {
  const HomePreviewData._();

  static const List<ContentItem> content = HomeContentCatalog.content;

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
