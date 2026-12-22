import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/models.dart';
import 'package:tabang/core/request_ownership.dart';

BloodRequest _request({
  required String id,
  required String requesterId,
  String patientAlias = 'Maria Santos',
  String? note,
  RequestStatus status = RequestStatus.open,
}) => BloodRequest(
  id: id,
  requesterId: requesterId,
  patientAlias: patientAlias,
  bloodType: BloodType.oNeg,
  component: BloodComponent.packedRbc,
  unitsNeeded: 1,
  hospital: 'Digos Provincial Hospital',
  barangay: 'Zone 2',
  urgency: RequestUrgency.critical,
  createdAt: DateTime.utc(2025, 11, 1),
  status: status,
  source: RequestSource.donorNetwork,
  note: note,
);

void main() {
  group('request ownership', () {
    const juanId = '11111111-1111-4111-8111-111111111111';
    const mariaId = '22222222-2222-4222-8222-222222222222';

    test('Maria’s request is not Juan’s even when names or aliases match', () {
      final mariaRequest = _request(
        id: '33333333-3333-4333-8333-333333333333',
        requesterId: mariaId,
        patientAlias: 'JuanDC',
      );

      expect(mariaRequest.patientAlias, 'JuanDC');
      expect(requestBelongsToUser(mariaRequest, juanId), isFalse);
      expect(requestBelongsToUser(mariaRequest, mariaId), isTrue);
      expect(requestBelongsToUser(mariaRequest, null), isFalse);
    });

    test('Juan’s own request is identified by his unique auth id', () {
      final juanRequest = _request(
        id: '44444444-4444-4444-8444-444444444444',
        requesterId: juanId,
      );

      expect(requestBelongsToUser(juanRequest, juanId), isTrue);
      expect(requestBelongsToUser(juanRequest, mariaId), isFalse);
    });

    test('private owner row wins over its public duplicate on refresh', () {
      final privateRequest = _request(
        id: '55555555-5555-4555-8555-555555555555',
        requesterId: juanId,
        note: 'Private clinical note',
      );
      final publicRequest = _request(
        id: privateRequest.id,
        requesterId: '',
      );

      final merged = mergeRequestSnapshots(
        ownRequests: [privateRequest],
        publicRequests: [publicRequest],
      );

      expect(merged, hasLength(1));
      expect(merged.single.requesterId, juanId);
      expect(merged.single.note, 'Private clinical note');
      expect(requestBelongsToUser(merged.single, juanId), isTrue);
    });

    test('only open donor-network requests accept donor responses', () {
      final open = _request(
        id: '66666666-6666-4666-8666-666666666666',
        requesterId: mariaId,
      );
      final matched = _request(
        id: open.id,
        requesterId: mariaId,
        status: RequestStatus.matched,
      );

      expect(open.acceptsDonorResponses, isTrue);
      expect(matched.acceptsDonorResponses, isFalse);
      expect(
        mergeRequestSnapshots(
          ownRequests: [matched],
          publicRequests: [open],
        ).single.status,
        RequestStatus.matched,
      );
    });
  });
}
