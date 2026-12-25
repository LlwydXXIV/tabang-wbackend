import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../../core/app_repo.dart';
import '../../core/models.dart';
import '../../theme.dart';
import '../../widgets/common.dart';

/// Owner-only inbox. Read notifications remain in the history.
class UserNotificationsPage extends StatefulWidget {
  const UserNotificationsPage({super.key, required this.user});
  final AppUser user;
  @override
  State<UserNotificationsPage> createState() => _UserNotificationsPageState();
}

class _UserNotificationsPageState extends State<UserNotificationsPage> {
  List<AppNotification> _items = const [];
  bool _loading = true;
  bool _markingAll = false;
  bool _inFlight = false;
  bool _reloadQueued = false;
  String? _error;
  Future<void> Function()? _detach;

  @override
  void initState() {
    super.initState();
    _watch();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant UserNotificationsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.user.id != widget.user.id) {
      final detach = _detach;
      _detach = null;
      if (detach != null) unawaited(detach());
      _items = const [];
      _watch();
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    final detach = _detach;
    if (detach != null) unawaited(detach());
    super.dispose();
  }

  void _watch() {
    if (!AppRepository.isLive) return;
    final backend = AppRepository.supabase;
    if (backend?.client == null) return;
    try {
      _detach = backend!.listenToNotifications(
        userId: widget.user.id,
        channelKey: 'user-notifications:${widget.user.id}:${identityHashCode(this)}',
        onChange: () {
          if (mounted) unawaited(_load());
        },
      );
    } catch (error) {
      debugPrint('Could not subscribe to notifications: $error');
    }
  }

  Future<void> _load() async {
    if (_inFlight) {
      _reloadQueued = true;
      return;
    }
    _inFlight = true;
    if (_items.isEmpty && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final backend = AppRepository.supabase;
      if (!AppRepository.isLive || backend == null) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error = 'Sign in to your TABANG account to view notifications.';
        });
      } else {
        final items = await backend.notificationsForUser(widget.user.id);
        if (!mounted) return;
        setState(() {
          _items = items;
          _loading = false;
          _error = null;
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load notifications: $error';
      });
    } finally {
      _inFlight = false;
      if (_reloadQueued && mounted) {
        _reloadQueued = false;
        unawaited(_load());
      }
    }
  }

  Future<void> _markRead(AppNotification item) async {
    if (item.isRead) return;
    final backend = AppRepository.supabase;
    if (backend == null) return;
    try {
      if (!await backend.markNotificationRead(item.id) || !mounted) return;
      setState(() {
        _items = [
          for (final current in _items)
            if (current.id == item.id)
              current.copyWith(readAt: DateTime.now())
            else
              current,
        ];
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not mark as read: $error')),
      );
    }
  }

  Future<void> _markAllRead() async {
    final unread = _items.where((item) => !item.isRead).toList(growable: false);
    final backend = AppRepository.supabase;
    if (unread.isEmpty || backend == null || _markingAll) return;
    setState(() => _markingAll = true);
    try {
      final changed = await backend.markNotificationsRead(
        unread.map((item) => item.id),
      );
      if (!mounted || changed == 0) return;
      final now = DateTime.now();
      final readIds = unread.map((item) => item.id).toSet();
      setState(() {
        _items = [
          for (final item in _items)
            readIds.contains(item.id) ? item.copyWith(readAt: now) : item,
        ];
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not update notifications: $error')),
      );
    } finally {
      if (mounted) setState(() => _markingAll = false);
    }
  }

  IconData _icon(String kind) => switch (kind) {
    'warning' => Icons.warning_amber_rounded,
    'system' => Icons.priority_high_rounded,
    'application' => Icons.assignment_turned_in_outlined,
    'message' => Icons.chat_bubble_outline,
    'request' => Icons.bloodtype_outlined,
    'response' => Icons.volunteer_activism_outlined,
    'drive' => Icons.event_outlined,
    _ => Icons.notifications_outlined,
  };

  Widget _section(String title, List<AppNotification> items) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(0, TabangSpace.md, 0, TabangSpace.sm),
          child: Row(
            children: [
              Text(title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: context.textColor)),
              const SizedBox(width: TabangSpace.sm),
              CountBadge(items.length),
            ],
          ),
        ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: TabangSpace.md),
            child: Text(
              title == 'Important' ? 'No important notifications yet.' : 'No general notifications yet.',
              style: TextStyle(fontSize: 12, color: context.textMuted),
            ),
          )
        else
          for (final item in items)
            Padding(
              padding: const EdgeInsets.only(bottom: TabangSpace.sm),
              child: SurfaceCard(
                onTap: item.isRead ? null : () => _markRead(item),
                padding: const EdgeInsets.all(TabangSpace.md),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: item.isImportant
                            ? TabangColors.crimson.withValues(alpha: 0.10)
                            : context.surfaceAlt,
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Icon(
                        _icon(item.kind),
                        size: 18,
                        color: item.isImportant ? TabangColors.crimson : context.textMuted,
                      ),
                    ),
                    const SizedBox(width: TabangSpace.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Text(
                                  item.title,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: item.isRead ? FontWeight.w600 : FontWeight.w800,
                                    color: context.textColor,
                                  ),
                                ),
                              ),
                              if (!item.isRead)
                                const StatusPill('New', tone: Tone.info, dense: true),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(item.body, style: TextStyle(fontSize: 12.5, height: 1.45, color: context.textMuted)),
                          const SizedBox(height: 6),
                          Text(formatRelative(item.createdAt), style: TextStyle(fontSize: 10.5, color: context.textMuted)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final important = _items.where((item) => item.isImportant).toList();
    final general = _items.where((item) => !item.isImportant).toList();
    final unread = _items.where((item) => !item.isRead).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(TabangSpace.lg, TabangSpace.md, TabangSpace.lg, TabangSpace.sm),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Notifications', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: context.textColor)),
                    const SizedBox(height: 3),
                    Text(
                      unread == 0
                          ? 'Your notification history.'
                          : unread == 1
                          ? '1 unread notification.'
                          : '$unread unread notifications.',
                      style: TextStyle(fontSize: 12, color: context.textMuted),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Refresh notifications',
                onPressed: _loading ? null : () => unawaited(_load()),
                icon: const Icon(Icons.refresh),
              ),
              IconButton(
                tooltip: 'Mark all as read',
                onPressed: unread == 0 || _markingAll ? null : _markAllRead,
                icon: _markingAll
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.done_all),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _items.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(TabangSpace.lg),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.notifications_off_outlined, size: 34, color: context.textMuted),
                            const SizedBox(height: TabangSpace.sm),
                            Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: context.textMuted)),
                            const SizedBox(height: TabangSpace.md),
                            OutlinedButton.icon(onPressed: () => unawaited(_load()), icon: const Icon(Icons.refresh), label: const Text('Retry')),
                          ],
                        ),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView(
                        padding: const EdgeInsets.all(TabangSpace.lg),
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          _section('Important', important),
                          const SizedBox(height: TabangSpace.md),
                          _section('General', general),
                          if (_error != null)
                            Padding(
                              padding: const EdgeInsets.only(top: TabangSpace.sm),
                              child: Text(_error!, style: const TextStyle(color: TabangColors.danger)),
                            ),
                        ],
                      ),
                    ),
        ),
      ],
    );
  }
}
