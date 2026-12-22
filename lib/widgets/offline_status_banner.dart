import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_repo.dart';
import '../core/offline_sync_service.dart';

class OfflineStatusBanner extends StatelessWidget {
  const OfflineStatusBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: OfflineSyncService.instance,
      builder: (context, _) {
        final offline = OfflineSyncService.instance;
        if (!AppRepository.isLive ||
            !offline.hasCheckedConnection ||
            (offline.isOnline &&
                offline.pendingCount == 0 &&
                offline.lastSyncError == null)) {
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
        return Material(
          color: bannerColor,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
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
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: foreground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Check connection',
                  onPressed: offline.isChecking
                      ? null
                      : () => unawaited(offline.checkNow(retryPending: true)),
                  icon: const Icon(Icons.refresh),
                  color: foreground,
                ),
              ],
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
