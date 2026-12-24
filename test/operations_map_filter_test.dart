import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/models.dart';
import 'package:tabang/core/operations_map_filter.dart';

AppUser _donor({
  required String id,
  required String barangay,
  BloodType? bloodType,
}) {
  return AppUser(
    id: id,
    firstName: '',
    lastName: '',
    alias: 'donor-$id',
    email: '',
    phone: '',
    barangay: barangay,
    role: UserRole.donor,
    registeredOn: DateTime(2026, 1, 1),
    bloodType: bloodType,
  );
}

void main() {
  final donors = <AppUser>[
    _donor(id: '1', barangay: 'Zone 1', bloodType: BloodType.aPositive),
    _donor(id: '2', barangay: 'Zone 2', bloodType: BloodType.oNegative),
    _donor(id: '3', barangay: 'Zone 1'),
    _donor(id: '4', barangay: 'Zone 3', bloodType: BloodType.aPositive),
  ];

  group('filterOperationsDonors', () {
    test('All includes every registered donor, including unknown blood type', () {
      final result = filterOperationsDonors(donors: donors);

      expect(result.map((donor) => donor.id), ['1', '2', '3', '4']);
    });

    test('blood type filter returns only exact matches', () {
      final result = filterOperationsDonors(
        donors: donors,
        bloodType: BloodType.aPositive,
      );

      expect(result.map((donor) => donor.id), ['1', '4']);
    });

    test('barangay and blood type filters combine', () {
      final result = filterOperationsDonors(
        donors: donors,
        bloodType: BloodType.aPositive,
        barangay: 'Zone 1',
      );

      expect(result.map((donor) => donor.id), ['1']);
    });

    test('search filters by stable donor handle and does not expose aliases', () {
      final result = filterOperationsDonors(
        donors: donors,
        query: 'Donor #4',
      );

      expect(result.map((donor) => donor.id), ['4']);
    });
  });
}
