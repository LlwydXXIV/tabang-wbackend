import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/models.dart';
import 'package:tabang/core/supabase/enum_maps.dart';

void main() {
  group('EnumMaps round-trips every value', () {
    test('BloodType', () {
      for (final v in BloodType.values) {
        final db = EnumMaps.bloodTypeToDb[v];
        expect(db, isNotNull, reason: 'no DB mapping for $v');
        expect(EnumMaps.bloodTypeFromDb[db], v);
      }
    });

    test('BloodComponent', () {
      for (final v in BloodComponent.values) {
        final db = EnumMaps.bloodComponentToDb[v];
        expect(db, isNotNull, reason: 'no DB mapping for $v');
        expect(EnumMaps.bloodComponentFromDb[db], v);
      }
      // The exact bug that shipped once: lowercased 'plasma' is not a DB value.
      expect(EnumMaps.bloodComponentFromDb.containsKey('plasma'), isFalse);
      expect(EnumMaps.bloodComponentFromDb['PLASMA'], BloodComponent.plasma);
    });

    test('UnitStatus', () {
      for (final v in UnitStatus.values) {
        expect(EnumMaps.unitStatusFromDb[EnumMaps.unitStatusToDb[v]], v);
      }
    });

    test('AccountStatus', () {
      for (final v in AccountStatus.values) {
        expect(EnumMaps.accountStatusFromDb[EnumMaps.accountStatusToDb[v]], v);
      }
    });

    test('UserRole', () {
      for (final v in UserRole.values) {
        expect(EnumMaps.userRoleFromDb[EnumMaps.userRoleToDb[v]], v);
      }
    });

    test('RequestUrgency', () {
      for (final v in RequestUrgency.values) {
        expect(
          EnumMaps.requestUrgencyFromDb[EnumMaps.requestUrgencyToDb[v]],
          v,
        );
      }
    });

    test('RequestStatus', () {
      for (final v in RequestStatus.values) {
        expect(EnumMaps.requestStatusFromDb[EnumMaps.requestStatusToDb[v]], v);
      }
    });

    test('RequestSource', () {
      for (final v in RequestSource.values) {
        expect(EnumMaps.requestSourceFromDb[EnumMaps.requestSourceToDb[v]], v);
      }
    });

    test('ResponseStatus', () {
      for (final v in ResponseStatus.values) {
        expect(
          EnumMaps.responseStatusFromDb[EnumMaps.responseStatusToDb[v]],
          v,
        );
      }
    });

    test('ReportStatus', () {
      for (final v in ReportStatus.values) {
        expect(EnumMaps.reportStatusFromDb[EnumMaps.reportStatusToDb[v]], v);
      }
    });

    test('ModerationFlag', () {
      for (final v in ModerationFlag.values) {
        expect(
          EnumMaps.moderationFlagFromDb[EnumMaps.moderationFlagToDb[v]],
          v,
        );
      }
    });

    test('DonorApplicationStatus', () {
      for (final v in DonorApplicationStatus.values) {
        expect(
          EnumMaps.donorApplicationStatusFromDb[EnumMaps
              .donorApplicationStatusToDb[v]],
          v,
        );
      }
    });

    test('DriveApproval', () {
      for (final v in DriveApproval.values) {
        expect(EnumMaps.driveApprovalFromDb[EnumMaps.driveApprovalToDb[v]], v);
      }
    });

    test('ContentCategory', () {
      for (final v in ContentCategory.values) {
        expect(
          EnumMaps.contentCategoryFromDb[EnumMaps.contentCategoryToDb[v]],
          v,
        );
      }
    });

    test('ActivityKind', () {
      for (final v in ActivityKind.values) {
        expect(EnumMaps.activityKindFromDb[EnumMaps.activityKindToDb[v]], v);
      }
    });

    test('documentKind round-trips every RequestDocuments constant', () {
      for (final label in RequestDocuments.all) {
        final db = EnumMaps.documentKindToDb[label];
        expect(db, isNotNull, reason: 'no DB mapping for "$label"');
        expect(EnumMaps.documentKindFromDb[db], label);
      }
    });

    test('DB maps contain no Dart-style names', () {
      // A DB value that equals a Dart enum .name means someone used
      // .name.toUpperCase()/.toLowerCase() instead of an explicit table.
      for (final name in BloodType.values.map((v) => v.name)) {
        expect(EnumMaps.bloodTypeToDb.values.contains(name), isFalse);
      }
      for (final name in BloodComponent.values.map((v) => v.name)) {
        expect(EnumMaps.bloodComponentToDb.values.contains(name), isFalse);
      }
    });
  });
}
