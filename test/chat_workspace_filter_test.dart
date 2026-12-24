import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/chat_workspace_filter.dart';
import 'package:tabang/core/models.dart';

ChatThread _directThread(String id, String otherUserId) => ChatThread(
  id: id,
  participantAId: 'current-user',
  participantAAlias: 'Current user',
  participantBId: otherUserId,
  participantBAlias: otherUserId,
  messages: const [],
);

ChatThread _groupThread(String id, String name) => ChatThread(
  id: id,
  participantAId: 'current-user',
  participantAAlias: 'Current user',
  participantBId: 'other-member',
  participantBAlias: 'Other member',
  messages: const [],
  groupName: name,
  memberIds: const ['current-user', 'other-member'],
);

void main() {
  group('filterChatThreadsForWorkspace', () {
    final threads = <ChatThread>[
      _directThread('community-dm', 'community-user'),
      _directThread('staff-dm', 'staff-user'),
      _directThread('admin-dm', 'admin-user'),
      _directThread('unknown-dm', 'missing-directory-entry'),
      _groupThread('staff-room', 'Staff & Admin'),
      _groupThread('faq-needs', 'FAQ & Needs'),
      _groupThread('other-group', 'Community group'),
    ];
    final roles = <String, UserRole>{
      'community-user': UserRole.donor,
      'staff-user': UserRole.staff,
      'admin-user': UserRole.admin,
    };

    test('community workspace excludes staff, admin, groups and unknowns', () {
      final result = filterChatThreadsForWorkspace(
        threads: threads,
        userId: 'current-user',
        scope: ChatWorkspaceScope.community,
        roleForUser: (id) => roles[id],
      );

      expect(result.map((thread) => thread.id), ['community-dm']);
    });

    test('community Messages include FAQ support but not staff direct chats', () {
      final result = filterChatThreadsForWorkspace(
        threads: threads,
        userId: 'current-user',
        scope: ChatWorkspaceScope.communitySupport,
        roleForUser: (id) => roles[id],
      );

      expect(
        result.map((thread) => thread.id).toSet(),
        {'community-dm', 'faq-needs'},
      );
    });

    test('staff workspace includes staff room and staff/admin direct chats', () {
      final result = filterChatThreadsForWorkspace(
        threads: threads,
        userId: 'current-user',
        scope: ChatWorkspaceScope.staffAdmin,
        roleForUser: (id) => roles[id],
      );

      expect(
        result.map((thread) => thread.id).toSet(),
        {'staff-dm', 'admin-dm', 'staff-room'},
      );
    });

    test('FAQ & Needs is isolated from internal staff conversations', () {
      final result = filterChatThreadsForWorkspace(
        threads: threads,
        userId: 'current-user',
        scope: ChatWorkspaceScope.faqNeeds,
        roleForUser: (id) => roles[id],
      );

      expect(result.map((thread) => thread.id), ['faq-needs']);
    });

    test('all scope leaves ordinary messaging unchanged', () {
      final result = filterChatThreadsForWorkspace(
        threads: threads,
        userId: 'current-user',
        scope: ChatWorkspaceScope.all,
        roleForUser: (_) => null,
      );

      expect(result, same(threads));
    });
  });
}
