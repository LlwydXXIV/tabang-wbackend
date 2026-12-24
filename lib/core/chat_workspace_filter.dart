import 'models.dart';

/// Separates staff/admin conversations from community support conversations.
enum ChatWorkspaceScope { all, community, staffAdmin }

/// Filters threads by the role of the other participant.
///
/// Group conversations are internal only when they are the dedicated
/// Staff & Admin room. Unknown direct-message participants are excluded from
/// both scoped workspaces so a failed directory lookup cannot mix audiences.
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
        // A community user sees only their own support room because the
        // server creates membership per reporter. Staff/admin see that same
        // room in their internal workspace.
        return true;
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
