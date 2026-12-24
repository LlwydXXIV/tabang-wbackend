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
    publicHandle: 'user#ABCDEF00000$id',
  );
}

void main() {
  final donors = <AppUser>[
    _donor(id: '1', barangay: 'Zone 1', bloodType: BloodType.aPos),
    _donor(id: '2', barangay: 'Zone 2', bloodType: BloodType.oNeg),
    _donor(id: '3', barangay: 'Zone 1'),
    _donor(id: '4', barangay: 'Zone 3', bloodType: BloodType.aPos),
  ];

  group('filterOperationsDonors', () {
    test('All includes every registered donor, including unknown blood type', () {
      final result = filterOperationsDonors(donors: donors);

      expect(result.map((donor) => donor.id), ['1', '2', '3', '4']);
    });

    test('blood type filter returns only exact matches', () {
      final result = filterOperationsDonors(
        donors: donors,
        bloodType: BloodType.aPos,
      );

      expect(result.map((donor) => donor.id), ['1', '4']);
    });

    test('barangay and blood type filters combine', () {
      final result = filterOperationsDonors(
        donors: donors,
        bloodType: BloodType.aPos,
        barangay: 'Zone 1',
      );

      expect(result.map((donor) => donor.id), ['1']);
    });

    test('search filters by the public donor handle, not private account data', () {
      final result = filterOperationsDonors(
        donors: donors,
        query: 'user#abcdef000004',
      );

      expect(result.map((donor) => donor.id), ['4']);
    });
  });
}
