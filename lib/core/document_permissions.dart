import 'models.dart';
import 'pdf_export.dart';

/// Printing or saving member documents contains private donor/recipient data.
/// Only staff and system administrators may export these documents.
bool canPrintMemberDocuments(UserRole role) =>
    role == UserRole.staff || role == UserRole.admin;

/// Required details shown on the member-profile PDF must all be present.
List<String> missingMemberProfileInformation(AppUser user) =>
    missingRequiredTabangPdfFields(memberProfilePdfFields(user));

bool canExportMemberProfileDocument(UserRole actorRole, AppUser member) =>
    canPrintMemberDocuments(actorRole) &&
    missingMemberProfileInformation(member).isEmpty;

/// Donor registration verification forms are exportable only when the
/// applicant data printed on the form is complete. Staff-only sign-off fields
/// remain intentionally blank for in-person review.
List<String> missingDonorApplicationInformation(
  AppUser? applicant,
  DonorApplication application, {
  List<DonorRegistrationDocument> documents = const [],
}) {
  if (applicant == null) return const ['Applicant profile'];

  return [
    if (applicant.firstName.trim().isEmpty ||
        applicant.lastName.trim().isEmpty)
      'Applicant name',
    if (applicant.alias.trim().isEmpty) 'Account nickname',
    if (applicant.email.trim().isEmpty) 'Email',
    if (applicant.phone.trim().isEmpty) 'Contact number',
    if (applicant.barangay.trim().isEmpty) 'Barangay',
    if (applicant.bloodType == null) 'Blood type',
    if (applicant.birthDate == null) 'Date of birth',
    if (applicant.weightKg == null) 'Weight (kg)',
    if (application.hasExistingCard &&
        (application.cardNumber?.trim().isEmpty ?? true))
      'Donor card number',
    if (!documents.any((document) =>
        document.kind == 'government_id' && document.hasPreview))
      'Government or school ID document',
    if (application.hasExistingCard &&
        !documents.any((document) =>
            document.kind == 'prc_donor_card' && document.hasPreview))
      'PRC donor card document',
  ];
}

bool canExportDonorApplicationPdf(
  UserRole actorRole,
  AppUser? applicant,
  DonorApplication application, {
  List<DonorRegistrationDocument> documents = const [],
}) =>
    canPrintMemberDocuments(actorRole) &&
    missingDonorApplicationInformation(
      applicant,
      application,
      documents: documents,
    ).isEmpty;
