import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/app_repo.dart';
import '../../core/chat_workspace_filter.dart';
import '../../core/models.dart';
import '../../core/repository.dart';
import '../../theme.dart';
import '../donor/chat_page.dart';
import '../shared/user_notifications_page.dart';
import 'project_reports_page.dart';

/// Staff/admin messaging workspace. FAQ support and system reports are
/// deliberately separate and available to different chapter roles.
class AdminMessagesPage extends StatefulWidget {
  const AdminMessagesPage({
    super.key,
    required this.user,
    this.initialThreadId,
    this.initialNotifications = false,
  });

  final AppUser user;
  final String? initialThreadId;
  final bool initialNotifications;

  @override
  State<AdminMessagesPage> createState() => _AdminMessagesPageState();
}

class _AdminMessagesPageState extends State<AdminMessagesPage> {
  int _section = 0;

  List<AdminMessageSection> get _sections =>
      adminMessageSectionsForRole(widget.user.role);

  String _sectionLabel(AdminMessageSection section) => switch (section) {
    AdminMessageSection.community => 'Community',
    AdminMessageSection.staffAdmin => 'Staff & Admin',
    AdminMessageSection.faqNeeds => 'FAQ & Needs',
    AdminMessageSection.systemReports => 'System Reports & Issues',
  };

  IconData _sectionIcon(AdminMessageSection section) => switch (section) {
    AdminMessageSection.community => Icons.forum_outlined,
    AdminMessageSection.staffAdmin => Icons.groups_outlined,
    AdminMessageSection.faqNeeds => Icons.support_agent_outlined,
    AdminMessageSection.systemReports => Icons.inbox_outlined,
  };

  Widget _buildSectionPane(AdminMessageSection section, bool isActive) {
    switch (section) {
      case AdminMessageSection.community:
        return ChatPage(
          key: const ValueKey('community-messages'),
          user: widget.user,
          allowNewConversation: true,
          initialThreadId: widget.initialThreadId,
          communityOnly: true,
          isActive: isActive,
        );
      case AdminMessageSection.staffAdmin:
        return ChatPage(
          key: const ValueKey('staff-admin-room'),
          user: widget.user,
          allowNewConversation: true,
          initialThreadId: widget.initialThreadId,
          staffRoomOnly: true,
          isActive: isActive,
        );
      case AdminMessageSection.faqNeeds:
        return ChatPage(
          key: const ValueKey('faq-needs-inbox'),
          user: widget.user,
          initialThreadId: widget.initialThreadId,
          faqNeedsOnly: true,
          isActive: isActive,
        );
      case AdminMessageSection.systemReports:
        return ProjectReportsPage(currentUser: widget.user);
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialNotifications) _section = _sections.length;
    unawaited(_resolveInitialThreadWorkspace());
  }

  Future<void> _resolveInitialThreadWorkspace() async {
    final threadId = widget.initialThreadId;
    if (threadId == null) return;

    final sections = _sections;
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
            destinationSection = sections.indexOf(AdminMessageSection.faqNeeds);
            if (destinationSection < 0) return;
          } else if (groupName == 'staff & admin') {
            destinationSection = sections.indexOf(AdminMessageSection.staffAdmin);
          }
        } else {
          final otherId = target.participantAId == widget.user.id
              ? target.participantBId
              : target.participantAId;
          final contacts = await backend.chatDirectory();
          for (final contact in contacts) {
            if (contact.id == otherId && contact.role.isAdminSide) {
              destinationSection = sections.indexOf(
                AdminMessageSection.staffAdmin,
              );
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
            destinationSection = sections.indexOf(AdminMessageSection.faqNeeds);
            if (destinationSection < 0) return;
          } else if (groupName == 'staff & admin') {
            destinationSection = sections.indexOf(AdminMessageSection.staffAdmin);
          }
        } else {
          final otherId = target.participantAId == widget.user.id
              ? target.participantBId
              : target.participantAId;
          if (TabangRepository.instance.userById(otherId)?.role.isAdminSide ==
              true) {
            destinationSection = sections.indexOf(
              AdminMessageSection.staffAdmin,
            );
          }
        }
      }

      if (destinationSection < 0) return;
      if (mounted && _section != destinationSection) {
        setState(() => _section = destinationSection);
      }
    } catch (error) {
      debugPrint('Could not determine the initial message workspace: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final sections = _sections;
    final selected = _section.clamp(0, sections.length).toInt();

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
                'Community chats, staff coordination, administrator reports, and your account notifications.',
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
                          avatar: Icon(_sectionIcon(sections[i]), size: 16),
                          label: Text(_sectionLabel(sections[i])),
                          selected: selected == i,
                          onSelected: (_) => setState(() => _section = i),
                        ),
                      ),
                    ChoiceChip(
                      avatar: const Icon(Icons.notifications_outlined, size: 16),
                      label: const Text('Notifications'),
                      selected: selected == sections.length,
                      onSelected: (_) => setState(() => _section = sections.length),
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
              for (var i = 0; i < sections.length; i++)
                _buildSectionPane(sections[i], selected == i),
              UserNotificationsPage(
                key: const ValueKey('staff-admin-notifications'),
                user: widget.user,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
