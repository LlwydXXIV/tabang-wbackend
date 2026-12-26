import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app_repo.dart';
import '../core/offline_sync_service.dart';

class OfflineStatusBanner extends StatefulWidget {
  const OfflineStatusBanner({super.key});

  @override
  State<OfflineStatusBanner> createState() => _OfflineStatusBannerState();
}

class _OfflineStatusBannerState extends State<OfflineStatusBanner> {
  static const _displayDuration = Duration(seconds: 10);
  static const _fadeDuration = Duration(milliseconds: 280);

  Timer? _dismissTimer;
  String? _statusKey;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    final offline = OfflineSyncService.instance;
    _statusKey = _currentStatusKey(offline);
    _visible = _statusKey != null;
    if (_visible && offline.isOnline) _scheduleDismiss();
    offline.addListener(_handleStatusChanged);
  }

  @override
  void dispose() {
    _dismissTimer?.cancel();
    OfflineSyncService.instance.removeListener(_handleStatusChanged);
    super.dispose();
  }

  String? _currentStatusKey(OfflineSyncService offline) {
    if (!AppRepository.isLive ||
        !offline.hasCheckedConnection ||
        (offline.isOnline &&
            offline.pendingCount == 0 &&
            offline.lastSyncError == null)) {
      return null;
    }

    return '${offline.isOnline}|${offline.pendingCount}|${offline.lastSyncError ?? ''}';
  }

  void _handleStatusChanged() {
    final nextKey = _currentStatusKey(OfflineSyncService.instance);
    if (nextKey == _statusKey) return;

    _statusKey = nextKey;
    _dismissTimer?.cancel();
    if (!mounted) return;

    setState(() => _visible = nextKey != null);
    if (nextKey != null && OfflineSyncService.instance.isOnline) {
      _scheduleDismiss();
    }
  }

  void _scheduleDismiss() {
    _dismissTimer?.cancel();
    // Keep the offline warning visible until a connection is restored.
    if (!OfflineSyncService.instance.isOnline) return;
    _dismissTimer = Timer(_displayDuration, () {
      if (!mounted) return;
      setState(() => _visible = false);
    });
  }

  void _showAgain() {
    _dismissTimer?.cancel();
    setState(() => _visible = true);
    _scheduleDismiss();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: OfflineSyncService.instance,
      builder: (context, _) {
        final offline = OfflineSyncService.instance;
        if (_currentStatusKey(offline) == null) {
          return const SizedBox.shrink();
        }

        final colors = Theme.of(context).colorScheme;
        final pending = offline.pendingCount;
        final bannerColor = offline.lastSyncError != null
            ? colors.errorContainer
            : offline.isOnline
            ? colors.surfaceContainerHigh
            : colors.secondaryContainer;
        final foreground = offline.lastSyncError != null
            ? colors.onErrorContainer
            : offline.isOnline
            ? colors.onSurface
            : colors.onSecondaryContainer;

        return AnimatedSize(
          key: const ValueKey('offlineStatusBannerViewport'),
          duration: _fadeDuration,
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: ClipRect(
            child: Align(
              alignment: Alignment.topCenter,
              heightFactor: _visible ? 1 : 0,
              child: AnimatedOpacity(
                duration: _fadeDuration,
                curve: Curves.easeOut,
                opacity: _visible ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !_visible,
                  child: ExcludeSemantics(
                    excluding: !_visible,
                    child: Material(
                      color: bannerColor,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 9,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              offline.lastSyncError != null
                                  ? Icons.sync_problem_outlined
                                  : offline.isOnline
                                  ? Icons.sync_outlined
                                  : Icons.cloud_off_outlined,
                              color: foreground,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                offline.lastSyncError != null
                                    ? 'Sync needs attention: ${offline.lastSyncError}'
                                    : offline.isOnline
                                    ? '$pending saved change(s) waiting to sync.'
                                    : pending == 0
                                    ? 'Offline — live data is hidden. The barangay map remains available.'
                                    : 'Offline — live data is hidden. $pending change(s) saved securely for sync.',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: foreground,
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Semantics(
                              label: 'Check connection',
                              button: true,
                              child: IconButton(
                                onPressed: offline.isChecking
                                    ? null
                                    : () {
                                        _showAgain();
                                        unawaited(
                                          offline.checkNow(retryPending: true),
                                        );
                                      },
                                icon: const Icon(Icons.refresh),
                                color: foreground,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Dialog for actions that cannot safely be replayed from a local queue.
Future<bool> showInternetRequiredDialog(
  BuildContext context, {
  required String action,
}) async {
  // Injected repositories used by widget tests have no real SupabaseClient;
  // their RPC/reader fakes are the backend for that test and must not be
  // blocked by a real network probe.
  final repository = AppRepository.supabase;
  if (repository != null && repository.client == null) return true;

  final offline = OfflineSyncService.instance;
  if (await offline.checkNow()) return true;

  if (!context.mounted) return false;
  final retry = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      icon: const Icon(Icons.wifi_off_outlined),
      title: const Text('Internet connection required'),
      content: Text(
        'To $action, TABANG needs to verify the live account and server state. '
        'Connect to the internet, then try again. This action has not been submitted.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(dialogContext, true),
          icon: const Icon(Icons.refresh),
          label: const Text('Retry connection'),
        ),
      ],
    ),
  );

  if (retry != true) return false;
  await offline.checkNow();
  return offline.isOnline;
}
