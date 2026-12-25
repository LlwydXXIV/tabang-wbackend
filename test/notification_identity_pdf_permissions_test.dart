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

  group('donor registration document export requirements', () {
    final submittedAt = DateTime(2026, 12, 24);
    final applicant = AppUser(
      id: 'donor-123',
      firstName: 'Jordan',
      lastName: 'Santos',
      alias: 'jordan.santos',
      email: 'jordan@example.test',
      phone: '09171234567',
      barangay: 'Zone 1',
      role: UserRole.donor,
      bloodType: BloodType.oPos,
      birthDate: DateTime(1995, 1, 1),
      weightKg: 60,
      registeredOn: DateTime(2026, 1, 1),
    );

    DonorApplication application({String? cardNumber}) => DonorApplication(
      id: 'application-123',
      userId: applicant.id,
      submittedAt: submittedAt,
      status: DonorApplicationStatus.pending,
      hasExistingCard: true,
      cardNumber: cardNumber,
    );

    DonorRegistrationDocument document(
      String kind, {
      String? userId,
    }) {
      final ownerId = userId ?? applicant.id;
      return DonorRegistrationDocument(
        id: 'document-$kind',
        userId: ownerId,
        kind: kind,
        fileName: '$kind.pdf',
        storagePath: '$ownerId/$kind.pdf',
        mimeType: 'application/pdf',
        sizeBytes: 1024,
        uploadedBy: ownerId,
        createdAt: submittedAt,
        updatedAt: submittedAt,
      );
    }

    test('unknown blood type is not a blocker because chapter screening determines it', () {
      final applicantWithoutKnownType = AppUser(
        id: 'donor-unknown-type',
        firstName: 'Jordan',
        lastName: 'Santos',
        alias: 'jordan.santos',
        email: 'jordan@example.test',
        phone: '09171234567',
        barangay: 'Zone 1',
        role: UserRole.donor,
        birthDate: DateTime(1995, 1, 1),
        weightKg: 60,
        registeredOn: DateTime(2026, 1, 1),
      );
      final noExistingCard = DonorApplication(
        id: 'application-no-card',
        userId: applicantWithoutKnownType.id,
        submittedAt: submittedAt,
        status: DonorApplicationStatus.pending,
        hasExistingCard: false,
      );
      final documents = [
        document('government_id', userId: applicantWithoutKnownType.id),
      ];

      expect(
        missingDonorApplicationInformation(
          applicantWithoutKnownType,
          noExistingCard,
          documents: documents,
        ),
        isEmpty,
      );
    });

    test('an existing-card application needs its number and both identity files', () {
      final missing = missingDonorApplicationInformation(
        applicant,
        application(),
      );
      expect(missing, contains('Donor card number'));
      expect(missing, contains('Government or school ID document'));
      expect(missing, contains('PRC donor card document'));
    });

    test('export requires both identity files and the card number', () {
      final documents = [
        document('government_id'),
        document('prc_donor_card'),
      ];
      final completeApplication = application(cardNumber: 'PRC-12345');

      expect(
        missingDonorApplicationInformation(
          applicant,
          completeApplication,
          documents: documents,
        ),
        isEmpty,
      );
      expect(
        canExportDonorApplicationPdf(
          UserRole.staff,
          applicant,
          completeApplication,
          documents: documents,
        ),
        isTrue,
      );
      expect(
        canExportDonorApplicationPdf(
          UserRole.recipient,
          applicant,
          completeApplication,
          documents: documents,
        ),
        isFalse,
      );
    });
  });

  test('all branded snackbars default to ten seconds', () {
    const snackbar = TabangSnackBar(content: Text('Visible notification'));
    expect(snackbar.duration, const Duration(seconds: 10));
  });
}
