import 'models.dart';

/// Separates staff/admin conversations from community support conversations.
enum ChatWorkspaceScope { all, community, communitySupport, staffAdmin, faqNeeds }

/// Messages workspaces available to each chapter role.
enum AdminMessageSection { community, staffAdmin, faqNeeds, systemReports }

List<AdminMessageSection> adminMessageSectionsForRole(UserRole role) {
  return switch (role) {
    UserRole.staff => const [
      AdminMessageSection.community,
      AdminMessageSection.staffAdmin,
      AdminMessageSection.faqNeeds,
    ],
    UserRole.admin => const [
      AdminMessageSection.community,
      AdminMessageSection.staffAdmin,
      AdminMessageSection.systemReports,
    ],
    _ => const [AdminMessageSection.community],
  };
}

/// Community members and staff can report platform issues to admins.
/// Administrators review these submissions in their private report inbox.
bool canSubmitAdminSystemReport(UserRole role) => switch (role) {
  UserRole.user || UserRole.donor || UserRole.recipient || UserRole.staff => true,
  UserRole.admin => false,
};

/// Only active chapter staff may submit system/platform reports from About & Help.
bool canSubmitSystemIssueReport(UserRole role) => role == UserRole.staff;

/// Community accounts use About & Help → Contact staff for chapter assistance.
bool canContactChapterStaff(UserRole role) =>
    role == UserRole.user ||
    role == UserRole.donor ||
    role == UserRole.recipient;

/// Filters threads by the role of the other participant.
///
/// FAQ & Needs groups are reporter-specific. Community accounts see only their
/// own support thread through their membership; staff review support in their
/// dedicated inbox. The database independently enforces the same boundary.
List<ChatThread> filterChatThreadsForWorkspace({
  required List<ChatThread> threads,
  required String userId,
  required ChatWorkspaceScope scope,
  required UserRole? Function(String userId) roleForUser,
}) {
  if (scope == ChatWorkspaceScope.all) return threads;

  return threads.where((thread) {
    if (thread.isGroup) {
      final name = (thread.groupName ?? '').trim().toLowerCase();
      if (name == 'faq & needs') {
        return scope == ChatWorkspaceScope.faqNeeds ||
            scope == ChatWorkspaceScope.communitySupport;
      }
      return scope == ChatWorkspaceScope.staffAdmin && name == 'staff & admin';
    }

    final otherId = thread.participantAId == userId
        ? thread.participantBId
        : thread.participantAId;
    final otherRole = roleForUser(otherId);
    if (otherRole == null) return false;

    return scope == ChatWorkspaceScope.staffAdmin
        ? otherRole.isAdminSide
        : scope == ChatWorkspaceScope.faqNeeds
        ? false
        : !otherRole.isAdminSide;
  }).toList(growable: false);
}
