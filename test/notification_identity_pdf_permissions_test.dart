import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tabang/core/document_permissions.dart';
import 'package:tabang/core/models.dart';
import 'package:tabang/widgets/common.dart';

AppUser _user({bool showUsername = false, String? publicDisplayName}) {
  return AppUser(
    id: 'member-1234567890',
    firstName: 'Jordan',
    lastName: 'Santos',
    alias: 'jordan.santos',
    publicHandle: 'user#A1B2C3D4E5F6',
    publicDisplayName: publicDisplayName,
    showRealName: showUsername,
    email: 'jordan@example.test',
    phone: '',
    barangay: 'Zone 1',
    role: UserRole.recipient,
    registeredOn: DateTime(2026, 1, 1),
  );
}

void main() {
  group('public username visibility', () {
    test('a private username keeps the stable public identifier', () {
      expect(_user().mapHandle, 'user#A1B2C3D4E5F6');
    });

    test('explicit opt-in displays the chosen username, not legal name', () {
      expect(_user(showUsername: true).mapHandle, 'jordan.santos');
    });

    test('the public projection label is used when supplied', () {
      expect(
        _user(
          publicDisplayName: 'jordan.santos',
        ).mapHandle,
        'jordan.santos',
      );
    });
  });

  group('notification classification', () {
    AppNotification notification(String kind) => AppNotification(
      id: 'notification-$kind',
      kind: kind,
      title: 'Test notification',
      body: 'Test body',
      createdAt: DateTime(2026, 12, 24),
    );

    test('warnings, decisions, applications and requests are important', () {
      for (final kind in [
        'warning',
        'system',
        'application',
        'request',
        'response',
      ]) {
        expect(notification(kind).isImportant, isTrue, reason: kind);
      }
    });

    test('messages and blood drives are general notifications', () {
      for (final kind in ['message', 'drive', 'other']) {
        expect(notification(kind).isImportant, isFalse, reason: kind);
      }
    });

    test('marking an item read keeps its original notification data', () {
      final original = notification('message');
      final readAt = DateTime(2026, 12, 24, 12);
      final read = original.copyWith(readAt: readAt);
      expect(read.isRead, isTrue);
      expect(read.id, original.id);
      expect(read.title, original.title);
      expect(read.body, original.body);
      expect(read.createdAt, original.createdAt);
    });
  });

  group('private member document export permissions', () {
    test('only staff and admins can print member records', () {
      expect(canPrintMemberDocuments(UserRole.staff), isTrue);
      expect(canPrintMemberDocuments(UserRole.admin), isTrue);
      expect(canPrintMemberDocuments(UserRole.user), isFalse);
      expect(canPrintMemberDocuments(UserRole.donor), isFalse);
      expect(canPrintMemberDocuments(UserRole.recipient), isFalse);
    });
  });

  test('all branded snackbars default to ten seconds', () {
    const snackbar = TabangSnackBar(content: Text('Visible notification'));
    expect(snackbar.duration, const Duration(seconds: 10));
  });
}
