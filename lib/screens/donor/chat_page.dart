import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/app_repo.dart';
import '../../core/chat_workspace_filter.dart';
import '../../core/models.dart';
import '../../core/offline_sync_service.dart';
import '../../core/repository.dart';
import '../../theme.dart';
import '../../widgets/admin_system_issue_report_dialog.dart';
import '../../widgets/chapter_identity.dart';
import '../../widgets/common.dart';
import '../../widgets/illustrations.dart';
import '../../widgets/layout.dart';
import '../../widgets/offline_status_banner.dart';
import '../../widgets/photo.dart';
import '../../widgets/user_record_dialog.dart';

/// How the conversation list is ordered. Both modes sort the chapter thread
/// alongside people; it is an organization, not an exception to the list.
enum _ThreadSort { recent, alpha }

/// Messaging between registered TABANG accounts.
///
/// Live conversations are loaded from Supabase. The in-memory demo profiles
/// are deliberately not exposed in this tab. The double-blind rule from p.34
/// of the
/// paper is enforced bilaterally for private contact details: one participant
/// requests a reveal, the other must accept. Public-name visibility follows the
/// separate preference in Settings. Reports appear
/// in the staff moderation queue, and a 48-hour re-block cooldown matches the
/// Help FAQ.
class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.user,
    this.allowNewConversation = false,
    this.initialThreadId,
    this.communityOnly = false,
    this.staffRoomOnly = false,
    this.faqNeedsOnly = false,
    this.isActive = true,
    this.communitySupport = false,
  }) : assert(
         !(communityOnly && staffRoomOnly) &&
             !(communityOnly && faqNeedsOnly) &&
             !(staffRoomOnly && faqNeedsOnly),
       );

  final AppUser user;

  /// Allows the signed-in account to start a direct conversation with another
  /// registered Supabase profile.
  final bool allowNewConversation;

  /// Deep-link straight into a conversation (for example from a staff user
  /// record).
  final String? initialThreadId;

  /// Show only direct/chapter conversations in the staff shell's community
  /// channel. Group rooms are kept out of the community list.
  final bool communityOnly;

  /// Show the authenticated staff/admin group room and internal direct chats.
  final bool staffRoomOnly;

  /// Staff-only view of reporter-specific FAQ & Needs threads.
  final bool faqNeedsOnly;

  /// Hidden IndexedStack panes stay mounted but must not consume read receipts.
  final bool isActive;

  /// Keeps the reporter's own FAQ & Needs support thread visible in Messages.
  /// The adjacent report action sends system issues to administrators.
  final bool communitySupport;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final TabangRepository _repo = TabangRepository.instance;
  final TextEditingController _composer = TextEditingController();
  final TextEditingController _search = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final TextEditingController _liveComposer = TextEditingController();

  List<ChatThread> _liveThreads = const [];
  Map<String, ChatContact> _liveContactsById = const {};
  bool _liveContactsLoaded = false;
  bool _liveThreadsLoaded = false;
  bool _liveLoading = false;
  String? _liveError;
  bool _liveSending = false;
  Future<void> Function()? _detachLiveThreads;
  Future<void> Function()? _detachLiveMemberships;
  String _realtimeThreadIdsKey = '';
  bool _liveThreadLoadInFlight = false;
  bool _liveThreadReloadQueued = false;
  String? _queuedLiveThreadId;

  String? _selectedThreadId;
  String _query = '';
  _ThreadSort _sort = _ThreadSort.recent;

  /// Staff/admin option in one-to-one threads with community users: post as
  /// the official chapter identity (default) instead of the personal alias.
  /// Ignored in staff-to-staff threads, where both sides always see each
  /// other's account and role.
  bool _sendAsChapter = true;

  /// Guards against stacking post-frame read receipts while a rebuild is
  /// already on its way.
  String? _pendingReadThreadId;

  @override
  void initState() {
    super.initState();
    _selectedThreadId = widget.initialThreadId;
    OfflineSyncService.instance.addListener(_onOfflineStateChanged);
    if (AppRepository.isLive) {
      _watchLiveMemberships();
      unawaited(_loadLiveThreads());
    }
  }

  void _watchLiveMemberships() {
    final backend = AppRepository.supabase;
    // Live-mode test doubles and partially initialized sessions can expose a
    // repository before its underlying Supabase client is ready. Membership
    // Realtime is optional; thread loading remains available without it.
    if (backend == null || backend.client == null) return;
    final previous = _detachLiveMemberships;
    _detachLiveMemberships = null;
    if (previous != null) unawaited(previous());
    try {
      _detachLiveMemberships = backend.listenToUserChatMemberships(
        userId: widget.user.id,
        channelKey: 'chat-page:${widget.user.id}:${identityHashCode(this)}',
        onChange: _queueMembershipRefresh,
      );
    } catch (error) {
      debugPrint('Could not subscribe to chat membership updates: $error');
    }
  }

  void _queueMembershipRefresh() {
    if (!mounted) return;
    if (_liveThreadLoadInFlight) {
      _liveThreadReloadQueued = true;
      return;
    }
    unawaited(_loadLiveThreads());
  }

  void _onOfflineStateChanged() {
    if (!mounted) return;
    final offline = OfflineSyncService.instance;
    if (offline.hasCheckedConnection && !offline.isOnline) {
      setState(() {
        // Never keep a last-known server snapshot visible while disconnected.
        _liveThreads = const [];
        _liveContactsById = const {};
        _liveContactsLoaded = false;
        _liveLoading = false;
        _liveError = 'Connect to the internet to reload conversations.';
      });
      _watchLiveThreads();
    } else if (offline.isOnline) {
      if (_liveThreads.isEmpty || _liveError != null) {
        unawaited(_loadLiveThreads());
      } else {
        setState(() {});
      }
    } else {
      setState(() {});
    }
  }

  void _watchLiveThreads() {
    if (!AppRepository.isLive) return;
    final threadIds = _liveThreads.map((thread) => thread.id).toSet();
    final key = threadIds.toList()..sort();
    final keyValue = key.join('|');
    if (_realtimeThreadIdsKey == keyValue) return;
    _realtimeThreadIdsKey = keyValue;

    final previous = _detachLiveThreads;
    _detachLiveThreads = null;
    if (previous != null) unawaited(previous());
    if (threadIds.isEmpty) return;

    final scope = widget.staffRoomOnly
        ? 'staff-admin'
        : widget.faqNeedsOnly
        ? 'faq-needs'
        : widget.communityOnly
        ? 'community'
        : widget.communitySupport
        ? 'community-support'
        : 'all';
    try {
      _detachLiveThreads = AppRepository.supabase?.listenToChatThreads(
        threadIds: threadIds,
        channelKey: '${widget.user.id}:$scope:${identityHashCode(this)}',
        onChange: _refreshLiveThread,
      );
    } catch (error) {
      debugPrint('Could not subscribe to chat updates: $error');
    }
  }

  Future<void> _refreshLiveThreadSnapshot(String threadId) async {
    if (!mounted || !_liveThreads.any((thread) => thread.id == threadId)) {
      return;
    }
    final backend = AppRepository.supabase;
    if (backend == null) return;

    final refreshed = await backend.threadFor(threadId);
    if (!mounted) return;
    setState(() {
      final index = _liveThreads.indexWhere(
        (thread) => thread.id == threadId,
      );
      if (index < 0) return;
      if (refreshed == null) {
        _liveThreads = _liveThreads
            .where((thread) => thread.id != threadId)
            .toList(growable: false);
        if (_selectedThreadId == threadId) _selectedThreadId = null;
      } else {
        final updated = List<ChatThread>.of(_liveThreads);
        updated[index] = refreshed;
        _liveThreads = updated;
      }
    });
    _watchLiveThreads();
  }

  void _refreshLiveThread(String threadId) {
    if (!mounted || !_liveThreads.any((thread) => thread.id == threadId)) {
      return;
    }
    unawaited(() async {
      try {
        await _refreshLiveThreadSnapshot(threadId);
        if (!mounted || !widget.isActive || _selectedThreadId != threadId) {
          return;
        }
        final thread = _liveThread(threadId);
        if (thread != null) await _markLiveThreadRead(thread);
      } catch (error) {
        debugPrint('Could not refresh conversation $threadId: $error');
      }
    }());
  }

  @override
  void didUpdateWidget(ChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialThreadId != oldWidget.initialThreadId &&
        widget.initialThreadId != null) {
      _selectedThreadId = widget.initialThreadId;
      if (AppRepository.isLive) {
        unawaited(_loadLiveThreads(selectThreadId: widget.initialThreadId));
      }
    }
    if (!oldWidget.isActive && widget.isActive && AppRepository.isLive) {
      final thread = _liveThread(_selectedThreadId);
      if (thread != null) unawaited(_markLiveThreadRead(thread));
    }
  }

  @override
  void dispose() {
    _composer.dispose();
    _search.dispose();
    _scroll.dispose();
    _liveComposer.dispose();
    OfflineSyncService.instance.removeListener(_onOfflineStateChanged);
    final detach = _detachLiveThreads;
    _detachLiveThreads = null;
    if (detach != null) unawaited(detach());
    final detachMemberships = _detachLiveMemberships;
    _detachLiveMemberships = null;
    if (detachMemberships != null) unawaited(detachMemberships());
    super.dispose();
  }

  ChatThread? _liveThread(String? id) {
    if (id == null) return null;
    for (final thread in _liveThreads) {
      if (thread.id == id) return thread;
    }
    return null;
  }

  Future<void> _loadLiveThreads({String? selectThreadId}) async {
    final live = AppRepository.supabase;
    if (live == null) return;
    final offline = OfflineSyncService.instance;
    if (offline.hasCheckedConnection && !offline.isOnline) return;

    if (_liveThreadLoadInFlight) {
      _liveThreadReloadQueued = true;
      if (selectThreadId != null) _queuedLiveThreadId = selectThreadId;
      return;
    }
    _liveThreadLoadInFlight = true;
    if (mounted) {
      setState(() {
        _liveLoading = !_liveThreadsLoaded;
        _liveError = null;
      });
    }
    try {
      // Ensure the private room and its current membership before reading the
      // signed-in account's thread memberships.
      if (widget.staffRoomOnly) {
        await live.staffRoom();
      }
      final loaded = await live.threadsFor(widget.user.id);

      Map<String, ChatContact>? contactsById;
      if (!_liveContactsLoaded) {
        try {
          final contacts = await live.chatDirectory();
          contactsById = {for (final contact in contacts) contact.id: contact};
        } catch (_) {
          // Keep the shared staff room usable if the optional directory fails.
        }
      }
      final directory = contactsById ?? _liveContactsById;
      final scope = widget.staffRoomOnly
          ? ChatWorkspaceScope.staffAdmin
          : widget.faqNeedsOnly
          ? ChatWorkspaceScope.faqNeeds
          : widget.communityOnly
          ? ChatWorkspaceScope.community
          : widget.communitySupport
          ? ChatWorkspaceScope.communitySupport
          : ChatWorkspaceScope.all;
      final threads = filterChatThreadsForWorkspace(
        threads: loaded,
        userId: widget.user.id,
        scope: scope,
        roleForUser: (userId) => directory[userId]?.role,
      );
      if (!mounted) return;
      setState(() {
        if (contactsById != null) {
          _liveContactsById = contactsById;
          _liveContactsLoaded = true;
        }
        _liveThreads = threads;
        _liveThreadsLoaded = true;
        _liveLoading = false;
        if (selectThreadId != null) _selectedThreadId = selectThreadId;
        if (widget.staffRoomOnly &&
            _selectedThreadId == null &&
            threads.isNotEmpty) {
          _selectedThreadId = threads.first.id;
        }
        if (_selectedThreadId != null &&
            !threads.any((t) => t.id == _selectedThreadId)) {
          _selectedThreadId = null;
        }
      });
      _watchLiveThreads();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        // Preserve the last successfully loaded conversations when a
        // background refresh or Realtime update fails.
        _liveLoading = false;
        _liveError = 'Could not refresh conversations. Your last loaded messages are still available. Check your connection and retry.';
      });
      _watchLiveThreads();
      unawaited(OfflineSyncService.instance.checkNow());
    } finally {
      _liveThreadLoadInFlight = false;
      if (mounted && _liveThreadReloadQueued) {
        _liveThreadReloadQueued = false;
        final queuedThreadId = _queuedLiveThreadId;
        _queuedLiveThreadId = null;
        unawaited(_loadLiveThreads(selectThreadId: queuedThreadId));
      }
    }
  }

  ChatContact? _liveContactForThread(ChatThread thread) {
    if (thread.isGroup) return null;
    final otherId = thread.participantAId == widget.user.id
        ? thread.participantBId
        : thread.participantAId;
    return _liveContactsById[otherId];
  }

  Widget _liveThreadAvatar(ChatThread thread, {double size = 40}) {
    if (thread.isGroup) {
      return CircleAvatar(
        radius: size / 2,
        child: const Icon(Icons.groups_outlined),
      );
    }
    final contact = _liveContactForThread(thread);
    final alias = contact?.alias.isNotEmpty == true
        ? contact!.alias
        : 'TABANG member';
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: TabangPhoto(
          contact?.photoAsset,
          semanticLabel: '$alias profile photo',
          creditLabel: alias,
          fallbackIcon: Icons.person_outline,
          fallbackIconSize: size * 0.5,
        ),
      ),
    );
  }

  Future<void> _sendLiveMessage() async {
    final live = AppRepository.supabase;
    final threadId = _selectedThreadId;
    final message = _liveComposer.text.trim();
    if (live == null || threadId == null || message.isEmpty || _liveSending) {
      return;
    }
    setState(() => _liveSending = true);
    try {
      // The dashboard can render from its cached profile before the
      // asynchronous auth listener finishes starting offline sync. Reconcile
      // the service against the authenticated page user before sending.
      final offline = OfflineSyncService.instance;
      await offline.start(userId: widget.user.id, repository: live);
      final queued = await offline.sendChatMessage(
        threadId: threadId,
        text: message,
      );
      if (!mounted) return;
      _liveComposer.clear();
      if (queued) {
        ScaffoldMessenger.of(context).showSnackBar(
          const TabangSnackBar(
            content: Text(
              'Message saved securely. It will be sent when the connection returns.',
            ),
          ),
        );
      } else {
        await _refreshLiveThreadSnapshot(threadId);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          TabangSnackBar(content: Text('Message not saved: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _liveSending = false);
    }
  }

  Future<void> _editLiveMessage(ChatMessage message) async {
    if (message.senderId != widget.user.id || message.sentAsChapter) return;
    final backend = AppRepository.supabase;
    if (backend == null) return;
    final controller = TextEditingController(text: message.text);
    try {
      final editedText = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Edit message'),
          content: SizedBox(
            width: 420,
            child: TextField(
              controller: controller,
              autofocus: true,
              minLines: 2,
              maxLines: 6,
              maxLength: 4000,
              decoration: const InputDecoration(
                labelText: 'Message',
                alignLabelWithHint: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final value = controller.text.trim();
                if (value.isNotEmpty) Navigator.pop(dialogContext, value);
              },
              child: const Text('Save changes'),
            ),
          ],
        ),
      );
      if (editedText == null || editedText == message.text || !mounted) return;
      await backend.editOwnChatMessage(
        messageId: message.id,
        text: editedText,
      );
      final threadId = _selectedThreadId;
      if (threadId != null) await _refreshLiveThreadSnapshot(threadId);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          TabangSnackBar(content: Text('Could not edit message: $error')),
        );
      }
    } finally {
      controller.dispose();
    }
  }

  Future<void> _deleteLiveMessage(ChatMessage message) async {
    if (message.senderId != widget.user.id || message.sentAsChapter) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete message?'),
        content: const Text(
          'This removes the message from the conversation for both participants.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete message'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final backend = AppRepository.supabase;
    final threadId = _selectedThreadId;
    if (backend == null || threadId == null) return;
    try {
      await backend.deleteOwnChatMessage(message.id);
      await _refreshLiveThreadSnapshot(threadId);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          TabangSnackBar(content: Text('Could not delete message: $error')),
        );
      }
    }
  }

  Future<void> _hideLiveThread(ChatThread thread) async {
    if (thread.isGroup) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete conversation?'),
        content: const Text(
          'The conversation will be removed from your Messages list. The other participant keeps their copy. Starting a new conversation later can reopen it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete conversation'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final backend = AppRepository.supabase;
    if (backend == null) return;
    try {
      await backend.hideDirectChatThread(thread.id);
      if (!mounted) return;
      if (_selectedThreadId == thread.id) {
        setState(() => _selectedThreadId = null);
      }
      await _loadLiveThreads();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          TabangSnackBar(content: Text('Could not delete conversation: $error')),
        );
      }
    }
  }

  Future<void> _markLiveThreadRead(ChatThread thread) async {
    final live = AppRepository.supabase;
    if (live == null || !thread.hasUnreadFor(widget.user.id)) return;
    try {
      await live.markThreadRead(thread.id, widget.user.id);
      await _refreshLiveThreadSnapshot(thread.id);
    } catch (_) {
      // A failed read receipt must not prevent the conversation from opening.
    }
  }

  /// Opens a direct thread with a contact from the safe Supabase directory.
  /// The database RPC derives the actor from auth.uid() and enforces blocks.
  Future<void> _showLiveNewConversationDialog() async {
    final live = AppRepository.supabase;
    if (live == null || !widget.allowNewConversation) return;
    final messenger = ScaffoldMessenger.of(context);
    if (!await showInternetRequiredDialog(
      context,
      action: 'load registered accounts and start a new conversation',
    )) {
      return;
    }

    List<ChatContact> contacts;
    try {
      contacts = await live.chatDirectory();
    } catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        TabangSnackBar(content: Text('Could not load registered accounts: $error')),
      );
      return;
    }
    if (!mounted) return;

    var query = '';
    String? creatingUserId;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final q = query.trim().toLowerCase();
          final candidates = contacts.where((contact) {
            if (contact.id == widget.user.id) return false;
            if (!widget.user.role.isAdminSide && contact.role.isAdminSide) {
              return false;
            }
            if (widget.communityOnly && contact.role.isAdminSide) return false;
            if (widget.staffRoomOnly && !contact.role.isAdminSide) return false;
            if (q.isEmpty) return true;
            return contact.alias.toLowerCase().contains(q) ||
                contact.role.label.toLowerCase().contains(q) ||
                (contact.barangay?.toLowerCase().contains(q) ?? false);
          }).toList()
            ..sort(
              (a, b) => a.alias.toLowerCase().compareTo(
                b.alias.toLowerCase(),
              ),
            );

          return AlertDialog(
            title: Text(
              widget.staffRoomOnly
                  ? 'Start an internal conversation'
                  : 'Start a conversation',
            ),
            content: SizedBox(
              width: 430,
              height: 430,
              child: Column(
                children: [
                  TextField(
                    autofocus: true,
                    onChanged: (value) => setDialogState(() => query = value),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: widget.staffRoomOnly
                          ? 'Search staff and admin accounts'
                          : widget.communityOnly
                          ? 'Search community accounts'
                          : 'Search registered TABANG accounts',
                      prefixIcon: const Icon(Icons.search, size: 17),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: candidates.isEmpty
                        ? const Center(
                            child: Text('No accounts match that search.'),
                          )
                        : ListView.builder(
                            itemCount: candidates.length,
                            itemBuilder: (context, index) {
                              final candidate = candidates[index];
                              final creating = creatingUserId == candidate.id;
                              final location = candidate.barangay;
                              return ListTile(
                                dense: true,
                                enabled: creatingUserId == null,
                                leading: ClipOval(
                                  child: SizedBox(
                                    width: 40,
                                    height: 40,
                                    child: TabangPhoto(
                                      candidate.photoAsset,
                                      semanticLabel:
                                          '${candidate.alias} profile photo',
                                      creditLabel: candidate.alias,
                                      fallbackIcon: Icons.person_outline,
                                      fallbackIconSize: 20,
                                    ),
                                  ),
                                ),
                                title: Text(
                                  candidate.alias,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  location == null || location.isEmpty
                                      ? candidate.role.label
                                      : '${candidate.role.label} · $location',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: creating
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.chat_bubble_outline,
                                        size: 17,
                                      ),
                                onTap: creatingUserId != null
                                    ? null
                                    : () async {
                                        setDialogState(
                                          () => creatingUserId = candidate.id,
                                        );
                                        try {
                                          final threadId = await live
                                              .getOrCreateChatThread(
                                                otherUserId: candidate.id,
                                              );
                                          if (!mounted || !dialogContext.mounted) return;
                                          Navigator.of(dialogContext).pop();
                                          await _loadLiveThreads(
                                            selectThreadId: threadId,
                                          );
                                        } catch (error) {
                                          if (dialogContext.mounted) {
                                            setDialogState(
                                              () => creatingUserId = null,
                                            );
                                          }
                                          if (mounted) {
                                            messenger.showSnackBar(
                                              TabangSnackBar(
                                                content: Text(
                                                  'Could not open conversation: $error',
                                                ),
                                              ),
                                            );
                                          }
                                        }
                                      },
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: creatingUserId == null
                    ? () => Navigator.of(dialogContext).pop()
                    : null,
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildOfflineChatView(BuildContext context) {
    final threadId = _selectedThreadId;
    final pending = OfflineSyncService.instance.pendingMessages
        .where((message) => message.threadId == threadId)
        .toList(growable: false);

    return Column(
      children: [
        Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: const ListTile(
            leading: Icon(Icons.cloud_off_outlined),
            title: Text('Offline conversation'),
            subtitle: Text(
              'Message history and account details are hidden until you reconnect.',
            ),
          ),
        ),
        Expanded(
          child: pending.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      threadId == null
                          ? 'Connect to the internet to load your registered conversations.'
                          : 'Write a message below. It will be stored securely and sent after reconnection.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: pending.length,
                  itemBuilder: (context, index) {
                    final message = pending[index];
                    final scheme = Theme.of(context).colorScheme;
                    final dark =
                        Theme.of(context).brightness == Brightness.dark;
                    return Align(
                      alignment: Alignment.centerRight,
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 560),
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: dark
                              ? const Color(0xFF454545)
                              : scheme.primaryContainer,
                          borderRadius: BorderRadius.circular(14),
                          border: dark
                              ? Border.all(color: const Color(0xFF626262))
                              : null,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              message.text,
                              style: TextStyle(
                                color: dark
                                    ? const Color(0xFFF7F7F7)
                                    : scheme.onSurface,
                                fontSize: 14,
                                height: 1.45,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'Pending · will send when online',
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: dark
                                        ? const Color(0xFFD0D0D0)
                                        : scheme.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _liveComposer,
                  enabled: threadId != null,
                  minLines: 1,
                  maxLines: 4,
                  maxLength: 4000,
                  decoration: const InputDecoration(
                    hintText: 'Write a message',
                    border: OutlineInputBorder(),
                    counterText: '',
                  ),
                  onSubmitted: (_) => _sendLiveMessage(),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: threadId == null || _liveSending
                    ? null
                    : _sendLiveMessage,
                icon: _liveSending
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.send),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLiveChatView(BuildContext context) {
    final offline = OfflineSyncService.instance;
    if (offline.hasCheckedConnection && !offline.isOnline) {
      return _buildOfflineChatView(context);
    }
    final selected = _liveThread(_selectedThreadId);
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 820;
    if (_liveLoading && !_liveThreadsLoaded) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_liveError != null && _liveThreads.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_outlined, size: 36),
              const SizedBox(height: 12),
              const Text('Could not load conversations'),
              const SizedBox(height: 8),
              Text(_liveError!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: _loadLiveThreads,
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    if (_liveThreads.isEmpty) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: EmptyState(
            art: TabangArt.messages,
            title: 'No conversations yet',
            message: widget.allowNewConversation
                ? widget.staffRoomOnly
                    ? 'Start a private conversation with an active staff or admin account. The shared Staff & Admin room is available separately.'
                    : widget.communityOnly
                    ? 'Start a conversation with a registered community account. Staff and admin conversations are kept in the internal section.'
                    : 'Start a conversation with a registered TABANG account. Only Supabase accounts appear here.'
                : 'Your conversations will appear here when you receive one.',
            action: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.allowNewConversation)
                  OutlinedButton.icon(
                    onPressed: _showLiveNewConversationDialog,
                    icon: const Icon(Icons.add_comment_outlined),
                    label: const Text('Start a conversation'),
                  ),
                if (widget.communitySupport) ...[
                  if (widget.allowNewConversation)
                    const SizedBox(height: TabangSpace.sm),
                  FilledButton.tonalIcon(
                    onPressed: () => showAdminSystemIssueReportDialog(
                      context: context,
                      user: widget.user,
                    ),
                    icon: const Icon(Icons.admin_panel_settings_outlined),
                    label: const Text('Report to admin'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    final showDetail = !compact || selected != null;
    final selectedOtherId = selected == null || selected.isGroup
        ? null
        : selected.participantAId == widget.user.id
        ? selected.participantBId
        : selected.participantAId;
    final selectedRoleLabel = selectedOtherId == null
        ? null
        : _staffRoleLabel(_roleForUser(selectedOtherId));
    return Column(
      children: [
        if (_liveError != null && _liveThreadsLoaded)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              TabangSpace.md,
              TabangSpace.xs,
              TabangSpace.md,
              TabangSpace.xs,
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.cloud_off_outlined,
                  size: 15,
                  color: TabangColors.danger,
                ),
                const SizedBox(width: TabangSpace.sm),
                Expanded(
                  child: Text(
                    _liveError!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: context.textMuted,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _liveThreadLoadInFlight
                      ? null
                      : _loadLiveThreads,
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        Expanded(
          child: Row(
            children: [
        if (!compact || !showDetail)
          Flexible(
            // A non-flex child with width: double.infinity inside this Row
            // receives unbounded horizontal constraints on phones. Some
            // Android renderers fail this layout and leave Messages blank.
            // Tight flex fills the available phone width; desktop keeps its
            // fixed 300 px conversation rail.
            fit: compact ? FlexFit.tight : FlexFit.loose,
            child: SizedBox(
              width: compact ? null : 300,
              child: Column(
                children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Messages',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (widget.communitySupport)
                        IconButton(
                          onPressed: () => showAdminSystemIssueReportDialog(
                            context: context,
                            user: widget.user,
                          ),
                          icon: const Icon(Icons.admin_panel_settings_outlined),
                          tooltip: 'Report to admin',
                        ),
                      if (widget.allowNewConversation)
                        IconButton(
                          onPressed: _showLiveNewConversationDialog,
                          icon: const Icon(Icons.add_comment_outlined),
                          tooltip: 'Start a conversation',
                        ),
                      IconButton(
                        onPressed: _liveThreadLoadInFlight
                            ? null
                            : _loadLiveThreads,
                        icon: _liveThreadLoadInFlight
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.refresh),
                        tooltip: 'Refresh',
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    itemCount: _liveThreads.length,
                    itemBuilder: (context, index) {
                            // Realtime can replace the list while a lazy
                            // sliver is reusing an older child delegate.
                            if (index < 0 || index >= _liveThreads.length) {
                              return const SizedBox.shrink();
                            }
                            final thread = _liveThreads[index];
                            final isA = thread.participantAId == widget.user.id;
                            final roleLabel = thread.isGroup
                                ? null
                                : _staffRoleLabel(
                                    _roleForUser(
                                      isA
                                          ? thread.participantBId
                                          : thread.participantAId,
                                    ),
                                  );
                            final alias = thread.isGroup
                                ? (thread.groupName ?? 'Group')
                                : (isA
                                      ? thread.participantBAlias
                                      : thread.participantAAlias);
                            final last = thread.lastMessage;
                            return ListTile(
                              selected: thread.id == _selectedThreadId,
                              leading: _liveThreadAvatar(thread),
                              title: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      alias.isEmpty ? 'TABANG member' : alias,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (roleLabel != null) ...[
                                    const SizedBox(width: TabangSpace.xs),
                                    StatusPill(
                                      roleLabel,
                                      tone: Tone.info,
                                      dense: true,
                                    ),
                                  ],
                                ],
                              ),
                              subtitle: Text(
                                last?.text ?? 'No messages yet',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (thread.hasUnreadFor(widget.user.id))
                                    const Icon(Icons.mark_chat_unread, size: 17),
                                  if (!thread.isGroup)
                                    PopupMenuButton<String>(
                                      tooltip: 'Conversation options',
                                      onSelected: (value) {
                                        if (value == 'delete') {
                                          unawaited(_hideLiveThread(thread));
                                        }
                                      },
                                      itemBuilder: (context) => const [
                                        PopupMenuItem(
                                          value: 'delete',
                                          child: Text('Delete conversation'),
                                        ),
                                      ],
                                      icon: const Icon(Icons.more_vert, size: 18),
                                    ),
                                ],
                              ),
                              onTap: () {
                                setState(() => _selectedThreadId = thread.id);
                                _markLiveThreadRead(thread);
                              },
                            );
                          },
                        ),
                ),
                ],
              ),
            ),
          ),
        if (!compact) const VerticalDivider(width: 1),
        if (showDetail)
          Expanded(
            child: selected == null
                ? const Center(child: Text('Select a conversation'))
                : Column(
                    children: [
                      ListTile(
                        leading: compact
                            ? IconButton(
                                icon: const Icon(Icons.arrow_back),
                                onPressed: () {
                                  setState(() => _selectedThreadId = null);
                                },
                              )
                            : _liveThreadAvatar(selected, size: 42),
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                selected.isGroup
                                    ? (selected.groupName ?? 'Group')
                                    : (selected.participantAId == widget.user.id
                                          ? selected.participantBAlias
                                          : selected.participantAAlias),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (selectedRoleLabel != null) ...[
                              const SizedBox(width: TabangSpace.xs),
                              StatusPill(
                                selectedRoleLabel,
                                tone: Tone.info,
                                dense: true,
                              ),
                            ],
                          ],
                        ),
                        subtitle: Text(
                          selected.isGroup &&
                                  selected.groupName == 'FAQ & Needs'
                              ? 'Private support · TABANG staff'
                              : 'Conversation',
                        ),
                        trailing: compact && widget.communitySupport
                            ? IconButton(
                                onPressed: () =>
                                    showAdminSystemIssueReportDialog(
                                      context: context,
                                      user: widget.user,
                                    ),
                                icon: const Icon(
                                  Icons.admin_panel_settings_outlined,
                                ),
                                tooltip: 'Report to admin',
                              )
                            : null,
                      ),
                      const Divider(height: 1),
                      Expanded(
                        child: selected.messages.isEmpty
                            ? const Center(child: Text('No messages yet.'))
                            : ListView.builder(
                                padding: const EdgeInsets.all(16),
                                itemCount: selected.messages.length,
                                itemBuilder: (context, index) {
                                  // A conversation can receive edits/deletes
                                  // while its message list is being rebuilt.
                                  if (index < 0 ||
                                      index >= selected.messages.length) {
                                    return const SizedBox.shrink();
                                  }
                                  final message = selected.messages[index];
                                  final mine =
                                      message.senderId == widget.user.id;
                                  final senderRoleLabel = message.sentAsChapter
                                      ? null
                                      : _staffRoleLabel(
                                          _roleForUser(message.senderId),
                                        );
                                  final scheme =
                                      Theme.of(context).colorScheme;
                                  final dark =
                                      Theme.of(context).brightness ==
                                      Brightness.dark;
                                  return Align(
                                    alignment: mine
                                        ? Alignment.centerRight
                                        : Alignment.centerLeft,
                                    child: Container(
                                      constraints: const BoxConstraints(
                                        maxWidth: 560,
                                      ),
                                      margin: const EdgeInsets.symmetric(
                                        vertical: 4,
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 13,
                                        vertical: 9,
                                      ),
                                      decoration: BoxDecoration(
                                        color: dark
                                            ? (mine
                                                  ? const Color(0xFF454545)
                                                  : const Color(0xFF292929))
                                            : (mine
                                                  ? scheme.primaryContainer
                                                  : scheme.surfaceContainerHighest),
                                        borderRadius: BorderRadius.circular(14),
                                        border: dark
                                            ? Border.all(
                                                color: const Color(0xFF626262),
                                              )
                                            : null,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          if (!mine)
                                            Text(
                                              senderRoleLabel == null
                                                  ? _senderLabel(message)
                                                  : '${_senderLabel(message)} · $senderRoleLabel',
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .labelSmall
                                                  ?.copyWith(
                                                    color: dark
                                                        ? const Color(
                                                            0xFFDADADA,
                                                          )
                                                        : scheme.onSurfaceVariant,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                            ),
                                          Row(
                                            mainAxisSize: MainAxisSize.min,
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  message.text,
                                                  style: TextStyle(
                                                    color: dark
                                                        ? const Color(0xFFF7F7F7)
                                                        : scheme.onSurface,
                                                    fontSize: 14,
                                                    height: 1.45,
                                                  ),
                                                ),
                                              ),
                                              if (mine && !message.sentAsChapter)
                                                PopupMenuButton<String>(
                                                  tooltip: 'Message options',
                                                  padding: EdgeInsets.zero,
                                                  constraints: const BoxConstraints(
                                                    minWidth: 36,
                                                    minHeight: 32,
                                                  ),
                                                  iconSize: 16,
                                                  onSelected: (value) {
                                                    if (value == 'edit') {
                                                      unawaited(_editLiveMessage(message));
                                                    } else if (value == 'delete') {
                                                      unawaited(_deleteLiveMessage(message));
                                                    }
                                                  },
                                                  itemBuilder: (context) => const [
                                                    PopupMenuItem(
                                                      value: 'edit',
                                                      child: Text('Edit message'),
                                                    ),
                                                    PopupMenuItem(
                                                      value: 'delete',
                                                      child: Text('Delete message'),
                                                    ),
                                                  ],
                                                ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _liveComposer,
                                minLines: 1,
                                maxLines: 4,
                                maxLength: 4000,
                                decoration: const InputDecoration(
                                  hintText: 'Write a message',
                                  border: OutlineInputBorder(),
                                  counterText: '',
                                ),
                                onSubmitted: (_) => _sendLiveMessage(),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton.filled(
                              onPressed: _liveSending ? null : _sendLiveMessage,
                              icon: _liveSending
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.send),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
          ),
      ],
          ),
        ),
      ],
    );
  }

  /// Marks the conversation currently on screen as read without notifying the
  /// repository during build. The guard prevents a loop when several rebuilds
  /// happen before the frame callback runs.
  void _scheduleMarkRead(ChatThread thread) {
    if (!widget.isActive || !thread.hasUnreadFor(widget.user.id)) return;
    if (_pendingReadThreadId == thread.id) return;
    _pendingReadThreadId = thread.id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingReadThreadId = null;
      if (!mounted) return;
      _repo.markThreadRead(thread.id, widget.user.id);
    });
  }

  List<ChatThread> get _threads {
    final scope = widget.staffRoomOnly
        ? ChatWorkspaceScope.staffAdmin
        : widget.faqNeedsOnly
        ? ChatWorkspaceScope.faqNeeds
        : widget.communityOnly
        ? ChatWorkspaceScope.community
        : ChatWorkspaceScope.all;
    var all = filterChatThreadsForWorkspace(
      threads: _repo.threadsFor(widget.user.id),
      userId: widget.user.id,
      scope: scope,
      roleForUser: (userId) => _repo.userById(userId)?.role,
    );
    if (_query.isNotEmpty) {
      final q = _query.toLowerCase();
      all = all.where((t) {
        return _displayName(t).toLowerCase().contains(q) ||
            (t.identityRevealed && _otherUser(t) != null
                ? _repo
                      .displayNameFor(t, widget.user.id)
                      .toLowerCase()
                      .contains(q)
                : false) ||
            t.messages.any((m) => m.text.toLowerCase().contains(q));
      }).toList();
    }
    switch (_sort) {
      case _ThreadSort.recent:
        all.sort((a, b) {
          final aTime =
              a.lastMessage?.sentAt ?? DateTime.fromMillisecondsSinceEpoch(0);
          final bTime =
              b.lastMessage?.sentAt ?? DateTime.fromMillisecondsSinceEpoch(0);
          final byTime = bTime.compareTo(aTime);
          if (byTime != 0) return byTime;
          return _displayName(a).compareTo(_displayName(b));
        });
      case _ThreadSort.alpha:
        all.sort(
          (a, b) =>
              _displayName(a)
                  .toLowerCase()
                  .compareTo(_displayName(b).toLowerCase()),
        );
    }
    return all;
  }

  /// The chapter thread is an organization, not a person: it never reveals a
  /// staff member's real name and always shows the chapter brand.
  bool _isChapter(ChatThread thread) => _repo.isChapterThread(thread);

  String _otherAlias(ChatThread thread) {
    if (thread.isGroup) return thread.groupName ?? 'Group';
    return thread.participantAId == widget.user.id
        ? thread.participantBAlias
        : thread.participantAAlias;
  }

  String _otherId(ChatThread thread) {
    if (thread.isGroup) return thread.id;
    return thread.participantAId == widget.user.id
        ? thread.participantBId
        : thread.participantAId;
  }

  AppUser? _otherUser(ChatThread thread) =>
      thread.isGroup ? null : _repo.userById(_otherId(thread));

  UserRole? _roleForUser(String userId) {
    if (userId == widget.user.id) return widget.user.role;
    if (AppRepository.isLive) return _liveContactsById[userId]?.role;
    return _repo.userById(userId)?.role;
  }

  UserRole? _otherRole(ChatThread thread) =>
      thread.isGroup ? null : _roleForUser(_otherId(thread));

  String _senderLabel(ChatMessage message) {
    if (!widget.staffRoomOnly ||
        !widget.user.role.isAdminSide ||
        message.sentAsChapter) {
      return message.senderAlias;
    }
    if (message.senderId == widget.user.id) return widget.user.alias;
    final contact = _liveContactsById[message.senderId];
    if (contact?.role.isAdminSide == true &&
        contact!.alias.trim().isNotEmpty) {
      return contact.alias;
    }
    final localUser = _repo.userById(message.senderId);
    if (localUser?.role.isAdminSide == true) return localUser!.alias;
    return message.senderAlias;
  }

  String? _staffRoleLabel(UserRole? role) {
    if (role == UserRole.admin) return 'Admin';
    if (role == UserRole.staff) return 'Staff';
    return null;
  }

  /// Before bilateral identity reveal, the thread uses the server-snapshotted
  /// public label: the stable generic account ID by default or the real name after the
  /// account owner explicitly opts in. Bilateral contact reveal remains a
  /// separate consent step. The chapter thread always uses the organization
  /// identity rather than a staff member's personal name.
  String _displayName(ChatThread thread) {
    if (thread.isGroup) return thread.groupName ?? 'Group';
    if (_isChapter(thread)) return TabangRepository.chapterName;
    if (widget.staffRoomOnly && widget.user.role.isAdminSide) {
      final contact = _liveContactForThread(thread);
      if (contact?.role.isAdminSide == true &&
          contact!.alias.trim().isNotEmpty) {
        return contact.alias;
      }
      final localUser = _otherUser(thread);
      if (localUser?.role.isAdminSide == true) return localUser!.alias;
    }
    final other = _otherUser(thread);
    if (thread.identityRevealed && other != null) return other.fullName;
    return _otherAlias(thread);
  }

  bool _blockedByMe(ChatThread thread) =>
      !thread.isGroup && _repo.isBlocked(widget.user.id, _otherId(thread));

  bool _blockedByOther(ChatThread thread) =>
      !thread.isGroup && _repo.isBlocked(_otherId(thread), widget.user.id);

  bool _isBlocked(ChatThread thread) =>
      !thread.isGroup && (_blockedByMe(thread) || _blockedByOther(thread));

  ChatThread? get _active {
    final threads = _threads;
    if (threads.isEmpty) return null;
    for (final t in threads) {
      if (t.id == _selectedThreadId) return t;
    }
    return threads.first;
  }

  void _send() {
    final thread = _active;
    final text = _composer.text.trim();
    if (thread == null || text.isEmpty) return;

    _repo.sendMessage(
      thread.id,
      widget.user.id,
      text,
      asChapter: _sendAsChapter,
    );
    _composer.clear();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Widget _buildSupabaseUnavailableView() {
    return const EmptyState(
      art: TabangArt.messages,
      title: 'Messages require Supabase',
      message:
          'Sign in with a registered Supabase account to view or start conversations. '
          'Local demo accounts are not available in Messages.',
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!AppRepository.isLive) return _buildSupabaseUnavailableView();
    return _buildLiveChatView(context);
  }

  // Kept for the older local chat components, but never called by build().
  // ignore: unused_element
  Widget _legacyInMemoryBuild(BuildContext context) {
    final threads = _threads;
    final active = _active;

    return LayoutBuilder(
      builder: (context, constraints) {
        // Phones get one pane at a time: the list, or a full-width thread with
        // a back button. Tablets and desktops keep the two-pane layout.
        final compact = constraints.maxWidth < 820;

        // A conversation is "seen" when it is the one drawn on screen. Mark it
        // read after the frame so the navigation badges clear immediately.
        if (active != null && (!compact || _selectedThreadId != null)) {
          _scheduleMarkRead(active);
        }

        if (!compact) {
          return Row(
            children: [
              _buildThreadList(context, threads, width: 300),
              Expanded(
                child: active == null
                    ? const EmptyState(
                        art: TabangArt.messages,
                        title: 'No conversations yet',
                        message:
                            'A coordination thread is created after a requester '
                            'selects your response.',
                      )
                    : _buildConversation(context, active),
              ),
            ],
          );
        }

        final showConversation = _selectedThreadId != null && active != null;
        if (showConversation) {
          return _buildConversation(
            context,
            active,
            onBack: () => setState(() => _selectedThreadId = null),
          );
        }
        return _buildThreadList(context, threads);
      },
    );
  }

  Widget _buildThreadList(
    BuildContext context,
    List<ChatThread> threads, {
    double? width,
  }) {
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: context.surface,
        border: width == null
            ? null
            : Border(right: BorderSide(color: context.border)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              TabangSpace.lg,
              TabangSpace.lg,
              TabangSpace.lg,
              TabangSpace.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // The two-pane layout gives this list a fixed 300 px. The
                    // thread count moved under the title and the sort control
                    // became icon-only: count + "Recent" + compose in one row
                    // crowded the controls into each other.
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Conversations',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.2,
                              color: context.textColor,
                            ),
                          ),
                          if (threads.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 1),
                              child: Text(
                                '${threads.length} conversation'
                                '${threads.length == 1 ? '' : 's'}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: context.textMuted,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    PopupMenuButton<_ThreadSort>(
                      tooltip: _sort == _ThreadSort.recent
                          ? 'Sorted by most recent — change'
                          : 'Sorted alphabetically — change',
                      initialValue: _sort,
                      onSelected: (v) => setState(() => _sort = v),
                      itemBuilder: (context) => const [
                        PopupMenuItem(
                          value: _ThreadSort.recent,
                          child: Text(
                            'Most recent',
                            style: TextStyle(fontSize: 13),
                          ),
                        ),
                        PopupMenuItem(
                          value: _ThreadSort.alpha,
                          child: Text(
                            'Alphabetical (A–Z)',
                            style: TextStyle(fontSize: 13),
                          ),
                        ),
                      ],
                      child: SizedBox(
                        width: 32,
                        height: 32,
                        child: Center(
                          child: Icon(
                            Icons.sort,
                            size: 18,
                            color: context.textMuted,
                          ),
                        ),
                      ),
                    ),
                    if (widget.allowNewConversation) ...[
                      const SizedBox(width: 2),
                      IconButton(
                        tooltip: 'New conversation',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 32,
                          height: 32,
                        ),
                        icon: const Icon(Icons.add_comment_outlined, size: 18),
                        onPressed: () => _showNewConversationDialog(context),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: TabangSpace.md),
                TextField(
                  controller: _search,
                  onChanged: (v) => setState(() => _query = v),
                  style: const TextStyle(fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText: 'Search people or messages',
                    isDense: true,
                    prefixIcon: const Icon(Icons.search, size: 17),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close, size: 15),
                            onPressed: () {
                              _search.clear();
                              setState(() => _query = '');
                            },
                          ),
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: context.border),
          Expanded(
            child: threads.isEmpty
                ? EmptyState(
                    art: TabangArt.search,
                    title: 'No conversations',
                    message: widget.allowNewConversation
                        ? 'Start a conversation with a community member, donor '
                              'or another staff account.'
                        : null,
                    action: widget.allowNewConversation
                        ? OutlinedButton.icon(
                            onPressed: () =>
                                _showNewConversationDialog(context),
                            icon: const Icon(
                              Icons.add_comment_outlined,
                              size: 15,
                            ),
                            label: const Text('New conversation'),
                          )
                        : null,
                  )
                : ListView.builder(
                    itemCount: threads.length,
                    itemBuilder: (context, i) =>
                        _buildThreadTile(context, threads[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildThreadTile(BuildContext context, ChatThread thread) {
    final active = _active?.id == thread.id;
    final last = thread.lastMessage;
    final other = _otherUser(thread);
    final otherRoleLabel = _staffRoleLabel(_otherRole(thread));
    final type = other?.bloodType;
    // Sending a message implies the thread has been seen up to that point
    // (TabangRepository.sendMessage stamps the sender's read marker), so when
    // the latest message is the reader's own there is nothing left unread. The
    // model already discounts own messages; this also stops a stale earlier
    // message from lighting a badge on a row that reads "You".
    final unread = last != null && last.senderId == widget.user.id
        ? 0
        : thread.unreadCountFor(widget.user.id);

    // A left accent bar marks the open thread. The old full-row pink fill made
    // every conversation look selected once the page had focus.
    return Material(
      color: active
          ? (context.isDark
                ? const Color(0xFF331715)
                : TabangColors.crimsonSoft.withValues(alpha: 0.55))
          : Colors.transparent,
      child: InkWell(
        onTap: () => setState(() => _selectedThreadId = thread.id),
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: active ? TabangColors.crimson : Colors.transparent,
                width: 3,
              ),
              bottom: BorderSide(color: context.border.withValues(alpha: 0.6)),
            ),
          ),
          padding: const EdgeInsets.fromLTRB(
            13,
            TabangSpace.md,
            TabangSpace.lg,
            TabangSpace.md,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (thread.isGroup)
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: context.surfaceAlt,
                    shape: BoxShape.circle,
                    border: Border.all(color: context.border),
                  ),
                  child: Icon(
                    Icons.groups_outlined,
                    size: 19,
                    color: context.textMuted,
                  ),
                )
              else if (_isChapter(thread))
                const ChapterMark(size: 40)
              else
                ClipOval(
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: TabangPhoto(
                      other?.photoAsset,
                      semanticLabel:
                          '${_displayName(thread)} profile illustration',
                      creditLabel: _displayName(thread),
                      fallbackIcon: Icons.person_outline,
                      fallbackIconSize: 20,
                    ),
                  ),
                ),
              const SizedBox(width: TabangSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        // `Expanded`, not `Flexible` + `Spacer`: those two
                        // split the free space evenly, and the name's unused
                        // half showed up as a ~39 px gap that pushed the
                        // unread badge and timestamp away from the right edge.
                        Expanded(
                          child: Text(
                            _displayName(thread),
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: context.textColor,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (_isChapter(thread)) ...[
                          const SizedBox(width: 4),
                          const VerifiedBadge(),
                        ] else if (otherRoleLabel != null) ...[
                          const SizedBox(width: 4),
                          StatusPill(
                            otherRoleLabel,
                            tone: Tone.info,
                            dense: true,
                          ),
                        ],
                        if (thread.identityRevealed) ...[
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.lock_open,
                            size: 12,
                            color: TabangColors.teal,
                          ),
                        ],
                        if (_isBlocked(thread)) ...[
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.block,
                            size: 12,
                            color: TabangColors.danger,
                          ),
                        ],
                        if (thread.hasFlaggedMessages) ...[
                          const SizedBox(width: 4),
                          const StatusPill('!', tone: Tone.danger, dense: true),
                        ],
                        if (thread.isMuted) ...[
                          const SizedBox(width: 4),
                          Icon(
                            Icons.volume_off,
                            size: 12,
                            color: context.textMuted,
                          ),
                        ],
                        // The unread badge is the outermost trailing marker,
                        // after the timestamp, so it sits on the tile's edge
                        // instead of crowding "5h ago". Keeping both in one
                        // cluster stops a narrow tile squeezing them together.
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (last != null)
                              Text(
                                formatRelative(last.sentAt),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: unread > 0
                                      ? TabangColors.crimson
                                      : context.textMuted,
                                  fontWeight: unread > 0
                                      ? FontWeight.w700
                                      : FontWeight.w400,
                                ),
                              ),
                            if (unread > 0) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: TabangColors.crimson,
                                  borderRadius: BorderRadius.circular(
                                    TabangRadius.pill,
                                  ),
                                ),
                                child: Text(
                                  unread > 99 ? '99+' : '$unread',
                                  style: const TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      last == null
                          ? 'No messages yet'
                          : thread.isGroup
                          ? '${_senderLabel(last)}: ${last.text}'
                          : last.text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        fontWeight: unread > 0
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: unread > 0
                            ? context.textColor
                            : context.textMuted,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        // The chip and the status pill form a shrinkable left
                        // group: at phone widths the pill ellipsizes rather
                        // than pushing "You" off the row.
                        Expanded(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (type != null) ...[
                                BloodTypeChip(type, size: 20),
                                const SizedBox(width: 6),
                              ],
                              Flexible(
                                child: StatusPill(
                                  thread.isGroup
                                      ? 'Staff only'
                                      : thread.identityRevealed
                                      ? 'Identities shared'
                                      : 'Identity protected',
                                  tone: thread.isGroup
                                      ? Tone.info
                                      : thread.identityRevealed
                                      ? Tone.success
                                      : Tone.neutral,
                                  dense: true,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (last != null &&
                            last.senderId == widget.user.id) ...[
                          const SizedBox(width: 6),
                          Text(
                            'You',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: context.textMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// One overflow menu for narrow screens: the header cannot fit the reveal,
  /// mute, report and block controls side by side on a phone.
  Widget _buildCompactConversationMenu(
    BuildContext context,
    ChatThread thread, {
    required bool blockedByMe,
    required bool blockedByOther,
    required bool requestedByMe,
    required bool requestedByOther,
  }) {
    final chapter = _isChapter(thread);
    final otherRole = _otherRole(thread);
    final mayReport = !thread.isGroup &&
        (widget.user.role == UserRole.admin ||
            (otherRole != null && !otherRole.isAdminSide));
    return PopupMenuButton<String>(
      tooltip: 'Conversation options',
      icon: const Icon(Icons.more_vert, size: 18),
      onSelected: (value) {
        switch (value) {
          case 'about':
            showChapterIdentityDialog(context);
          case 'accept':
            _acceptReveal(context, thread);
          case 'decline':
            _repo.declineIdentityReveal(thread.id, widget.user.id);
          case 'reveal':
            _requestReveal(context, thread);
          case 'mute':
            _repo.setThreadMuted(thread.id, !thread.isMuted);
          case 'report':
            _showReportDialog(context, thread);
          case 'block':
            _block(context, thread);
          case 'unblock':
            _unblock(context, thread);
        }
      },
      itemBuilder: (context) => [
        if (chapter)
          const PopupMenuItem(value: 'about', child: Text('About this account'))
        else ...[
          if (!thread.identityRevealed && requestedByOther) ...[
            const PopupMenuItem(value: 'accept', child: Text('Accept reveal')),
            const PopupMenuItem(
              value: 'decline',
              child: Text('Decline reveal'),
            ),
          ] else if (!thread.identityRevealed && !requestedByMe)
            const PopupMenuItem(value: 'reveal', child: Text('Request reveal')),
        ],
        PopupMenuItem(
          value: 'mute',
          child: Text(thread.isMuted ? 'Unmute' : 'Mute'),
        ),
        if (!chapter && !thread.isGroup) ...[
          if (mayReport)
            const PopupMenuItem(value: 'report', child: Text('Report')),
          if (!blockedByOther)
            PopupMenuItem(
              value: blockedByMe ? 'unblock' : 'block',
              child: Text(blockedByMe ? 'Unblock user' : 'Block user'),
            ),
        ],
      ],
    );
  }

  Widget _buildConversation(
    BuildContext context,
    ChatThread thread, {
    VoidCallback? onBack,
  }) {
    final messages = thread.messages;
    final other = _otherUser(thread);
    final otherRoleLabel = _staffRoleLabel(_otherRole(thread));
    final blockedByMe = _blockedByMe(thread);
    final blockedByOther = _blockedByOther(thread);
    final blocked = blockedByMe || blockedByOther;
    final requestedBy = thread.identityRevealRequestedBy;
    final requestedByMe = requestedBy == widget.user.id;
    final requestedByOther = requestedBy != null && !requestedByMe;

    return Column(
      children: [
        // Header
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: TabangSpace.xl,
            vertical: TabangSpace.md,
          ),
          decoration: BoxDecoration(
            color: context.surface,
            border: Border(bottom: BorderSide(color: context.border)),
          ),
          child: Row(
            children: [
              if (onBack != null)
                IconButton(
                  tooltip: 'Back to conversations',
                  icon: const Icon(Icons.arrow_back, size: 18),
                  onPressed: onBack,
                ),
              if (thread.isGroup)
                Container(
                  width: 42,
                  height: 42,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: context.surfaceAlt,
                    shape: BoxShape.circle,
                    border: Border.all(color: context.border),
                  ),
                  child: Icon(
                    Icons.groups_outlined,
                    size: 20,
                    color: context.textMuted,
                  ),
                )
              else if (_isChapter(thread))
                const ChapterMark(size: 42)
              else
                ClipOval(
                  child: SizedBox(
                    width: 42,
                    height: 42,
                    child: TabangPhoto(
                      other?.photoAsset,
                      semanticLabel:
                          '${_displayName(thread)} profile illustration',
                      creditLabel: _displayName(thread),
                      fallbackIcon: Icons.person_outline,
                      fallbackIconSize: 20,
                    ),
                  ),
                ),
              const SizedBox(width: TabangSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            _displayName(thread),
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.2,
                              color: context.textColor,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (_isChapter(thread))
                          const Padding(
                            padding: EdgeInsets.only(left: 5),
                            child: VerifiedBadge(size: 16),
                          )
                        else if (otherRoleLabel != null) ...[
                          const SizedBox(width: 6),
                          StatusPill(
                            otherRoleLabel,
                            tone: Tone.info,
                            dense: true,
                          ),
                        ] else if (other?.bloodType != null) ...[
                          const SizedBox(width: 6),
                          BloodTypeChip(other!.bloodType!, size: 20),
                        ],
                      ],
                    ),
                    Row(
                      children: [
                        Icon(
                          thread.isGroup
                              ? Icons.shield_outlined
                              : _isChapter(thread)
                              ? Icons.verified_user_outlined
                              : thread.identityRevealed
                              ? Icons.lock_open
                              : Icons.lock_outline,
                          size: 12,
                          color:
                              thread.identityRevealed &&
                                  !_isChapter(thread) &&
                                  !thread.isGroup
                              ? TabangColors.teal
                              : context.textMuted,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            thread.isGroup
                                ? (thread.groupName == 'FAQ & Needs'
                                      ? 'Private support · ${thread.memberIds.length} members'
                                      : 'Staff & admin room · '
                                            '${thread.memberIds.length} members')
                                : _isChapter(thread)
                                ? TabangRepository.chapterSubtitle
                                : thread.identityRevealed
                                ? (other?.phone ??
                                      'Contact shared by mutual consent')
                                : requestedByOther
                                ? 'They requested identity reveal'
                                : requestedByMe
                                ? 'Reveal requested — waiting'
                                : 'Identity protected',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: context.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (thread.isGroup)
                // The staff room has no identity reveal, blocking or
                // reporting; staff know each other by account.
                IconButton(
                  tooltip: thread.isMuted ? 'Unmute' : 'Mute',
                  icon: Icon(
                    thread.isMuted
                        ? Icons.volume_off_outlined
                        : Icons.volume_up_outlined,
                    size: 17,
                  ),
                  onPressed: () =>
                      _repo.setThreadMuted(thread.id, !thread.isMuted),
                )
              else if (onBack != null)
                _buildCompactConversationMenu(
                  context,
                  thread,
                  blockedByMe: blockedByMe,
                  blockedByOther: blockedByOther,
                  requestedByMe: requestedByMe,
                  requestedByOther: requestedByOther,
                )
              else ...[
                if (!_isChapter(thread) &&
                    widget.user.role.isAdminSide &&
                    other != null)
                  // Staff/admin conversations still hide the alias, but the
                  // chapter record is one tap away so staff can act on it.
                  IconButton(
                    tooltip: 'Show details for ${other.mapHandle}',
                    icon: const Icon(Icons.badge_outlined, size: 17),
                    onPressed: () => showUserRecordDialog(context, other),
                  ),
                if (_isChapter(thread))
                  // The chapter is an organization: no identity reveal, no
                  // blocking or reporting the official support channel.
                  IconButton(
                    tooltip: 'About this account',
                    icon: const Icon(Icons.info_outline, size: 17),
                    onPressed: () => showChapterIdentityDialog(context),
                  )
                else ...[
                  if (!thread.identityRevealed && requestedByOther) ...[
                    TextButton.icon(
                      onPressed: () => _acceptReveal(context, thread),
                      icon: const Icon(Icons.lock_open, size: 14),
                      label: const Text('Accept reveal'),
                    ),
                    IconButton(
                      tooltip: 'Decline reveal',
                      icon: const Icon(Icons.close, size: 15),
                      onPressed: () => _repo.declineIdentityReveal(
                        thread.id,
                        widget.user.id,
                      ),
                    ),
                  ] else if (!thread.identityRevealed && requestedByMe)
                    const StatusPill(
                      'Reveal requested',
                      tone: Tone.info,
                      dense: true,
                    )
                  else if (!thread.identityRevealed)
                    TextButton.icon(
                      onPressed: () => _requestReveal(context, thread),
                      icon: const Icon(Icons.visibility_outlined, size: 14),
                      label: const Text('Request reveal'),
                    ),
                  if (!thread.isGroup &&
                      (widget.user.role == UserRole.admin ||
                          (_otherRole(thread) != null &&
                              !_otherRole(thread)!.isAdminSide)))
                    IconButton(
                      tooltip: 'Report',
                      icon: const Icon(Icons.flag_outlined, size: 17),
                      onPressed: () => _showReportDialog(context, thread),
                    ),
                  if (!blockedByOther)
                    PopupMenuButton<String>(
                      tooltip: 'Safety options',
                      icon: const Icon(Icons.more_vert, size: 17),
                      onSelected: (value) {
                        if (value == 'block') {
                          _block(context, thread);
                        } else if (value == 'unblock') {
                          _unblock(context, thread);
                        }
                      },
                      itemBuilder: (context) => [
                        if (blockedByMe)
                          const PopupMenuItem(
                            value: 'unblock',
                            child: Text('Unblock user'),
                          )
                        else
                          const PopupMenuItem(
                            value: 'block',
                            child: Text('Block user'),
                          ),
                      ],
                    ),
                ],
                IconButton(
                  tooltip: thread.isMuted ? 'Unmute' : 'Mute',
                  icon: Icon(
                    thread.isMuted
                        ? Icons.volume_off_outlined
                        : Icons.volume_up_outlined,
                    size: 17,
                  ),
                  onPressed: () =>
                      _repo.setThreadMuted(thread.id, !thread.isMuted),
                ),
              ],
            ],
          ),
        ),
        if (blocked)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(
              horizontal: TabangSpace.xl,
              vertical: TabangSpace.sm,
            ),
            color: context.dangerBg,
            child: Row(
              children: [
                const Icon(Icons.block, size: 14, color: TabangColors.danger),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    blockedByOther
                        ? 'This user has blocked you. Messages are disabled.'
                        : 'You blocked this user. Unblock to send messages.',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
              ],
            ),
          ),

        // Messages
        Expanded(
          child: Container(
            color: context.surfaceAlt,
            child: messages.isEmpty
                ? const EmptyState(
                    art: TabangArt.messages,
                    title: 'No messages yet',
                    message: 'Say hello to start the conversation.',
                  )
                : Builder(
                    builder: (context) {
                      // "Seen" marks the newest own message the other side has
                      // actually read, using the same read marker as unread
                      // counters.
                      final otherReadAt = thread.readAtFor(_otherId(thread));
                      var lastSeenIndex = -1;
                      if (otherReadAt != null) {
                        for (var i = 0; i < messages.length; i++) {
                          final message = messages[i];
                          if (message.senderId == widget.user.id &&
                              !message.sentAt.isAfter(otherReadAt)) {
                            lastSeenIndex = i;
                          }
                        }
                      }
                      return ListView.builder(
                        controller: _scroll,
                        padding: context.pagePadding,
                        itemCount: messages.length,
                        itemBuilder: (context, i) => _buildBubble(
                          context,
                          messages[i],
                          previous: i > 0 ? messages[i - 1] : null,
                          showSeen: i == lastSeenIndex,
                          chapterThread: _isChapter(thread),
                        ),
                      );
                    },
                  ),
          ),
        ),

        // Composer
        Container(
          padding: const EdgeInsets.all(TabangSpace.md),
          decoration: BoxDecoration(
            color: context.surface,
            border: Border(top: BorderSide(color: context.border)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Staff talking to a community user can choose the chapter
              // identity or their own account; staff-to-staff threads always
              // use the personal account and never show this switch.
              if (!thread.isGroup &&
                  !_isChapter(thread) &&
                  widget.user.role.isAdminSide &&
                  other != null &&
                  !other.role.isAdminSide)
                Padding(
                  padding: const EdgeInsets.only(bottom: TabangSpace.sm),
                  child: Row(
                    children: [
                      Switch(
                        value: _sendAsChapter,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onChanged: (value) =>
                            setState(() => _sendAsChapter = value),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          _sendAsChapter
                              ? 'Sending as the PRC chapter identity'
                              : 'Sending as ${widget.user.mapHandle} · '
                                    '${widget.user.role.label}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: context.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _composer,
                      enabled: !thread.isMuted && !blocked,
                      onSubmitted: (_) => _send(),
                      style: const TextStyle(fontSize: 12.5),
                      decoration: InputDecoration(
                        hintText: blocked
                            ? 'Messaging disabled while blocked'
                            : thread.isMuted
                            ? 'This conversation is muted'
                            : 'Write a message',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: TabangSpace.sm),
                  IconButton.filled(
                    onPressed: thread.isMuted || blocked ? null : _send,
                    icon: const Icon(Icons.send, size: 17),
                    style: IconButton.styleFrom(
                      backgroundColor: TabangColors.crimson,
                      foregroundColor: Colors.white,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildBubble(
    BuildContext context,
    ChatMessage message, {
    ChatMessage? previous,
    bool showSeen = false,
    bool chapterThread = false,
  }) {
    final mine = message.senderId == widget.user.id;
    final flagged = message.flag != ModerationFlag.clean;
    // In the official chapter thread every reply is the organization; in a
    // personal thread only messages explicitly sent as the chapter are.
    final chapterIdentity = chapterThread || message.sentAsChapter;
    final senderRole = chapterIdentity
        ? null
        : _roleForUser(message.senderId);
    final staffIdentity =
        senderRole == UserRole.staff || senderRole == UserRole.admin;
    // Name the sender only when the speaker changes, the way chat apps group
    // consecutive messages. It keeps the double-blind aliases visible without
    // repeating them on every bubble.
    final showAlias =
        !mine && (previous == null || previous.senderId != message.senderId);

    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Column(
        crossAxisAlignment: mine
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          if (showAlias) ...[
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      chapterIdentity
                          ? TabangRepository.chapterName
                          : staffIdentity
                          ? '${_senderLabel(message)} · ${senderRole!.label}'
                          : _senderLabel(message),
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: context.textMuted,
                      ),
                    ),
                  ),
                  if (chapterIdentity)
                    const Padding(
                      padding: EdgeInsets.only(left: 4),
                      child: VerifiedBadge(size: 13),
                    ),
                ],
              ),
            ),
          ],
          Container(
            margin: const EdgeInsets.only(bottom: TabangSpace.md),
            constraints: const BoxConstraints(maxWidth: 460),
            padding: const EdgeInsets.symmetric(
              horizontal: TabangSpace.md,
              vertical: 10,
            ),
            decoration: BoxDecoration(
              color: mine
                  ? (context.isDark
                        ? const Color(0xFF454545)
                        : TabangColors.crimson)
                  : context.surface,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(TabangRadius.md),
                topRight: const Radius.circular(TabangRadius.md),
                bottomLeft: Radius.circular(mine ? TabangRadius.md : 3),
                bottomRight: Radius.circular(mine ? 3 : TabangRadius.md),
              ),
              border: mine && context.isDark
                  ? Border.all(color: const Color(0xFF626262))
                  : mine
                  ? null
                  : Border.all(color: context.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message.text,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.45,
                    color: mine ? Colors.white : context.textColor,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      formatRelative(message.sentAt),
                      style: TextStyle(
                        fontSize: 10.5,
                        color: mine
                            ? Colors.white.withValues(alpha: 0.78)
                            : context.textMuted,
                      ),
                    ),
                    if (flagged) ...[
                      const SizedBox(width: 5),
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 12,
                        color: mine ? Colors.white : TabangColors.danger,
                      ),
                    ],
                    if (showSeen) ...[
                      const SizedBox(width: 5),
                      Text(
                        '· Seen',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: mine || context.isDark
                              ? Colors.white.withValues(alpha: 0.88)
                              : TabangColors.info,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Compatibility entry point for the live picker. Never reads the
  /// in-memory repository's seeded users.
  void _showNewConversationDialog(BuildContext context) {
    if (!AppRepository.isLive || !widget.allowNewConversation) return;
    unawaited(_showLiveNewConversationDialog());
  }

  void _requestReveal(BuildContext context, ChatThread thread) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Request identity reveal?'),
        content: const Text(
          'Your public label is controlled separately in Settings. This asks '
          'the other participant to share private contact details in this '
          'conversation. If public-name sharing is off, a mutual reveal also '
          'shares your real name within this conversation.',
          style: TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Keep anonymous'),
          ),
          ElevatedButton(
            onPressed: () {
              _repo.requestIdentityReveal(thread.id, widget.user.id);
              Navigator.pop(context);
              ScaffoldMessenger.of(context).showSnackBar(
                const TabangSnackBar(
                  content: Text('Reveal request sent. Waiting for consent.'),
                ),
              );
            },
            child: const Text('Send request'),
          ),
        ],
      ),
    );
  }

  void _acceptReveal(BuildContext context, ChatThread thread) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Accept identity reveal?'),
        content: const Text(
          'Accepting shares your phone number and other private contact '
          'details in this conversation. If your public-name setting is off, '
          'it also shares your real name here. This does not change your '
          'public-name setting on directories or other public identity surfaces.',
          style: TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              _repo.acceptIdentityReveal(thread.id, widget.user.id);
              Navigator.pop(context);
            },
            child: const Text('Accept reveal'),
          ),
        ],
      ),
    );
  }

  void _block(BuildContext context, ChatThread thread) {
    final otherId = _otherId(thread);
    if (!_repo.canBlock(widget.user.id, otherId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const TabangSnackBar(
          content: Text(
            'You can re-block this user 48 hours after unblocking them.',
          ),
        ),
      );
      return;
    }
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Block this user?'),
        content: const Text(
          'They will not be able to send you messages in this conversation. '
          'Reports already submitted remain with chapter staff.',
          style: TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              _repo.blockUser(widget.user.id, otherId);
              Navigator.pop(context);
              ScaffoldMessenger.of(context).showSnackBar(
                const TabangSnackBar(content: Text('User blocked.')),
              );
            },
            child: const Text('Block'),
          ),
        ],
      ),
    );
  }

  void _unblock(BuildContext context, ChatThread thread) {
    _repo.unblockUser(widget.user.id, _otherId(thread));
    ScaffoldMessenger.of(context).showSnackBar(
      const TabangSnackBar(
        content: Text(
          'User unblocked. Re-blocking is available after 48 hours.',
        ),
      ),
    );
  }

  Future<void> _showReportDialog(
    BuildContext context,
    ChatThread thread,
  ) async {
    final other = _otherAlias(thread);
    final detailsController = TextEditingController();
    const reasons = [
      'Paid blood solicitation',
      'Spam or scam',
      'Harassment or bullying',
      'Fake donor or recipient profile',
      'Other',
    ];
    String? reason;
    String? error;
    bool submitting = false;

    final submitted = await showDialogAndWaitForTransition<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          scrollable: true,
          title: Text('Report $other'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Select a reason and explain what happened. Reports are '
                  'reviewed by chapter staff.',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: dialogContext.textMuted,
                  ),
                ),
                const SizedBox(height: TabangSpace.md),
                RadioGroup<String>(
                  groupValue: reason,
                  onChanged: (value) {
                    if (submitting || value == null) return;
                    setDialogState(() => reason = value);
                  },
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final item in reasons)
                        RadioListTile<String>(
                          value: item,
                          enabled: !submitting,
                          title: Text(
                            item,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: TabangSpace.md),
                TextField(
                  controller: detailsController,
                  enabled: !submitting,
                  maxLength: 2000,
                  maxLines: 3,
                  minLines: 2,
                  style: const TextStyle(fontSize: 12.5),
                  decoration: const InputDecoration(
                    labelText: 'Explain what happened',
                    hintText: 'Add the context staff need.',
                    alignLabelWithHint: true,
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: TabangSpace.sm),
                  Text(
                    error!,
                    style: const TextStyle(
                      color: TabangColors.danger,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: submitting
                  ? null
                  : () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              onPressed: reason == null || submitting
                  ? null
                  : () async {
                      setDialogState(() {
                        submitting = true;
                        error = null;
                      });
                      try {
                        final details = detailsController.text.trim();
                        if (AppRepository.isLive) {
                          final backend = AppRepository.supabase;
                          if (backend == null) {
                            throw StateError('The TABANG backend is unavailable.');
                          }
                          await backend.submitUserReport(
                            reportedUserId: _otherId(thread),
                            reason: reason!,
                            details: details.isEmpty ? null : details,
                            threadId: thread.id,
                          );
                        } else {
                          _repo.submitReport(
                            reporterId: widget.user.id,
                            reportedUserId: _otherId(thread),
                            reason: reason!,
                            details: details,
                            threadId: thread.id,
                          );
                        }
                        if (!dialogContext.mounted) return;
                        Navigator.pop(dialogContext, true);
                      } catch (submissionError) {
                        if (!dialogContext.mounted) return;
                        setDialogState(() {
                          submitting = false;
                          error = 'Report was not submitted. ${submissionError.toString()}';
                        });
                      }
                    },
              icon: submitting
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.flag_outlined, size: 15),
              label: const Text('Submit report'),
            ),
          ],
        ),
      ),
    );

    detailsController.dispose();
    if (submitted != true || !context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        TabangSnackBar(
          content: Text(
            'Report submitted against $other. Chapter staff will review it.',
          ),
        ),
      );
  }
}
