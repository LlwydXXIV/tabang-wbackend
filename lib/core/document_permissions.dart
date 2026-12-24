import 'models.dart';

/// Printing or saving member documents contains private donor/recipient data.
/// Only staff and system administrators may export these documents.
bool canPrintMemberDocuments(UserRole role) =>
    role == UserRole.staff || role == UserRole.admin;
