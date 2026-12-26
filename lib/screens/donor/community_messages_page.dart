import 'package:material_ui/material_ui.dart';
import '../../core/models.dart';
import '../../theme.dart';
import '../shared/user_notifications_page.dart';
import 'chat_page.dart';

/// Community Messages keeps conversations and the account notification inbox
/// inside the same destination.
class CommunityMessagesPage extends StatefulWidget {
  const CommunityMessagesPage({
    super.key,
    required this.user,
    this.initialThreadId,
    this.initialSection = 0,
  });
  final AppUser user;
  final String? initialThreadId;
  final int initialSection;
  @override
  State<CommunityMessagesPage> createState() => _CommunityMessagesPageState();
}

class _CommunityMessagesPageState extends State<CommunityMessagesPage> {
  late int _section = widget.initialSection.clamp(0, 1);

  @override
  Widget build(BuildContext context) {
    final selected = _section;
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
              const SizedBox(height: TabangSpace.sm),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    ChoiceChip(
                      avatar: const Icon(Icons.chat_bubble_outline, size: 16),
                      label: const Text('Chats'),
                      selected: selected == 0,
                      onSelected: (_) => setState(() => _section = 0),
                    ),
                    const SizedBox(width: TabangSpace.sm),
                    ChoiceChip(
                      avatar: const Icon(Icons.notifications_outlined, size: 16),
                      label: const Text('Notifications'),
                      selected: selected == 1,
                      onSelected: (_) => setState(() => _section = 1),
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
                key: const ValueKey('community-chat-list'),
                user: widget.user,
                allowNewConversation: true,
                initialThreadId: widget.initialThreadId,
                communitySupport: true,
                isActive: selected == 0,
              ),
              UserNotificationsPage(
                key: const ValueKey('community-notifications'),
                user: widget.user,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
