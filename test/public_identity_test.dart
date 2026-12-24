import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/models.dart';

void main() {
  group('public identity labels', () {
    AppUser user({
      bool showRealName = false,
      UserRole role = UserRole.donor,
      String? publicDisplayName,
      String? publicHandle = 'user#A1B2C3D4E5F6',
    }) {
      return AppUser(
        id: '1',
        firstName: 'Sample',
        middleName: 'Middle',
        lastName: 'Donor',
        alias: 'Friendly nickname',
        email: 'sample@example.invalid',
        phone: '',
        barangay: 'Zone 1',
        role: role,
        registeredOn: DateTime.utc(2026),
        publicHandle: publicHandle,
        publicDisplayName: publicDisplayName,
        showRealName: showRealName,
      );
    }

    test('uses the role-scoped ID by default, not the friendly alias', () {
      expect(user().mapHandle, 'user#A1B2C3D4E5F6');
    });

    test('uses the real name only after explicit opt-in', () {
      expect(
        user(showRealName: true).mapHandle,
        'Sample Middle Donor',
      );
      expect(user(showRealName: false).mapHandle, 'user#A1B2C3D4E5F6');
    });

    test('uses the same generic account ID for every public role', () {
      expect(
        user(
          role: UserRole.recipient,
          publicHandle: 'user#A1B2C3D4E5F6',
        ).mapHandle,
        'user#A1B2C3D4E5F6',
      );
      expect(
        user(
          role: UserRole.staff,
          publicHandle: 'user#A1B2C3D4E5F6',
        ).mapHandle,
        'user#A1B2C3D4E5F6',
      );
      expect(
        user(
          role: UserRole.admin,
          publicHandle: 'user#A1B2C3D4E5F6',
        ).mapHandle,
        'user#A1B2C3D4E5F6',
      );
    });

    test('keeps the stable role ID for private support attribution', () {
      expect(user(showRealName: true).stablePublicHandle, 'user#A1B2C3D4E5F6');
    });

    test('uses the server-projected public label when available', () {
      expect(
        user(publicDisplayName: 'user#A1B2C3D4E5F6').mapHandle,
        'user#A1B2C3D4E5F6',
      );
      expect(
        user(
          showRealName: true,
          publicDisplayName: 'Sample Middle Donor',
        ).mapHandle,
        'Sample Middle Donor',
      );
    });

    test('drops a stale projected label when the preference changes', () {
      final realNameProjection = user(
        showRealName: true,
        publicDisplayName: 'Sample Middle Donor',
      );
      expect(realNameProjection.copyWith(showRealName: false).mapHandle,
          'user#A1B2C3D4E5F6');

      final privateProjection = user(
        publicDisplayName: 'user#A1B2C3D4E5F6',
      );
      expect(
        privateProjection.copyWith(showRealName: true).mapHandle,
        'Sample Middle Donor',
      );
    });

    test('falls back to a generic user ID when older data has no handle', () {
      expect(user(publicHandle: null).mapHandle, 'user#000000000001');
    });
  });
}
