import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/app_repo.dart';
import '../../core/models.dart';
import '../../core/repository.dart';
import '../../theme.dart';
import '../donor/chat_page.dart';
import 'project_reports_page.dart';

/// Staff/admin messaging workspace.
///
/// Community conversations, internal staff coordination, and administrator-only
/// project feedback have separate views and separate authorization paths.
class AdminMessagesPage extends StatefulWidget {
  const AdminMessagesPage({
    super.key,
    required this.user,
    this.initialThreadId,
  });

  final AppUser user;
  final String? initialThreadId;

  @override
  State<AdminMessagesPage> createState() => _AdminMessagesPageState();
}

class _AdminMessagesPageState extends State<AdminMessagesPage> {
  int _section = 0;

  bool get _isAdmin => widget.user.role == UserRole.admin;

  @override
  void initState() {
    super.initState();
    unawaited(_resolveInitialThreadWorkspace());
  }

  Future<void> _resolveInitialThreadWorkspace() async {
    final threadId = widget.initialThreadId;
    if (threadId == null) return;

    try {
      var destinationSection = 0;
      if (AppRepository.isLive) {
        final backend = AppRepository.supabase;
        if (backend == null) return;

        final threads = await backend.threadsFor(widget.user.id);
        ChatThread? target;
        for (final thread in threads) {
          if (thread.id == threadId) {
            target = thread;
            break;
          }
        }
        if (target == null) return;

        if (target.isGroup) {
          final groupName = (target.groupName ?? '').trim().toLowerCase();
          if (groupName == 'faq & needs') {
            destinationSection = 2;
          } else if (groupName == 'staff & admin') {
            destinationSection = 1;
          }
        } else {
          final otherId = target.participantAId == widget.user.id
              ? target.participantBId
              : target.participantAId;
          final contacts = await backend.chatDirectory();
          for (final contact in contacts) {
            if (contact.id == otherId) {
              if (contact.role.isAdminSide) destinationSection = 1;
              break;
            }
          }
        }
      } else {
        final threads = TabangRepository.instance.threadsFor(widget.user.id);
        ChatThread? target;
        for (final thread in threads) {
          if (thread.id == threadId) {
            target = thread;
            break;
          }
        }
        if (target == null) return;

        if (target.isGroup) {
          final groupName = (target.groupName ?? '').trim().toLowerCase();
          if (groupName == 'faq & needs') {
            destinationSection = 2;
          } else if (groupName == 'staff & admin') {
            destinationSection = 1;
          }
        } else {
          final otherId = target.participantAId == widget.user.id
              ? target.participantBId
              : target.participantAId;
          final otherUser = TabangRepository.instance.userById(otherId);
          if (otherUser?.role.isAdminSide == true) destinationSection = 1;
        }
      }

      if (mounted && _section != destinationSection) {
        setState(() => _section = destinationSection);
      }
    } catch (error) {
      debugPrint('Could not determine the initial message workspace: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final sections = <({String label, IconData icon})>[
      (label: 'Community', icon: Icons.forum_outlined),
      (label: 'Staff & Admin', icon: Icons.groups_outlined),
      (label: 'FAQ & Needs', icon: Icons.support_agent_outlined),
      if (_isAdmin)
        (label: 'System Reports & Issues', icon: Icons.inbox_outlined),
    ];
    final selected = _section.clamp(0, sections.length - 1).toInt();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            TabangSpace.lg,
            TabangSpace.md,
            TabangSpace.lg,
            TabangSpace.sm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Messages',
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.35,
                  color: context.textColor,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Community chats, staff coordination, private FAQ support, and administrator reports.',
                style: TextStyle(fontSize: 12.5, color: context.textMuted),
              ),
              const SizedBox(height: TabangSpace.md),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < sections.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(right: TabangSpace.sm),
                        child: ChoiceChip(
                          avatar: Icon(sections[i].icon, size: 16),
                          label: Text(sections[i].label),
                          selected: selected == i,
                          onSelected: (_) => setState(() => _section = i),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: IndexedStack(
            index: selected,
            children: [
              ChatPage(
                key: const ValueKey('community-messages'),
                user: widget.user,
                allowNewConversation: true,
                initialThreadId: widget.initialThreadId,
                communityOnly: true,
                isActive: selected == 0,
              ),
              ChatPage(
                key: const ValueKey('staff-admin-room'),
                user: widget.user,
                // Internal staff coordination is separate from reporter
                // support conversations.
                allowNewConversation: true,
                initialThreadId: widget.initialThreadId,
                staffRoomOnly: true,
                isActive: selected == 1,
              ),
              ChatPage(
                key: const ValueKey('faq-needs-inbox'),
                user: widget.user,
                initialThreadId: widget.initialThreadId,
                faqNeedsOnly: true,
                isActive: selected == 2,
              ),
              if (_isAdmin) ProjectReportsPage(currentUser: widget.user),
            ],
          ),
        ),
      ],
    );
  }
}
