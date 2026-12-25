import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/pdf_export.dart';
import 'package:tabang/core/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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

    test('request detail packet requires all three mandatory attachments', () {
      final requester = AppUser(
        id: 'member-1',
        firstName: 'Sample',
        lastName: 'Requester',
        alias: 'sample.requester',
        email: 'sample@example.test',
        phone: '09171234567',
        barangay: 'Zone 1',
        role: UserRole.recipient,
        registeredOn: DateTime(2026, 1, 1),
      );
      final incomplete = bloodRequestDetailPdfFields(
        request,
        requester: requester,
        documents: const [],
      );
      expect(
        missingRequiredTabangPdfFields(incomplete),
        containsAll(RequestDocuments.required.map(
          (kind) => 'Required document: $kind',
        )),
      );

      final attachments = RequestDocuments.required
          .map((kind) => RequestDocument(
                kind: kind,
                fileName: '${kind.hashCode}.pdf',
                bytes: Uint8List.fromList([1, 2, 3]),
              ))
          .toList(growable: false);
      final complete = bloodRequestDetailPdfFields(
        request,
        requester: requester,
        documents: attachments,
      );
      expect(missingRequiredTabangPdfFields(complete), isEmpty);
      expect(complete.any((field) => field.label == 'Requester email'), isTrue);
    });

    test('request packet keeps required document fields blank until reviewed', () {
      final requester = AppUser(
        id: 'requester-pdf-1',
        firstName: 'Jordan',
        lastName: 'Requester',
        alias: 'jordan.requester',
        email: 'jordan@example.test',
        phone: '09171234567',
        barangay: 'Zone 1',
        role: UserRole.recipient,
        registeredOn: DateTime(2026, 1, 1),
      );
      final attachments = RequestDocuments.required
          .map(
            (kind) => RequestDocument(
              kind: kind,
              fileName: '${kind.hashCode}.pdf',
              bytes: Uint8List.fromList([1, 2, 3]),
            ),
          )
          .toList(growable: false);

      final awaitingReview = bloodRequestReviewPacketFields(
        request,
        requester: requester,
        documents: attachments,
      );
      expect(
        missingRequiredTabangPdfFields(awaitingReview),
        containsAll(
          RequestDocuments.required.map(
            (kind) => 'Required document: $kind',
          ),
        ),
      );

      final reviewed = bloodRequestReviewPacketFields(
        request,
        requester: requester,
        documents: attachments,
        reviewedDocumentKinds: RequestDocuments.required.toSet(),
      );
      expect(missingRequiredTabangPdfFields(reviewed), isEmpty);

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
      final unscheduledPacket = bloodRequestReviewPacketFields(
        unscheduled,
        requester: requester,
        documents: attachments,
        reviewedDocumentKinds: RequestDocuments.required.toSet(),
      );
      expect(
        missingRequiredTabangPdfFields(unscheduledPacket),
        contains('Booked slot'),
      );
    });

    test('blood unit PDF can be generated with its barcode', () async {
      final unit = BloodUnit(
        barcode: 'TAB-UNIT-000123',
        bloodType: BloodType.oPos,
        component: BloodComponent.packedRbc,
        storageBay: 'A-01',
        status: UnitStatus.available,
        collectedOn: DateTime(2026, 12, 1),
        expiresOn: DateTime(2027, 1, 1),
      );
      final bytes = await buildBloodUnitPdfBytes(unit);
      expect(bytes, isNotEmpty);
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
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
