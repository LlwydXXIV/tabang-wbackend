import 'models.dart';

/// Applies the Operations donor-pane filters to the complete staff directory.
///
/// A null [bloodType] means All, and deliberately includes registered donors
/// whose blood type has not yet been recorded. Public eligibility filtering is
/// kept separate from this staff-only oversight list.
List<AppUser> filterOperationsDonors({
  required Iterable<AppUser> donors,
  BloodType? bloodType,
  String? barangay,
  String query = '',
}) {
  final normalizedQuery = query.trim().toLowerCase();
  return donors.where((donor) {
    if (barangay != null && donor.barangay != barangay) return false;
    if (bloodType != null && donor.bloodType != bloodType) return false;
    if (normalizedQuery.isEmpty) return true;
    return donor.mapHandle.toLowerCase().contains(normalizedQuery) ||
        (donor.shareBarangay &&
            donor.barangay.toLowerCase().contains(normalizedQuery)) ||
        (donor.bloodType?.label.toLowerCase().contains(normalizedQuery) ??
            false);
  }).toList(growable: false);
}
