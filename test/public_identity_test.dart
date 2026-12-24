import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/models.dart';
import 'package:tabang/core/supabase/row_mappers.dart';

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

    test('uses the generic account ID by default, not the friendly alias', () {
      expect(user().mapHandle, 'user#A1B2C3D4E5F6');
    });

    test('uses the chosen username only after explicit opt-in', () {
      expect(
        user(showRealName: true).mapHandle,
        'Friendly nickname',
      );
      expect(user(showRealName: false).mapHandle, 'user#A1B2C3D4E5F6');
    });

    test('uses the same generic account ID for every public role', () {
      for (final role in UserRole.values) {
        expect(user(role: role).mapHandle, 'user#A1B2C3D4E5F6');
      }
    });

    test('keeps the stable account ID for private support attribution', () {
      expect(
        user(showRealName: true).stablePublicHandle,
        'user#A1B2C3D4E5F6',
      );
    });

    test('uses the server-projected public label when available', () {
      expect(
        user(publicDisplayName: 'user#A1B2C3D4E5F6').mapHandle,
        'user#A1B2C3D4E5F6',
      );
      expect(
        user(
          showRealName: true,
          publicDisplayName: 'Friendly nickname',
        ).mapHandle,
        'Friendly nickname',
      );
    });

    test('drops a stale projected label when the preference changes', () {
      final realNameProjection = user(
        showRealName: true,
        publicDisplayName: 'Friendly nickname',
      );
      expect(realNameProjection.copyWith(showRealName: false).mapHandle,
          'user#A1B2C3D4E5F6');

      final privateProjection = user(
        publicDisplayName: 'user#A1B2C3D4E5F6',
      );
      expect(
        privateProjection.copyWith(showRealName: true).mapHandle,
        'Friendly nickname',
      );
    });

    test('maps the public directory username into the donor label', () {
      final donor = RowMappers.donorFromPublicDirectoryRow({
        'user_id': '11111111-1111-1111-1111-111111111111',
        'display_name': 'Friendly nickname',
        'blood_type': 'O_POS',
        'barangay': 'Zone 1',
        'photo_path': null,
      });
      expect(donor.mapHandle, 'Friendly nickname');
    });
    test('falls back to a generic user ID when older data has no handle', () {
      expect(user(publicHandle: null).mapHandle, 'user#000000000001');
    });
  });
}
