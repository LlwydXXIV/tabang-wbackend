import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/auth.dart';
import 'package:tabang/core/repository.dart';

void main() {
  test('application repositories do not seed demo records at startup', () {
    final repository = TabangRepository.instance;

    // Legacy local authentication must not provision demo credentials either.
    AuthService.instance.bootstrap();

    expect(repository.users, isEmpty);
    expect(repository.units, isEmpty);
    expect(repository.requests, isEmpty);
    expect(repository.threads, isEmpty);
    expect(repository.reports, isEmpty);
    expect(repository.drives, isEmpty);
    expect(repository.content, isEmpty);
    expect(repository.activityLog, isEmpty);
    expect(repository.openDonorApplications, isEmpty);
  });
}
