import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/models.dart';
import 'package:tabang/core/repository.dart';

void main() {
  final repository = TabangRepository.instance;

  setUp(() {
    repository.resetForTesting();
  });

  test('staff can restore a rejected request to pending review', () {
    final staff = repository.users.firstWhere(
      (user) => user.role == UserRole.admin,
    );
    final request = repository.requests.firstWhere(
      (item) => item.canBeRejected,
    );

    expect(
      repository.rejectRequest(
        request.id,
        actorId: staff.id,
        reason: 'The uploaded documents need correction.',
      ),
      isTrue,
    );
    expect(
      repository.requests.firstWhere((item) => item.id == request.id).status,
      RequestStatus.rejected,
    );
    expect(
      repository.requests.firstWhere((item) => item.id == request.id).reviewNote,
      'The uploaded documents need correction.',
    );

    expect(
      repository.undoRejectRequest(request.id, actorId: staff.id),
      isTrue,
    );
    final restored = repository.requests.firstWhere((item) => item.id == request.id);
    expect(restored, isNotNull);
    expect(restored!.status, RequestStatus.pendingReview);
    expect(restored.reviewNote, isNull);
    expect(restored.reviewedById, isNull);
  });

  test('a second restore cannot reopen an already restored request', () {
    final staff = repository.users.firstWhere(
      (user) => user.role == UserRole.admin,
    );
    final request = repository.requests.firstWhere(
      (item) => item.canBeRejected,
    );

    expect(
      repository.rejectRequest(
        request.id,
        actorId: staff.id,
        reason: 'Incorrect attachment.',
      ),
      isTrue,
    );
    expect(
      repository.undoRejectRequest(request.id, actorId: staff.id),
      isTrue,
    );
    expect(
      repository.undoRejectRequest(request.id, actorId: staff.id),
      isFalse,
    );
  });
}
