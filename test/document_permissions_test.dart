import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/document_permissions.dart';
import 'package:tabang/core/models.dart';

void main() {
  group('member document print permissions', () {
    AppUser member({
      String firstName = 'Jordan',
      String lastName = 'Santos',
      String alias = 'jordan.santos',
      String email = 'jordan@example.test',
      String phone = '09171234567',
      String barangay = 'Zone 1',
      UserRole role = UserRole.recipient,
      BloodType? bloodType,
    }) => AppUser(
      id: 'member-123',
      firstName: firstName,
      lastName: lastName,
      alias: alias,
      email: email,
      phone: phone,
      barangay: barangay,
      role: role,
      registeredOn: DateTime(2026, 1, 1),
      bloodType: bloodType,
    );
    test('staff and administrators can print donor/recipient documents', () {
      expect(canPrintMemberDocuments(UserRole.staff), isTrue);
      expect(canPrintMemberDocuments(UserRole.admin), isTrue);
    });

    test('a complete member profile can be exported by staff and admins', () {
      final user = member();
      expect(
        canExportMemberProfileDocument(UserRole.staff, user),
        isTrue,
      );
      expect(
        canExportMemberProfileDocument(UserRole.admin, user),
        isTrue,
      );
      expect(
        canExportMemberProfileDocument(UserRole.user, user),
        isFalse,
      );
    });

    test('missing profile details keep the profile preview-only', () {
      final user = member(phone: '', barangay: '');
      expect(
        missingMemberProfileInformation(user),
        containsAll(['Contact number', 'Barangay']),
      );
      expect(
        canExportMemberProfileDocument(UserRole.staff, user),
        isFalse,
      );
    });

    test('a donor profile needs its blood type before export', () {
      final user = member(role: UserRole.donor);
      expect(
        missingMemberProfileInformation(user),
        contains('Blood type'),
      );
      expect(
        canExportMemberProfileDocument(UserRole.admin, user),
        isFalse,
      );
    });

    test('community users, donors and recipients cannot print documents', () {
      expect(canPrintMemberDocuments(UserRole.user), isFalse);
      expect(canPrintMemberDocuments(UserRole.donor), isFalse);
      expect(canPrintMemberDocuments(UserRole.recipient), isFalse);
    });
  });

  group('donor application document completeness', () {
    AppUser applicant({
      String phone = '09171234567',
    }) => AppUser(
      id: 'applicant-1',
      firstName: 'Jordan',
      lastName: 'Santos',
      alias: 'jordan.santos',
      email: 'jordan@example.test',
      phone: phone,
      barangay: 'Zone 1',
      role: UserRole.recipient,
      registeredOn: DateTime(2026, 1, 1),
      bloodType: BloodType.values.first,
      birthDate: DateTime(2000, 1, 1),
      weightKg: 60,
    );

    DonorApplication application({
      bool hasExistingCard = false,
      String? cardNumber,
    }) => DonorApplication(
      id: 'application-1',
      userId: 'applicant-1',
      submittedAt: DateTime(2026, 1, 2),
      status: DonorApplicationStatus.pending,
      hasExistingCard: hasExistingCard,
      cardNumber: cardNumber,
    );

    test('a complete form still needs its required identity attachment', () {
      final user = applicant();
      final form = application();
      expect(
        missingDonorApplicationInformation(user, form),
        contains('Government or school ID document'),
      );
      expect(
        canExportDonorApplicationPdf(UserRole.staff, user, form),
        isFalse,
      );
      final identity = DonorRegistrationDocument(
        id: 'document-1',
        userId: user.id,
        kind: 'government_id',
        fileName: 'identity.pdf',
        storagePath: '${user.id}/government_id/identity.pdf',
        mimeType: 'application/pdf',
        sizeBytes: 1200,
        uploadedBy: user.id,
        createdAt: DateTime(2026, 1, 2),
        updatedAt: DateTime(2026, 1, 2),
      );
      expect(
        canExportDonorApplicationPdf(
          UserRole.staff,
          user,
          form,
          documents: [identity],
        ),
        isTrue,
      );
    });

    test('missing contact information keeps the form preview-only', () {
      final user = applicant(phone: '');
      final form = application();
      expect(
        missingDonorApplicationInformation(user, form),
        contains('Contact number'),
      );
      expect(
        canExportDonorApplicationPdf(UserRole.admin, user, form),
        isFalse,
      );
    });

    test('an existing card requires a card number before export', () {
      final user = applicant();
      final form = application(hasExistingCard: true);
      expect(
        missingDonorApplicationInformation(user, form),
        contains('Donor card number'),
      );
      expect(
        canExportDonorApplicationPdf(UserRole.staff, user, form),
        isFalse,
      );
    });
  });
}
