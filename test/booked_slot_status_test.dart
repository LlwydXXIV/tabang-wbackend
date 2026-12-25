import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/models.dart';

void main() {
  BloodRequest requestWithStatus(RequestStatus status) => BloodRequest(
    id: 'request-1',
    requesterId: 'member-1',
    patientAlias: 'Patient #123',
    bloodType: BloodType.oPos,
    component: BloodComponent.packedRbc,
    unitsNeeded: 1,
    hospital: 'Davao Medical Center',
    barangay: 'Zone 1',
    urgency: RequestUrgency.routine,
    createdAt: DateTime(2026, 12, 20),
    scheduledFor: DateTime(2026, 12, 28, 9),
    status: status,
  );

  test('only verified open and matched requests confirm a booked slot', () {
    expect(
      requestWithStatus(RequestStatus.open).isBookedSlotConfirmed,
      isTrue,
    );
    expect(
      requestWithStatus(RequestStatus.matched).isBookedSlotConfirmed,
      isTrue,
    );
    for (final status in [
      RequestStatus.pendingReview,
      RequestStatus.rejected,
      RequestStatus.cancelled,
      RequestStatus.fulfilled,
    ]) {
      expect(
        requestWithStatus(status).isBookedSlotConfirmed,
        isFalse,
        reason: status.name,
      );
    }
  });
}
