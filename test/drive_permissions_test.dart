import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/drive_permissions.dart';
import 'package:tabang/core/models.dart';

void main() {
  group('blood-drive thumbnail permissions', () {
    test('staff and system administrators may attach event thumbnails', () {
      expect(canManageBloodDriveThumbnails(UserRole.admin), isTrue);
      expect(canManageBloodDriveThumbnails(UserRole.staff), isTrue);
    });

    test('community roles cannot attach event thumbnails', () {
      expect(canManageBloodDriveThumbnails(UserRole.user), isFalse);
      expect(canManageBloodDriveThumbnails(UserRole.donor), isFalse);
      expect(canManageBloodDriveThumbnails(UserRole.recipient), isFalse);
    });
  });
}
