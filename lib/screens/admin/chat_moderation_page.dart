import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/app_repo.dart';
import '../../core/models.dart';
import '../../core/repository.dart';
import '../../theme.dart';
import '../../widgets/chapter_identity.dart';
import '../../widgets/common.dart';
import '../../widgets/illustrations.dart';

/// Chat moderation console.
///
/// Staff review flagged conversations, clear or escalate flags, mute threads
/// and reply to the official chapter thread. The previous build displayed
/// moderation data but every action was inert; these buttons mutate the shared
/// repository.
class ChatModerationPage extends StatefulWidget {
  const ChatModerationPage({
    super.key,
    required this.currentUser,
    this.embedded = false,
  });

  final AppUser currentUser;

  /// True when the page is a tab inside another workspace (Users), which
  /// supplies the surrounding padding and section switch.
  final bool embedded;

  @override
  State<ChatModerationPage> createState() => _ChatModerationPageState();
}

class _ChatModerationPageState extends State<ChatModerationPage> {
  final TabangRepository _repo = TabangRepository.instance;
  final TextEditingController _reply = TextEditingController();

  String? _selectedThreadId;
  bool _onlyFlagged = true;

  /// Warn and suspend live here rather than on the Users rows: this is the
  /// discipline surface, so staff find a person by typing their name.
  final TextEditingController _peopleSearch = TextEditingController();
  String _peopleQuery = '';

  List<ChatThread> _liveModerationThreads = const [];
  List<UserReport> _liveUserReports = const [];
  List<AppUser> _liveModerationUsers = const [];
  Map<String, AppNotification> _liveSuspensionReviews = const {};
  bool _liveModerationLoading = true;
  bool _liveModerationHasLoaded = false;
  String? _liveModerationError;
  bool _liveOnlyFlagged = true;
  final Set<String> _liveBusyIds = {};
  Future<void> Function()? _detachLiveModeration;
  Future<void> Function()? _detachSuspensionReviewNotifications;
  bool _liveModerationLoadInFlight = false;
  bool _liveModerationReloadQueued = false;

  @override
  void initState() {
    super.initState();
    if (!AppRepository.isLive) {
      _repo.addListener(_refresh);
    } else {
      final backend = AppRepository.supabase;
      if (backend != null) {
        try {
          _detachLiveModeration = backend.listenToModerationChanges(
            _queueLiveModerationReload,
          );
        } catch (error) {
          debugPrint('Could not subscribe to moderation updates: $error');
        }
        try {
          _detachSuspensionReviewNotifications =
              backend.listenToNotifications(
            userId: widget.currentUser.id,
            channelKey:
                'moderation-appeals:${widget.currentUser.id}:${identityHashCode(this)}',
            onChange: _queueLiveModerationReload,
          );
        } catch (error) {
          debugPrint(
            'Could not subscribe to suspension review messages: $error',
          );
        }
      }
      _loadLiveModeration();
    }
  }

  @override
  void dispose() {
    if (!AppRepository.isLive) _repo.removeListener(_refresh);
    final detach = _detachLiveModeration;
    _detachLiveModeration = null;
    if (detach != null) unawaited(detach());
    final detachAppeals = _detachSuspensionReviewNotifications;
    _detachSuspensionReviewNotifications = null;
    if (detachAppeals != null) unawaited(detachAppeals());
    _reply.dispose();
    _peopleSearch.dispose();
    super.dispose();
  }

  void _queueLiveModerationReload() {
    if (!mounted) return;
    if (_liveModerationLoadInFlight) {
      _liveModerationReloadQueued = true;
      return;
    }
    unawaited(_loadLiveModeration());
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  List<ChatThread> get _threads {
    var all = _repo.threads.where((thread) {
      if (thread.isGroup) {
        final groupName = (thread.groupName ?? '').trim().toLowerCase();
        return groupName != 'staff & admin' && groupName != 'faq & needs';
      }
      final aRole = _repo.userById(thread.participantAId)?.role;
      final bRole = _repo.userById(thread.participantBId)?.role;
      return !(aRole?.isAdminSide == true && bRole?.isAdminSide == true);
    }).toList();
    if (_onlyFlagged) {
      all = all.where((thread) => thread.hasFlaggedMessages).toList();
    }
    return [...all]..sort((a, b) {
      final aTime =
          a.lastMessage?.sentAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bTime =
          b.lastMessage?.sentAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bTime.compareTo(aTime);
    });
  }

  String _pairLabel(ChatThread thread) {
    final a = _repo.isChapterAccount(thread.participantAId)
        ? TabangRepository.chapterName
        : thread.participantAAlias;
    final b = _repo.isChapterAccount(thread.participantBId)
        ? TabangRepository.chapterName
        : thread.participantBAlias;
    return '$a ↔ $b';
  }

  bool _canReply(ChatThread thread) =>
      thread.participantAId == widget.currentUser.id ||
      thread.participantBId == widget.currentUser.id ||
      _repo.isChapterThread(thread);

  void _sendReply(ChatThread thread) {
    final text = _reply.text.trim();
    if (text.isEmpty || !_canReply(thread)) return;
    // If the signed-in operator is not a participant (for example an admin
    // answering a donor's registration thread), the reply goes out under the
    // official chapter identity rather than impersonating a person.
    final senderId =
        thread.participantAId == widget.currentUser.id ||
            thread.participantBId == widget.currentUser.id
        ? widget.currentUser.id
        : TabangRepository.chapterAccountId;
    _repo.sendMessage(thread.id, senderId, text);
    _reply.clear();
    setState(() {});
  }

  ChatThread? get _active {
    final threads = _threads;
    if (threads.isEmpty) return null;
    for (final t in threads) {
      if (t.id == _selectedThreadId) return t;
    }
    return threads.first;
  }

  Future<void> _loadLiveModeration() async {
    if (_liveModerationLoadInFlight) {
      _liveModerationReloadQueued = true;
      return;
    }
    final backend = AppRepository.supabase;
    if (backend == null) {
      if (!mounted) return;
      setState(() {
        _liveModerationLoading = false;
        _liveModerationError = 'The TABANG backend is unavailable.';
      });
      return;
    }

    _liveModerationLoadInFlight = true;
    setState(() {
      _liveModerationLoading = !_liveModerationHasLoaded;
      _liveModerationError = null;
    });
    try {
      final results = await Future.wait([
        backend.moderationThreads(),
        backend.moderationReports(),
        backend.getAllUsers(),
        backend.notificationsForUser(widget.currentUser.id, limit: 300),
      ]);
      if (!mounted) return;
      final users = results[2] as List<AppUser>;
      final reviews = <String, AppNotification>{};
      for (final notification in results[3] as List<AppNotification>) {
        if (notification.title == 'Suspension review requested' &&
            notification.entityTable == 'profiles' &&
            notification.entityId != null) {
          final current = reviews[notification.entityId!];
          if (current == null ||
              notification.createdAt.isAfter(current.createdAt)) {
            reviews[notification.entityId!] = notification;
          }
        }
      }
      final usersById = {for (final user in users) user.id: user};
      final communityThreads = (results[0] as List<ChatThread>)
          .where((thread) {
            if (thread.isGroup) {
              final groupName = (thread.groupName ?? '').trim().toLowerCase();
              return groupName != 'staff & admin' && groupName != 'faq & needs';
            }
            final aRole = usersById[thread.participantAId]?.role;
            final bRole = usersById[thread.participantBId]?.role;
            // Staff/admin direct messages belong in the internal workspace,
            // not the community moderation queue.
            return !(aRole?.isAdminSide == true && bRole?.isAdminSide == true);
          })
          .toList(growable: false);
      setState(() {
        _liveModerationThreads = communityThreads;
        _liveUserReports = results[1] as List<UserReport>;
        _liveModerationUsers = users;
        _liveSuspensionReviews = reviews;
        _liveModerationHasLoaded = true;
        _liveModerationLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _liveModerationLoading = false;
        _liveModerationError =
            'Could not load live moderation data. Check your staff access and connection.';
      });
    } finally {
      _liveModerationLoadInFlight = false;
      if (mounted && _liveModerationReloadQueued) {
        _liveModerationReloadQueued = false;
        unawaited(_loadLiveModeration());
      }
    }
  }

  AppUser? _liveUserById(String id) {
    for (final user in _liveModerationUsers) {
      if (user.id == id) return user;
    }
    return null;
  }

  Future<void> _liveSetMessageFlag(
    ChatMessage message,
    ModerationFlag flag,
  ) async {
    final backend = AppRepository.supabase;
    if (backend == null || _liveBusyIds.contains(message.id)) return;
    setState(() => _liveBusyIds.add(message.id));
    try {
      await backend.setChatMessageFlag(messageId: message.id, flag: flag);
      await _loadLiveModeration();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Could not update message moderation: $error'),
        ),
      );
    } finally {
      if (mounted) setState(() => _liveBusyIds.remove(message.id));
    }
  }

  Future<void> _liveToggleMute(ChatThread thread) async {
    final backend = AppRepository.supabase;
    if (backend == null || _liveBusyIds.contains(thread.id)) return;
    setState(() => _liveBusyIds.add(thread.id));
    try {
      await backend.setChatThreadMuted(
        threadId: thread.id,
        muted: !thread.isMuted,
      );
      await _loadLiveModeration();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Could not update conversation: $error'),
        ),
      );
    } finally {
      if (mounted) setState(() => _liveBusyIds.remove(thread.id));
    }
  }

  Future<void> _liveResolveReport(
    UserReport report,
    ReportStatus status,
  ) async {
    final backend = AppRepository.supabase;
    if (backend == null || _liveBusyIds.contains(report.id)) return;
    setState(() => _liveBusyIds.add(report.id));
    try {
      await backend.resolveUserReport(reportId: report.id, status: status);
      await _loadLiveModeration();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Could not update report: $error'),
        ),
      );
    } finally {
      if (mounted) setState(() => _liveBusyIds.remove(report.id));
    }
  }

  Future<void> _liveWarnUser(AppUser user, {String? initialReason}) async {
    if (user.id == widget.currentUser.id) return;
    if (user.role.isAdminSide && widget.currentUser.role != UserRole.admin) {
      return;
    }
    final controller = TextEditingController(text: initialReason ?? '');
    final reason = await showDialogAndWaitForTransition<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Warn ${user.alias}?'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'The user will see this explanation in their account standing. '
                'Describe the specific conduct and what needs to change.',
              ),
              const SizedBox(height: TabangSpace.md),
              TextField(
                controller: controller,
                autofocus: true,
                maxLines: 4,
                maxLength: 1000,
                decoration: const InputDecoration(
                  labelText: 'Warning message',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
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
              if (value.length < 5) return;
              Navigator.pop(dialogContext, value);
            },
            child: const Text('Issue warning'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (reason == null || reason.trim().length < 5 || !mounted) return;
    final backend = AppRepository.supabase;
    if (backend == null) return;
    try {
      await backend.warnUser(user.id, reason: reason.trim());
      await _loadLiveModeration();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Warning recorded for ${user.alias}.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Could not issue warning: $error'),
        ),
      );
    }
  }

  Future<void> _liveToggleSuspension(AppUser user) async {
    if (user.role.isAdminSide && widget.currentUser.role != UserRole.admin) {
      return;
    }
    if (user.id == widget.currentUser.id) return;
    final suspend = user.status != AccountStatus.suspended;
    final confirmed = await confirmAction(
      context,
      title: suspend ? 'Suspend ${user.alias}?' : 'Reinstate ${user.alias}?',
      message: suspend
          ? 'This account will lose access to TABANG. Its donor listing will also be removed.'
          : 'This account will regain access. Donor eligibility will still be checked separately.',
      confirmLabel: suspend ? 'Suspend account' : 'Reinstate account',
      destructive: suspend,
    );
    if (!confirmed || !mounted) return;
    final backend = AppRepository.supabase;
    if (backend == null) return;
    try {
      await backend.setAccountStatus(
        userId: user.id,
        status: suspend ? AccountStatus.suspended : AccountStatus.verified,
        reason: suspend ? 'Suspended after community moderation review.' : null,
      );
      await _loadLiveModeration();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text(
            suspend
                ? '${user.alias} was suspended.'
                : '${user.alias} was reinstated.',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Could not update account status: $error'),
        ),
      );
    }
  }

  Widget _liveModerationView(BuildContext context) {
    final threads = _liveModerationThreads.where((thread) {
      return !_liveOnlyFlagged || thread.hasFlaggedMessages;
    }).toList(growable: false);
    final openReports = _liveUserReports
        .where((report) => report.status == ReportStatus.open)
        .length;
    final reportsByUser = <String, List<UserReport>>{};
    for (final report in _liveUserReports) {
      reportsByUser.putIfAbsent(report.reportedUserId, () => []).add(report);
    }
    final flaggedCount = _liveModerationThreads.fold<int>(
      0,
      (count, thread) => count + thread.flaggedCount,
    );
    final query = _peopleQuery.trim().toLowerCase();
    final matchingUsers = query.isEmpty
        ? const <AppUser>[]
        : _liveModerationUsers.where((user) {
            return user.alias.toLowerCase().contains(query) ||
                user.fullName.toLowerCase().contains(query) ||
                user.email.toLowerCase().contains(query);
          }).take(8).toList(growable: false);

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
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            runSpacing: TabangSpace.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Community moderation',
                    style: TextStyle(
                      color: context.textColor,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Review reported accounts and flagged conversations.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: context.textMuted,
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: TabangSpace.sm,
                children: [
                  StatusPill(
                    '$flaggedCount flagged',
                    tone: flaggedCount > 0 ? Tone.warning : Tone.success,
                    dense: true,
                  ),
                  StatusPill(
                    '$openReports open reports',
                    tone: openReports > 0 ? Tone.warning : Tone.neutral,
                    dense: true,
                  ),
                  IconButton(
                    tooltip: 'Refresh moderation',
                    onPressed: _liveModerationLoadInFlight
                        ? null
                        : _loadLiveModeration,
                    icon: _liveModerationLoadInFlight
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (_liveModerationError != null && _liveModerationHasLoaded)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              TabangSpace.lg,
              TabangSpace.xs,
              TabangSpace.lg,
              TabangSpace.xs,
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.cloud_off_outlined,
                  color: TabangColors.danger,
                  size: 15,
                ),
                const SizedBox(width: TabangSpace.sm),
                Expanded(
                  child: Text(
                    _liveModerationError!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: context.textMuted,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _liveModerationLoadInFlight
                      ? null
                      : _loadLiveModeration,
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: TabangSpace.lg),
          child: TextField(
            controller: _peopleSearch,
            onChanged: (value) => setState(() => _peopleQuery = value),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: 'Find a community account to review',
              suffixIcon: _peopleQuery.isEmpty
                  ? null
                  : IconButton(
                      onPressed: () {
                        _peopleSearch.clear();
                        setState(() => _peopleQuery = '');
                      },
                      icon: const Icon(Icons.close),
                    ),
              isDense: true,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            TabangSpace.lg,
            TabangSpace.sm,
            TabangSpace.lg,
            TabangSpace.xs,
          ),
          child: Wrap(
            spacing: TabangSpace.sm,
            children: [
              FilterChip(
                label: const Text('Flagged conversations only'),
                selected: _liveOnlyFlagged,
                onSelected: (value) =>
                    setState(() => _liveOnlyFlagged = value),
              ),
            ],
          ),
        ),
        Expanded(
          child: _liveModerationLoading && !_liveModerationHasLoaded
              ? const Center(child: CircularProgressIndicator())
              : _liveModerationError != null && !_liveModerationHasLoaded
              ? Center(
                  child: EmptyState(
                    icon: Icons.cloud_off_outlined,
                    title: 'Moderation unavailable',
                    message: _liveModerationError!,
                    action: OutlinedButton.icon(
                      onPressed: _loadLiveModeration,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _loadLiveModeration,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(
                      TabangSpace.lg,
                      TabangSpace.sm,
                      TabangSpace.lg,
                      TabangSpace.lg,
                    ),
                    children: [
                      if (query.isNotEmpty) ...[
                        _liveSectionTitle('Matching accounts'),
                        if (matchingUsers.isEmpty)
                          const Text('No matching accounts.')
                        else
                          for (final user in matchingUsers)
                            _liveAccountRow(user),
                        const SizedBox(height: TabangSpace.lg),
                      ],
                      _liveSectionTitle('Flagged conversations'),
                      if (threads.isEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: TabangSpace.lg),
                          child: Text(
                            _liveOnlyFlagged
                                ? 'No flagged conversations need review.'
                                : 'There are no conversations to display.',
                            style: TextStyle(color: context.textMuted),
                          ),
                        )
                      else
                        for (final thread in threads)
                          _liveThreadCard(thread),
                      const SizedBox(height: TabangSpace.lg),
                      _liveSectionTitle('Reports about community accounts'),
                      if (_liveUserReports.isEmpty)
                        Text(
                          'No community user reports have been submitted.',
                          style: TextStyle(color: context.textMuted),
                        )
                      else
                        for (final reports in reportsByUser.values)
                          _liveReportCard(reports),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Widget _liveSectionTitle(String title) => Padding(
    padding: const EdgeInsets.only(bottom: TabangSpace.sm),
    child: Text(
      title,
      style: TextStyle(
        color: context.textColor,
        fontSize: 14,
        fontWeight: FontWeight.w800,
      ),
    ),
  );

  Widget _liveAccountRow(AppUser user) {
    final canModerate = user.id != widget.currentUser.id &&
        (!user.role.isAdminSide ||
            widget.currentUser.role == UserRole.admin);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: CircleAvatar(
        child: Text(
          user.alias.isEmpty ? '?' : user.alias.substring(0, 1).toUpperCase(),
        ),
      ),
      title: Text(user.fullName.isEmpty ? user.alias : user.fullName),
      subtitle: Row(
        children: [
          Expanded(
            child: Text(
              '${user.alias} · ${user.role.name} · ${user.status.label}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (_liveSuspensionReviews.containsKey(user.id))
            IconButton(
              tooltip: 'Read suspension appeal',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(
                minWidth: 32,
                minHeight: 32,
              ),
              onPressed: () => _showSuspensionReview(user),
              icon: const Icon(Icons.mark_chat_unread, size: 18),
            ),
        ],
      ),
      trailing: canModerate
          ? Wrap(
              spacing: 2,
              children: [
                IconButton(
                  tooltip: 'Issue warning',
                  onPressed: () => _liveWarnUser(user),
                  icon: const Icon(Icons.warning_amber_outlined),
                ),
                IconButton(
                  tooltip: user.status == AccountStatus.suspended
                      ? 'Reinstate account'
                      : 'Suspend account',
                  onPressed: () => _liveToggleSuspension(user),
                  icon: Icon(
                    user.status == AccountStatus.suspended
                        ? Icons.lock_open_outlined
                        : Icons.block_outlined,
                  ),
                ),
              ],
            )
          : const StatusPill('Admin account', dense: true),
    );
  }

  Widget _liveThreadCard(ChatThread thread) {
    final messages = thread.messages
        .where((message) => !_liveOnlyFlagged || message.flag != ModerationFlag.clean)
        .toList(growable: false)
        .reversed
        .take(8)
        .toList(growable: false);
    if (_liveOnlyFlagged && messages.isEmpty) return const SizedBox.shrink();
    final title = thread.isGroup
        ? (thread.groupName ?? 'Group conversation')
        : '${thread.participantAAlias} ↔ ${thread.participantBAlias}';
    final busy = _liveBusyIds.contains(thread.id);

    return Padding(
      padding: const EdgeInsets.only(bottom: TabangSpace.sm),
      child: SurfaceCard(
        padding: const EdgeInsets.all(TabangSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      color: context.textColor,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                StatusPill(
                  '${thread.flaggedCount} flagged',
                  tone: thread.hasFlaggedMessages ? Tone.warning : Tone.neutral,
                  dense: true,
                ),
                IconButton(
                  tooltip: thread.isMuted ? 'Unmute conversation' : 'Mute conversation',
                  onPressed: busy ? null : () => _liveToggleMute(thread),
                  icon: Icon(
                    thread.isMuted
                        ? Icons.volume_up_outlined
                        : Icons.volume_off_outlined,
                  ),
                ),
              ],
            ),
            for (final message in messages.take(8))
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: TabangSpace.sm),
                padding: const EdgeInsets.all(TabangSpace.sm),
                decoration: BoxDecoration(
                  color: context.surfaceAlt,
                  borderRadius: BorderRadius.circular(TabangRadius.sm),
                  border: Border.all(
                    color: message.flag == ModerationFlag.clean
                        ? context.border
                        : TabangColors.danger.withValues(alpha: 0.65),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: TabangSpace.sm,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Builder(
                          builder: (context) {
                            final sender = _liveUserById(message.senderId);
                            final displayName = sender == null || sender.fullName.trim().isEmpty
                                ? message.senderAlias
                                : sender.fullName;
                            return Text(
                              '$displayName · @${sender?.alias ?? message.senderAlias}',
                              style: TextStyle(
                                color: context.textColor,
                                fontWeight: FontWeight.w700,
                                fontSize: 11.5,
                              ),
                            );
                          },
                        ),
                        StatusPill(
                          message.flag.label,
                          tone: message.flag == ModerationFlag.clean
                              ? Tone.neutral
                              : Tone.danger,
                          dense: true,
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    SelectableText(
                      message.text,
                      style: TextStyle(
                        color: context.textColor,
                        fontSize: 12.5,
                        height: 1.45,
                      ),
                    ),
                    if (message.flagReason != null &&
                        message.flagReason!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Flag reason: ${message.flagReason!}',
                          style: TextStyle(
                            color: context.textMuted,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    if (message.flag != ModerationFlag.clean)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: _liveBusyIds.contains(message.id)
                              ? null
                              : () => _liveSetMessageFlag(
                                  message,
                                  ModerationFlag.clean,
                                ),
                          icon: const Icon(Icons.check_circle_outline, size: 15),
                          label: const Text('Clear flag'),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _showSuspensionReview(AppUser user) {
    final review = _liveSuspensionReviews[user.id];
    if (review == null) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.mark_chat_unread),
        title: Text('Appeal from @${user.alias}'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: SelectableText(review.body),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _liveReportCard(List<UserReport> reports) {
    if (reports.isEmpty) return const SizedBox.shrink();
    final report = reports.first;
    final reported = _liveUserById(report.reportedUserId);
    final openReports = reports
        .where((item) => item.status == ReportStatus.open)
        .toList(growable: false);
    final reportedName = reported == null || reported.fullName.trim().isEmpty
        ? report.reportedAlias
        : reported.fullName;
    final reportedUsername = reported?.alias.trim().isNotEmpty == true
        ? reported!.alias
        : report.reportedAlias;
    final canAct = reported != null &&
        reported.id != widget.currentUser.id &&
        (!reported.role.isAdminSide ||
            widget.currentUser.role == UserRole.admin);
    final busy = reports.any((item) => _liveBusyIds.contains(item.id));

    return Padding(
      padding: const EdgeInsets.only(bottom: TabangSpace.sm),
      child: SurfaceCard(
        padding: EdgeInsets.zero,
        child: ExpansionTile(
          key: PageStorageKey<String>('moderation-report-${report.reportedUserId}'),
          initiallyExpanded: false,
          tilePadding: const EdgeInsets.symmetric(
            horizontal: TabangSpace.md,
            vertical: TabangSpace.xs,
          ),
          childrenPadding: const EdgeInsets.fromLTRB(
            TabangSpace.md,
            0,
            TabangSpace.md,
            TabangSpace.md,
          ),
          title: Wrap(
            spacing: TabangSpace.sm,
            runSpacing: TabangSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                reportedName,
                style: TextStyle(
                  color: context.textColor,
                  fontWeight: FontWeight.w800,
                ),
              ),
              StatusPill('@$reportedUsername', tone: Tone.info, dense: true),
              if (reported != null && _liveSuspensionReviews.containsKey(reported.id))
                IconButton(
                  tooltip: 'Read suspension appeal',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _showSuspensionReview(reported),
                  icon: const Icon(Icons.mark_chat_unread, size: 18),
                ),
              StatusPill(
                '${openReports.length} open flag${openReports.length == 1 ? '' : 's'}',
                tone: openReports.length >= 3 ? Tone.danger : Tone.warning,
                dense: true,
              ),
              if (reported?.status == AccountStatus.suspended)
                const StatusPill('Suspended', tone: Tone.danger, dense: true),
            ],
          ),
          subtitle: reported == null
              ? null
              : Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${reported.stablePublicHandle} · ${reported.role.label} · ${reported.status.label}',
                    style: TextStyle(
                      color: context.textMuted,
                      fontSize: 11.5,
                    ),
                  ),
                ),
          children: [
            if (openReports.length >= 3)
              Padding(
                padding: const EdgeInsets.only(bottom: TabangSpace.sm),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Suspension threshold reached. Review the open flags before reinstating this account.',
                    style: const TextStyle(
                      color: TabangColors.danger,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Reports and flags',
                style: TextStyle(
                  color: context.textColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            const SizedBox(height: TabangSpace.xs),
            for (final item in reports) ...[
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: TabangSpace.xs),
                padding: const EdgeInsets.all(TabangSpace.sm),
                decoration: BoxDecoration(
                  color: context.surfaceAlt,
                  borderRadius: BorderRadius.circular(TabangRadius.sm),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: TabangSpace.sm,
                      runSpacing: 2,
                      children: [
                        Text(
                          'Reported by ${item.reporterAlias}',
                          style: TextStyle(
                            color: context.textColor,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        StatusPill(
                          item.status.label,
                          tone: item.status == ReportStatus.open
                              ? Tone.warning
                              : Tone.neutral,
                          dense: true,
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      item.reason,
                      style: TextStyle(color: context.textColor, fontSize: 12),
                    ),
                    if (item.details != null && item.details!.trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          item.details!,
                          style: TextStyle(
                            color: context.textMuted,
                            fontSize: 11.5,
                            height: 1.4,
                          ),
                        ),
                      ),
                    if (item.status == ReportStatus.open)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Wrap(
                          spacing: TabangSpace.xs,
                          children: [
                            TextButton(
                              onPressed: _liveBusyIds.contains(item.id)
                                  ? null
                                  : () => _liveResolveReport(
                                        item,
                                        ReportStatus.resolved,
                                      ),
                              child: const Text('Resolve'),
                            ),
                            TextButton(
                              onPressed: _liveBusyIds.contains(item.id)
                                  ? null
                                  : () => _liveResolveReport(
                                        item,
                                        ReportStatus.dismissed,
                                      ),
                              child: const Text('Dismiss'),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
            if (canAct) ...[
              const SizedBox(height: TabangSpace.xs),
              Wrap(
                spacing: TabangSpace.sm,
                runSpacing: TabangSpace.xs,
                children: [
                  TextButton.icon(
                    onPressed: () => _liveWarnUser(
                      reported,
                      initialReason:
                          'A community member submitted a report about your account.',
                    ),
                    icon: const Icon(Icons.warning_amber_outlined, size: 15),
                    label: const Text('Issue warning'),
                  ),
                  TextButton.icon(
                    onPressed: busy
                        ? null
                        : () => _liveToggleSuspension(reported),
                    icon: Icon(
                      reported.status == AccountStatus.suspended
                          ? Icons.lock_open_outlined
                          : Icons.block_outlined,
                      size: 15,
                    ),
                    label: Text(
                      reported.status == AccountStatus.suspended
                          ? 'Reinstate account'
                          : 'Suspend account',
                    ),
                  ),
                ],
              ),
            ],
            if (busy)
              const Padding(
                padding: EdgeInsets.only(top: TabangSpace.sm),
                child: LinearProgressIndicator(),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (AppRepository.isLive) return _liveModerationView(context);

    final threads = _threads;
    final active = _active;
    final flaggedTotal = _repo.threads.fold<int>(
      0,
      (sum, t) => sum + t.flaggedCount,
    );
    final openReports = _repo.reports
        .where((r) => r.status == ReportStatus.open)
        .length;

    // Phones: one pane at a time. Wide screens keep the list + detail split.
    final compact = MediaQuery.sizeOf(context).width < 860;
    if (compact && _selectedThreadId != null && active != null) {
      return _buildDetail(
        context,
        active,
        onBack: () => setState(() => _selectedThreadId = null),
      );
    }
    if (compact) {
      return _buildCompactList(context, threads, flaggedTotal, openReports);
    }

    return Row(
      children: [
        // Thread list
        Container(
          width: 320,
          decoration: BoxDecoration(
            color: context.surface,
            border: Border(right: BorderSide(color: context.border)),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(TabangSpace.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Moderation',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: context.textColor,
                            ),
                          ),
                        ),
                        StatusPill(
                          '$flaggedTotal flagged',
                          tone: flaggedTotal > 0 ? Tone.danger : Tone.success,
                          dense: true,
                        ),
                        const SizedBox(width: 2),
                        const HelpTip(
                          title: 'Moderation console',
                          message:
                              'Flags come from the keyword lists, not a hidden '
                              'AI judgement. Open a thread to see which phrase '
                              'matched, then clear the flag or escalate it to '
                              'a formal warning.\n\n'
                              'User reports carry the reporter\'s explanation. '
                              'Resolving a report records the outcome for both '
                              'sides; suspending removes the account from the '
                              'donor directory until it is reinstated.\n\n'
                              'Warnings are capped at three. Muting a thread '
                              'stops new messages without deleting history.',
                        ),
                      ],
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    // Wrap, not Row: inside the 320 px thread column the
                    // Keywords button could not fit beside the switch and
                    // overflowed. Wrapping drops it to its own line instead.
                    Wrap(
                      spacing: TabangSpace.sm,
                      runSpacing: TabangSpace.sm,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Flagged only',
                              style: TextStyle(
                                fontSize: 12,
                                color: context.textMuted,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Switch(
                              value: _onlyFlagged,
                              onChanged: (v) =>
                                  setState(() => _onlyFlagged = v),
                            ),
                          ],
                        ),
                        // The keyword lists used to be reachable only from the
                        // phone layout, so the button was simply missing on a
                        // desktop window.
                        OutlinedButton.icon(
                          onPressed: () => _showKeywordsDialog(context),
                          icon: const Icon(Icons.tag, size: 15),
                          label: const Text('Keywords'),
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    // Disciplining an account happens here: type a name to pull
                    // that person up with Warn and Suspend.
                    TextField(
                      controller: _peopleSearch,
                      onChanged: (value) =>
                          setState(() => _peopleQuery = value),
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        hintText: 'Find a person to warn or suspend',
                        isDense: true,
                        prefixIcon: const Icon(Icons.search, size: 16),
                        suffixIcon: _peopleQuery.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close, size: 15),
                                tooltip: 'Clear',
                                onPressed: () {
                                  _peopleSearch.clear();
                                  setState(() => _peopleQuery = '');
                                },
                              ),
                      ),
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () => _showReportsDialog(context),
                        icon: const Icon(Icons.flag_outlined, size: 14),
                        label: Text(
                          openReports == 0
                              ? 'User reports'
                              : 'User reports ($openReports)',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: context.border),
              Expanded(
                child: threads.isEmpty
                    ? const EmptyState(
                        art: TabangArt.messages,
                        title: 'No flagged conversations',
                        message: 'Nothing needs review right now.',
                      )
                    : ListView.builder(
                        itemCount: threads.length,
                        itemBuilder: (context, i) {
                          final thread = threads[i];
                          final selected = active?.id == thread.id;
                          return Material(
                            color: selected
                                ? (context.isDark
                                      ? const Color(0xFF3A1917)
                                      : TabangColors.crimsonSoft)
                                : Colors.transparent,
                            child: InkWell(
                              onTap: () =>
                                  setState(() => _selectedThreadId = thread.id),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: TabangSpace.lg,
                                  vertical: TabangSpace.md,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            _pairLabel(thread),
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: context.textColor,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        if (thread.hasFlaggedMessages)
                                          StatusPill(
                                            '${thread.flaggedCount}',
                                            tone: Tone.danger,
                                            dense: true,
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      thread.lastMessage?.text ?? 'No messages',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: context.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),

        // Detail
        Expanded(
          child: _peopleQuery.trim().isNotEmpty
              ? _buildPeopleResults(context)
              : active == null
              ? const EmptyState(
                  art: TabangArt.messages,
                  title: 'Select a conversation',
                  message:
                      'Flagged messages are highlighted in red with the reason '
                      'TABANG assigned automatically.',
                )
              : _buildDetail(context, active),
        ),
      ],
    );
  }

  /// People matching the moderation search, with the discipline actions.
  ///
  /// Warn and Suspend used to sit on every row of the Users page, where they
  /// were one mis-tap away from an unrelated account. They live here now, so
  /// the same page that shows the flagged history is the one that acts on it.
  Widget _buildPeopleResults(BuildContext context) {
    final query = _peopleQuery.trim().toLowerCase();
    final people =
        _repo.users
            .where(
              (user) =>
                  user.mapHandle.toLowerCase().contains(query) ||
                  user.fullName.toLowerCase().contains(query) ||
                  user.barangay.toLowerCase().contains(query),
            )
            .toList()
          ..sort((a, b) => a.mapHandle.compareTo(b.mapHandle));

    if (people.isEmpty) {
      return const EmptyState(
        art: TabangArt.search,
        title: 'No account matches',
        message: 'Search by alias, real name or barangay.',
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(TabangSpace.lg),
      itemCount: people.length,
      separatorBuilder: (_, _) => const SizedBox(height: TabangSpace.sm),
      itemBuilder: (context, index) {
        final user = people[index];
        final suspended = user.status == AccountStatus.suspended;
        return SurfaceCard(
          padding: const EdgeInsets.all(TabangSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${user.alias} · ${user.role.label}',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: context.textColor,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  StatusPill(user.status.label, dense: true),
                ],
              ),
              Text(
                '${user.fullName} · ${user.barangay} · '
                '${user.warningCount} warning'
                '${user.warningCount == 1 ? '' : 's'}',
                style: TextStyle(fontSize: 11.5, color: context.textMuted),
              ),
              const SizedBox(height: TabangSpace.sm),
              Wrap(
                spacing: TabangSpace.sm,
                children: [
                  if (!suspended)
                    OutlinedButton(
                      onPressed: () => _warnPerson(user),
                      child: const Text('Warn'),
                    ),
                  TextButton(
                    onPressed: () => _toggleSuspension(user),
                    child: Text(suspended ? 'Reinstate' : 'Suspend'),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _warnPerson(AppUser user, {String? initialReason}) async {
    final reason = TextEditingController(text: initialReason);
    String? error;
    final confirmed = await showDialogAndWaitForTransition<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text('Warn ${user.alias}?'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'The account holder sees your message at their next sign-in '
                  'and in Profile > Account standing. Explain what happened, '
                  'why it matters and what they should do differently. Three '
                  'warnings suspend the account automatically.',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: dialogContext.textMuted,
                  ),
                ),
                const SizedBox(height: TabangSpace.md),
                TextField(
                  controller: reason,
                  autofocus: true,
                  maxLines: 4,
                  onChanged: (_) {
                    if (error != null) setDialogState(() => error = null);
                  },
                  decoration: InputDecoration(
                    labelText: 'Warning message',
                    hintText:
                        'e.g. You missed a confirmed slot without messaging '
                        'the requester. Cancel at least 12 hours ahead.',
                    errorText: error,
                    isDense: true,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (reason.text.trim().isEmpty) {
                  setDialogState(
                    () =>
                        error = 'Enter the specific message the user will see.',
                  );
                  return;
                }
                Navigator.pop(dialogContext, true);
              },
              child: const Text('Issue warning'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) {
      reason.dispose();
      return;
    }
    final warningText = reason.text;
    reason.dispose();
    final warned = _repo.warnUser(
      user.id,
      reason: warningText,
      actorId: widget.currentUser.id,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(
          warned
              ? 'Warning recorded for ${user.alias}. They will see it at '
                    'their next sign-in and in Profile.'
              : 'That account cannot be warned.',
        ),

        action: warned
            ? SnackBarAction(
                label: 'Undo',
                onPressed: () => _repo.revokeWarning(
                  user.id,
                  actorId: widget.currentUser.id,
                ),
              )
            : null,
      ),
    );
  }

  Future<void> _toggleSuspension(AppUser user) async {
    final suspended = user.status == AccountStatus.suspended;
    final ok = await confirmAction(
      context,
      title: suspended ? 'Reinstate this account?' : 'Suspend this account?',
      message: suspended
          ? '${user.alias} regains access and reappears in the donor directory.'
          : '${user.alias} loses access and is removed from the donor '
                'directory immediately.',
      confirmLabel: suspended ? 'Reinstate' : 'Suspend',
      destructive: !suspended,
    );
    if (!ok || !mounted) return;
    _repo.setUserStatus(
      user.id,
      suspended ? AccountStatus.verified : AccountStatus.suspended,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(
          suspended
              ? '${user.alias} was reinstated.'
              : '${user.alias} was suspended.',
        ),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => _repo.setUserStatus(
            user.id,
            suspended ? AccountStatus.suspended : AccountStatus.verified,
          ),
        ),
      ),
    );
  }

  /// Single-column moderation list for phones.
  Widget _buildCompactList(
    BuildContext context,
    List<ChatThread> threads,
    int flaggedTotal,
    int openReports,
  ) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(TabangSpace.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Moderation',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: context.textColor,
                      ),
                    ),
                  ),
                  StatusPill(
                    '$flaggedTotal flagged',
                    tone: flaggedTotal > 0 ? Tone.danger : Tone.success,
                    dense: true,
                  ),
                  const SizedBox(width: 2),
                  const HelpTip(
                    title: 'Moderation console',
                    message:
                        'Flags come from the keyword lists, not a hidden AI '
                        'judgement. Open a thread to see which phrase matched, '
                        'then clear the flag or escalate it to a formal '
                        'warning.\n\n'
                        'User reports carry the reporter\'s explanation. '
                        'Resolving a report records the outcome for both '
                        'sides; suspending removes the account from the donor '
                        'directory until it is reinstated.\n\n'
                        'Warnings are capped at three. Muting a thread stops '
                        'new messages without deleting history.',
                  ),
                ],
              ),
              const SizedBox(height: TabangSpace.sm),
              Row(
                children: [
                  Text(
                    'Flagged only',
                    style: TextStyle(fontSize: 12, color: context.textMuted),
                  ),
                  const SizedBox(width: 6),
                  Switch(
                    value: _onlyFlagged,
                    onChanged: (v) => setState(() => _onlyFlagged = v),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              // Flags are keyword hits, not a hidden AI judgement. Staff can
              // see the exact phrases and extend the list.
              Text(
                'Flags come from the keyword lists below. Open a thread to '
                'see which phrase matched each message.',
                style: TextStyle(
                  fontSize: 11,
                  height: 1.4,
                  color: context.textMuted,
                ),
              ),
              const SizedBox(height: TabangSpace.sm),
              // Same person search as the desktop layout: type a name to warn
              // or suspend from the phone too.
              TextField(
                controller: _peopleSearch,
                onChanged: (value) => setState(() => _peopleQuery = value),
                style: const TextStyle(fontSize: 13),
                decoration: const InputDecoration(
                  hintText: 'Find a person to warn or suspend',
                  isDense: true,
                  prefixIcon: Icon(Icons.search, size: 16),
                ),
              ),
              const SizedBox(height: TabangSpace.sm),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _showReportsDialog(context),
                      icon: const Icon(Icons.flag_outlined, size: 14),
                      label: Text(
                        openReports == 0
                            ? 'User reports'
                            : 'User reports ($openReports)',
                      ),
                    ),
                  ),
                  const SizedBox(width: TabangSpace.sm),
                  OutlinedButton.icon(
                    onPressed: () => _showKeywordsDialog(context),
                    icon: const Icon(Icons.key_outlined, size: 14),
                    label: const Text('Keywords'),
                  ),
                ],
              ),
            ],
          ),
        ),
        Divider(height: 1, color: context.border),
        Expanded(
          child: _peopleQuery.trim().isNotEmpty
              ? _buildPeopleResults(context)
              : threads.isEmpty
              ? const EmptyState(
                  art: TabangArt.messages,
                  title: 'No flagged conversations',
                  message: 'Nothing needs review right now.',
                )
              : ListView.builder(
                  itemCount: threads.length,
                  itemBuilder: (context, i) {
                    final thread = threads[i];
                    return Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () =>
                            setState(() => _selectedThreadId = thread.id),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: TabangSpace.lg,
                            vertical: TabangSpace.md,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      _pairLabel(thread),
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: context.textColor,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (thread.hasFlaggedMessages)
                                    StatusPill(
                                      '${thread.flaggedCount}',
                                      tone: Tone.danger,
                                      dense: true,
                                    ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                thread.lastMessage?.text ?? 'No messages',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: context.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildDetail(
    BuildContext context,
    ChatThread thread, {
    VoidCallback? onBack,
  }) {
    return Column(
      children: [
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
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            _pairLabel(thread),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: context.textColor,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (_repo.isChapterThread(thread))
                          const Padding(
                            padding: EdgeInsets.only(left: 5),
                            child: VerifiedBadge(size: 14),
                          ),
                      ],
                    ),
                    Text(
                      'Room ${thread.id} · ${thread.messages.length} messages · '
                      '${thread.flaggedCount} flagged',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: context.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (onBack == null)
                OutlinedButton.icon(
                  onPressed: () =>
                      _repo.setThreadMuted(thread.id, !thread.isMuted),
                  icon: Icon(
                    thread.isMuted ? Icons.volume_up : Icons.volume_off,
                    size: 14,
                  ),
                  label: Text(thread.isMuted ? 'Unmute' : 'Mute'),
                )
              else
                IconButton(
                  tooltip: thread.isMuted ? 'Unmute' : 'Mute',
                  icon: Icon(
                    thread.isMuted
                        ? Icons.volume_up_outlined
                        : Icons.volume_off_outlined,
                    size: 18,
                  ),
                  onPressed: () =>
                      _repo.setThreadMuted(thread.id, !thread.isMuted),
                ),
            ],
          ),
        ),
        Expanded(
          child: Container(
            color: context.surfaceAlt,
            child: ListView(
              padding: EdgeInsets.all(
                MediaQuery.sizeOf(context).width < 600 ? 16 : TabangSpace.xl,
              ),
              children: thread.messages
                  .map((m) => _buildMessage(context, thread, m))
                  .toList(),
            ),
          ),
        ),
        // Staff reply box. Moderation used to be read-only, which left the
        // chapter support thread unanswered even though users could see it.
        if (_canReply(thread))
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: TabangSpace.xl,
              vertical: TabangSpace.sm,
            ),
            decoration: BoxDecoration(
              color: context.surface,
              border: Border(top: BorderSide(color: context.border)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _reply,
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      hintText: _repo.isChapterThread(thread)
                          ? 'Reply as the chapter…'
                          : 'Reply in this thread…',
                      isDense: true,
                    ),
                    onSubmitted: (_) => _sendReply(thread),
                  ),
                ),
                const SizedBox(width: TabangSpace.sm),
                IconButton(
                  tooltip: 'Send reply',
                  icon: const Icon(Icons.send, size: 18),
                  onPressed: () => _sendReply(thread),
                ),
              ],
            ),
          )
        else
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(TabangSpace.md),
            color: context.surfaceAlt,
            child: Text(
              'Read-only: this is a coordination thread between two community '
              'members. Staff can reply in chapter threads.',
              style: TextStyle(fontSize: 11.5, color: context.textMuted),
            ),
          ),
      ],
    );
  }

  Widget _buildMessage(
    BuildContext context,
    ChatThread thread,
    ChatMessage message,
  ) {
    final flagged = message.flag != ModerationFlag.clean;

    return Container(
      margin: const EdgeInsets.only(bottom: TabangSpace.md),
      padding: const EdgeInsets.all(TabangSpace.md),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(TabangRadius.sm),
        border: Border.all(
          color: flagged ? TabangColors.danger : context.border,
          width: flagged ? 1.4 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  message.senderId == TabangRepository.chapterAccountId
                      ? TabangRepository.chapterName
                      : message.senderId == 'system'
                      ? '${message.senderAlias} · system'
                      : message.senderAlias,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: context.textColor,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (message.senderId == TabangRepository.chapterAccountId)
                const Padding(
                  padding: EdgeInsets.only(left: 4),
                  child: VerifiedBadge(size: 13),
                ),
              const SizedBox(width: TabangSpace.sm),
              Text(
                formatRelative(message.sentAt),
                style: TextStyle(fontSize: 11, color: context.textMuted),
              ),
              const Spacer(),
              StatusPill(
                message.flag.label,
                tone: flagged ? Tone.danger : Tone.success,
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            message.text,
            style: TextStyle(
              fontSize: 12,
              height: 1.55,
              color: context.textColor,
            ),
          ),
          if (flagged && message.flagReason != null) ...[
            const SizedBox(height: 4),
            Text(
              'Matched keyword: “${message.flagReason}”',
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: TabangColors.danger,
              ),
            ),
          ],
          if (flagged) ...[
            const SizedBox(height: TabangSpace.sm),
            Wrap(
              spacing: TabangSpace.sm,
              runSpacing: 4,
              children: [
                TextButton.icon(
                  onPressed: () => _repo.flagMessage(
                    thread.id,
                    message.id,
                    ModerationFlag.clean,
                  ),
                  icon: const Icon(Icons.check, size: 13),
                  label: const Text('Clear flag'),
                ),
                TextButton.icon(
                  onPressed: () => _showEscalate(context, thread, message),
                  icon: const Icon(Icons.gavel, size: 13),
                  label: const Text('Escalate to warning'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// The classifier is transparent: staff see the exact phrases, can add
  /// their own, and can remove ones that cause noise.
  void _showKeywordsDialog(BuildContext context) {
    var flag = ModerationFlag.spam;
    final controller = TextEditingController();
    unawaited(
      showDialogAndWaitForTransition<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final keywords =
                TabangRepository.moderationKeywords[flag] ?? const [];
            return AlertDialog(
              title: const Text('Flag keywords'),
              content: SizedBox(
                width: 460,
                height: 420,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: TabangSpace.sm,
                      children: [
                        for (final option in [
                          ModerationFlag.spam,
                          ModerationFlag.inappropriate,
                        ])
                          ChoiceChip(
                            label: Text(option.label),
                            selected: flag == option,
                            onSelected: (_) =>
                                setDialogState(() => flag = option),
                          ),
                      ],
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    Text(
                      'New messages are flagged when they contain one of these '
                      'phrases (case-insensitive). The matched phrase is shown '
                      'beside the message so you can check it in context.',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.45,
                        color: dialogContext.textMuted,
                      ),
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    Expanded(
                      child: ListView(
                        children: [
                          for (final keyword in keywords)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                keyword,
                                style: const TextStyle(fontSize: 12.5),
                              ),
                              trailing: IconButton(
                                tooltip: 'Remove keyword',
                                icon: const Icon(Icons.close, size: 16),
                                onPressed: () {
                                  TabangRepository.instance
                                      .removeModerationKeyword(flag, keyword);
                                  setDialogState(() {});
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: controller,
                            decoration: const InputDecoration(
                              labelText: 'Add a phrase',
                              isDense: true,
                            ),
                            onSubmitted: (value) {
                              TabangRepository.instance.addModerationKeyword(
                                flag,
                                value,
                              );
                              controller.clear();
                              setDialogState(() {});
                            },
                          ),
                        ),
                        const SizedBox(width: TabangSpace.sm),
                        FilledButton(
                          onPressed: () {
                            TabangRepository.instance.addModerationKeyword(
                              flag,
                              controller.text,
                            );
                            controller.clear();
                            setDialogState(() {});
                          },
                          child: const Text('Add'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        ),
      ).whenComplete(controller.dispose),
    );
  }

  void _showReportsDialog(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final reports = _repo.reports;
          final reportsByUser = <String, List<UserReport>>{};
          for (final report in reports) {
            reportsByUser.putIfAbsent(report.reportedUserId, () => []).add(report);
          }
          final reportGroups = reportsByUser.values.toList(growable: false);
          return AlertDialog(
            title: Row(
              children: [
                const Expanded(child: Text('User reports')),
                StatusPill(
                  '${reports.where((r) => r.status == ReportStatus.open).length} open',
                  tone: reports.any((r) => r.status == ReportStatus.open)
                      ? Tone.warning
                      : Tone.success,
                  dense: true,
                ),
              ],
            ),
            content: SizedBox(
              width: 640,
              height: 460,
              child: reports.isEmpty
                  ? const EmptyState(
                      art: TabangArt.messages,
                      title: 'No reports',
                      message:
                          'No community member has reported a conversation.',
                    )
                  : ListView.separated(
                      itemCount: reportGroups.length,
                      separatorBuilder: (_, _) => const Divider(),
                      itemBuilder: (context, i) {
                        final group = reportGroups[i];
                        final first = group.first;
                        final openCount = group
                            .where((item) => item.status == ReportStatus.open)
                            .length;
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      first.reportedAlias,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                  StatusPill(
                                    '$openCount open flag${openCount == 1 ? '' : 's'}',
                                    tone: openCount >= 3
                                        ? Tone.danger
                                        : Tone.warning,
                                    dense: true,
                                  ),
                                ],
                              ),
                              const SizedBox(height: TabangSpace.sm),
                              for (final report in group) ...[
                                Container(
                                  width: double.infinity,
                                  margin: const EdgeInsets.only(
                                    bottom: TabangSpace.sm,
                                  ),
                                  padding: const EdgeInsets.all(TabangSpace.sm),
                                  decoration: BoxDecoration(
                                    color: context.surfaceAlt,
                                    borderRadius: BorderRadius.circular(
                                      TabangRadius.sm,
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              'Reported by ${report.reporterAlias}',
                                              style: const TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                          StatusPill(
                                            report.status.label,
                                            tone: report.status == ReportStatus.open
                                                ? Tone.warning
                                                : Tone.neutral,
                                            dense: true,
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        report.reason,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          height: 1.5,
                                        ),
                                      ),
                                      if (report.details != null &&
                                          report.details!.isNotEmpty) ...[
                                        const SizedBox(height: 6),
                                        Text(
                                          report.details!,
                                          style: TextStyle(
                                            fontSize: 12,
                                            height: 1.45,
                                            color: context.textMuted,
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 4),
                                      Text(
                                        '${report.id} · ${formatRelative(report.createdAt)}'
                                        '${report.threadId == null ? '' : ' · ${report.threadId}'}',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: context.textMuted,
                                        ),
                                      ),
                                      if (report.status == ReportStatus.open) ...[
                                        const SizedBox(height: TabangSpace.sm),
                                        Wrap(
                                          spacing: TabangSpace.sm,
                                          runSpacing: 4,
                                          children: [
                                            FilledButton.tonal(
                                              onPressed: () {
                                                _repo.resolveReport(
                                                  report.id,
                                                  ReportStatus.resolved,
                                                );
                                                setDialogState(() {});
                                                _showReportUndo(
                                                  context,
                                                  report.id,
                                                  'Report marked resolved.',
                                                );
                                              },
                                              child: const Text('Resolve'),
                                            ),
                                            TextButton.icon(
                                              onPressed: () => _escalateReport(report),
                                              icon: const Icon(
                                                Icons.report_gmailerrorred_outlined,
                                                size: 16,
                                              ),
                                              label: const Text('Issue warning'),
                                            ),
                                            TextButton.icon(
                                              onPressed: () => _suspendForReport(report),
                                              icon: const Icon(Icons.block, size: 16),
                                              label: const Text('Suspend'),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Undo affordance for a report decision: the report returns to the open
  /// queue, so a mis-tap never silently closes someone's report.
  void _showReportUndo(BuildContext context, String reportId, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(message),

        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => _repo.resolveReport(reportId, ReportStatus.open),
        ),
      ),
    );
  }

  /// Warns the reported account straight from its report row. Opens the same
  /// message-required warn dialog every other surface uses, so the account
  /// holder always gets a specific explanation.
  Future<void> _escalateReport(UserReport report) async {
    final user = _repo.userById(report.reportedUserId);
    if (user == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const TabangSnackBar(content: Text('That account no longer exists.')),
      );
      return;
    }
    await _warnPerson(
      user,
      // Prefill an explanation built from the report so staff can see and edit
      // it instead of writing from scratch.
      initialReason:
          'A community member reported your account: ${report.reason}. '
          'Please review the community rules in About & Help and avoid '
          'repeating it.',
    );
  }

  /// Suspends (or reinstates) the reported account, recording the report as the
  /// reason so the account's standing explains the action.
  Future<void> _suspendForReport(UserReport report) async {
    final user = _repo.userById(report.reportedUserId);
    if (user == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const TabangSnackBar(content: Text('That account no longer exists.')),
      );
      return;
    }
    final suspended = user.status != AccountStatus.suspended;
    final ok = await confirmAction(
      context,
      title: suspended ? 'Suspend ${user.alias}?' : 'Reinstate ${user.alias}?',
      message: suspended
          ? '${user.alias} loses access and is removed from the donor '
                'directory immediately.\n\nReport: ${report.reason}'
          : '${user.alias} regains access and reappears in the donor '
                'directory.',
      confirmLabel: suspended ? 'Suspend' : 'Reinstate',
      destructive: suspended,
    );
    if (!ok || !mounted) return;
    _repo.setUserStatus(
      user.id,
      suspended ? AccountStatus.suspended : AccountStatus.verified,
      reason: suspended ? 'Suspended after a report: ${report.reason}' : null,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(
          suspended
              ? '${user.alias} was suspended.'
              : '${user.alias} was reinstated.',
        ),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => _repo.setUserStatus(
            user.id,
            suspended ? AccountStatus.verified : AccountStatus.suspended,
          ),
        ),
      ),
    );
  }

  void _showEscalate(
    BuildContext context,
    ChatThread thread,
    ChatMessage message,
  ) {
    final sender = _repo.userById(message.senderId);
    final protectedSender =
        message.senderId == 'system' ||
        _repo.isChapterAccount(message.senderId) ||
        sender == null;

    // The automatic wording is offered as a starting point, prefilled and
    // editable, so staff can see exactly what the account holder will read
    // before it is issued instead of trusting a hidden template.
    final reason = TextEditingController(
      text:
          'A chat message you sent was flagged as inappropriate: '
          '"${message.text}". Keep conversations respectful and never ask for '
          'payment or personal details.',
    );
    String? error;

    unawaited(
        showDialogAndWaitForTransition<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: const Text('Escalate to warning'),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    message.senderId == 'system'
                        ? 'System notices cannot be warned. Clear the flag '
                              'instead.'
                        : _repo.isChapterAccount(message.senderId)
                        ? 'The official chapter account cannot be warned.'
                        : sender == null
                        ? 'This message was sent by an account that no longer '
                              'exists.'
                        : 'The account holder sees this message at their next '
                              'sign-in and in Profile > Account standing. Three '
                              'warnings suspend the account automatically.',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: dialogContext.textMuted,
                    ),
                  ),
                  if (!protectedSender) ...[
                    const SizedBox(height: TabangSpace.md),
                    TextField(
                      controller: reason,
                      autofocus: true,
                      maxLines: 4,
                      onChanged: (_) {
                        if (error != null) setDialogState(() => error = null);
                      },
                      decoration: InputDecoration(
                        labelText: 'Warning message',
                        helperText:
                            'Prefilled from the flagged message — edit it if '
                            'needed.',
                        errorText: error,
                        isDense: true,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel'),
              ),
              if (!protectedSender)
                FilledButton(
                  onPressed: () {
                    if (reason.text.trim().isEmpty) {
                      setDialogState(
                        () => error =
                            'Enter the specific message the user will see.',
                      );
                      return;
                    }
                    _repo.warnUser(
                      sender.id,
                      reason: reason.text,
                      actorId: widget.currentUser.id,
                    );
                    _repo.flagMessage(
                      thread.id,
                      message.id,
                      ModerationFlag.inappropriate,
                    );
                    Navigator.pop(dialogContext);
                    ScaffoldMessenger.of(context).showSnackBar(
                      TabangSnackBar(
                        content: Text('Warning recorded for ${sender.alias}.'),
                
                        action: SnackBarAction(
                          label: 'Undo',
                          onPressed: () => _repo.revokeWarning(
                            sender.id,
                            actorId: widget.currentUser.id,
                          ),
                        ),
                      ),
                    );
                  },
                  child: const Text('Issue warning'),
                ),
            ],
          ),
        ),
      ).whenComplete(reason.dispose),
    );
  }
}
