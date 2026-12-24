import 'models.dart';

/// Separates staff/admin conversations from community support conversations.
enum ChatWorkspaceScope { all, community, communitySupport, staffAdmin }

/// Filters threads by the role of the other participant.
///
/// The Staff & Admin room and reporter-specific FAQ & Needs conversations
/// belong to the staff workspace. The FAQ & Needs reporter membership is
/// created server-side, so a community account's unscoped Messages page sees
/// only its own support conversation. Unknown direct-message participants are
/// excluded from scoped workspaces so a failed directory lookup cannot mix
/// audiences.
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
        // Community accounts use the unscoped Messages page and see only
        // their own support room. Staff/admin see support rooms in their
        // internal workspace, not in the Community conversation list.
        return scope == ChatWorkspaceScope.staffAdmin ||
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
        : !otherRole.isAdminSide;
  }).toList(growable: false);
}
