import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/pdf_export.dart';
import 'package:tabang/core/models.dart';

void main() {
  group('TABANG PDF export field validation', () {
    test('a missing required field is reported by label', () {
      final missing = missingRequiredTabangPdfFields(const [
        TabangPdfField('Member name', 'Jordan Santos'),
        TabangPdfField('Contact number', ''),
      ]);

      expect(missing, ['Contact number']);
    });

    test('an intentionally optional blank field does not block export', () {
      final missing = missingRequiredTabangPdfFields(const [
        TabangPdfField('Member name', 'Jordan Santos'),
        TabangPdfField('Clinical note', '', requiredForExport: false),
      ]);

      expect(missing, isEmpty);
    });

    test('whitespace-only required values count as missing', () {
      final missing = missingRequiredTabangPdfFields(const [
        TabangPdfField('Hospital', '   '),
      ]);

      expect(missing, ['Hospital']);
    });
  });

  group('inventory PDF field requirements', () {
    final request = BloodRequest(
      id: 'request-1',
      requesterId: 'member-1',
      patientAlias: 'Patient #123',
      bloodType: BloodType.oPos,
      component: BloodComponent.packedRbc,
      unitsNeeded: 2,
      hospital: 'Davao Medical Center',
      barangay: 'Zone 1',
      urgency: RequestUrgency.urgent,
      createdAt: DateTime(2026, 12, 20),
      scheduledFor: DateTime(2026, 12, 28, 9),
    );

    test('blood unit export requires the complete inventory identity', () {
      final unit = BloodUnit(
        barcode: 'TAB-001',
        bloodType: BloodType.oPos,
        component: BloodComponent.packedRbc,
        storageBay: 'A-01',
        status: UnitStatus.available,
        collectedOn: DateTime(2026, 12, 1),
        expiresOn: DateTime(2027, 1, 1),
      );
      expect(missingRequiredTabangPdfFields(bloodUnitPdfFields(unit)), isEmpty);
    });

    test('unassigned storage locations block inventory PDF export', () {
      final unassignedUnit = BloodUnit(
        barcode: 'TAB-UNASSIGNED',
        bloodType: BloodType.oPos,
        component: BloodComponent.packedRbc,
        storageBay: 'Unassigned',
        status: UnitStatus.available,
        collectedOn: DateTime(2026, 12, 1),
        expiresOn: DateTime(2027, 1, 1),
      );
      expect(
        missingRequiredTabangPdfFields(bloodUnitPdfFields(unassignedUnit)),
        contains('Storage location'),
      );
    });

    test('expired units export as Expired even if stored status is Available', () {
      final expiredUnit = BloodUnit(
        barcode: 'TAB-EXPIRED',
        bloodType: BloodType.oPos,
        component: BloodComponent.packedRbc,
        storageBay: 'A-01',
        status: UnitStatus.available,
        collectedOn: DateTime(2025, 1, 1),
        expiresOn: DateTime(2025, 1, 2),
      );
      final statusField = bloodUnitPdfFields(expiredUnit).firstWhere(
        (field) => field.label == 'Inventory status',
      );
      expect(statusField.value, 'Expired');
    });

    test('request export includes required request information', () {
      expect(missingRequiredTabangPdfFields(bloodRequestPdfFields(request)), isEmpty);
      final incomplete = BloodRequest(
        id: request.id,
        requesterId: request.requesterId,
        patientAlias: request.patientAlias,
        bloodType: request.bloodType,
        component: request.component,
        unitsNeeded: request.unitsNeeded,
        hospital: '',
        barangay: request.barangay,
        urgency: request.urgency,
        createdAt: request.createdAt,
      );
      expect(
        missingRequiredTabangPdfFields(bloodRequestPdfFields(incomplete)),
        contains('Hospital'),
      );
    });

    test('booked-slot export requires a scheduled date and time', () {
      expect(missingRequiredTabangPdfFields(bookedSlotPdfFields(request)), isEmpty);
      final unscheduled = BloodRequest(
        id: request.id,
        requesterId: request.requesterId,
        patientAlias: request.patientAlias,
        bloodType: request.bloodType,
        component: request.component,
        unitsNeeded: request.unitsNeeded,
        hospital: request.hospital,
        barangay: request.barangay,
        urgency: request.urgency,
        createdAt: request.createdAt,
      );
      expect(
        missingRequiredTabangPdfFields(bookedSlotPdfFields(unscheduled)),
        contains('Booked slot'),
      );
    });
  });
}
