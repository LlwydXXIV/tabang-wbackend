import 'package:flutter/material.dart';

import '../../core/models.dart';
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
  Widget build(BuildContext context) {
    final sections = <({String label, IconData icon})>[
      (label: 'Community', icon: Icons.forum_outlined),
      (label: 'Staff & Admin', icon: Icons.groups_outlined),
      if (_isAdmin) (label: 'Project reports', icon: Icons.inbox_outlined),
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
                'Community conversations, internal staff coordination, and admin-only project reports.',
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
                // Staff and admins can use the shared room and open private
                // direct conversations with other staff/admin accounts.
                allowNewConversation: true,
                staffRoomOnly: true,
                isActive: selected == 1,
              ),
              if (_isAdmin) ProjectReportsPage(currentUser: widget.user),
            ],
          ),
        ),
      ],
    );
  }
}
