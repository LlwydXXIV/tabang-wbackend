import 'package:material_ui/material_ui.dart';
import '../../core/models.dart';
import '../../theme.dart';
import '../shared/user_notifications_page.dart';
import 'chat_page.dart';

/// Community Messages keeps conversations and the account notification inbox
/// inside the same destination.
class CommunityMessagesPage extends StatefulWidget {
  const CommunityMessagesPage({super.key, required this.user, this.initialThreadId});
  final AppUser user;
  final String? initialThreadId;
  @override
  State<CommunityMessagesPage> createState() => _CommunityMessagesPageState();
}

class _CommunityMessagesPageState extends State<CommunityMessagesPage> {
  int _section = 0;

  @override
  Widget build(BuildContext context) {
    final selected = _section;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(TabangSpace.lg, TabangSpace.md, TabangSpace.lg, TabangSpace.sm),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Messages',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: -0.35, color: context.textColor),
                ),
              ),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, label: Text('Chats')),
                  ButtonSegment(value: 1, label: Text('Notifications'), icon: Icon(Icons.notifications_outlined, size: 16)),
                ],
                selected: {selected},
                showSelectedIcon: false,
                onSelectionChanged: (selection) => setState(() => _section = selection.first),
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
