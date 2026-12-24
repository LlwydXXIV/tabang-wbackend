import 'models.dart';

/// Separates staff/admin conversations from community support conversations.
enum ChatWorkspaceScope { all, community, communitySupport, staffAdmin, faqNeeds }

/// Filters threads by the role of the other participant.
///
/// The Staff & Admin room belongs only to the staff workspace. Reporter-
/// specific FAQ & Needs conversations are visible to active staff and to the
/// reporting community account. The database controls membership, so a user
/// can see only their own private support thread. Unknown direct-message
/// participants are excluded from scoped workspaces so a failed directory
/// lookup cannot mix audiences.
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
        // Each reporter has a private group. Community accounts see only their
        // own support thread in Community; staff/admin review them in a
        // dedicated FAQ & Needs workspace, not in internal staff chat.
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
