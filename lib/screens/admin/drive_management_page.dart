import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../core/app_repo.dart';
import '../../core/drive_permissions.dart';
import '../../core/models.dart';
import '../../core/repository.dart';
import '../../core/supabase/public_table_change_hub.dart';
import '../../core/supabase/supabase_repository.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/digos_vector_map.dart';
import '../../widgets/illustrations.dart';
import '../../widgets/layout.dart';
import '../../widgets/tabang_dropdown.dart';
import '../../widgets/offline_status_banner.dart';
import '../../core/offline_sync_service.dart';

/// Blood-drive management for the chapter.
///
/// Staff propose a drive; an admin approves or rejects it; an admin can cancel a
/// drive that is already scheduled. Only approved drives reach the donor-facing
/// surfaces, and every decision in here reports itself through a snackbar whose
/// Undo puts the drive back where it was — so a mis-tap never silently drops a
/// scheduled drive or publishes an unreviewed one.
class DriveManagementPage extends StatefulWidget {
  const DriveManagementPage({
    super.key,
    required this.currentUser,
    this.embedded = false,
  });

  final AppUser currentUser;

  /// Inside [OperationsWorkspacePage] the page supplies no header of its own.
  final bool embedded;

  @override
  State<DriveManagementPage> createState() => _DriveManagementPageState();
}

class _DriveManagementPageState extends State<DriveManagementPage> {
  final TabangRepository _repo = TabangRepository.instance;
  late final bool _liveMode;
  final Set<String> _busyDriveIds = {};
  List<BloodDrive> _liveDrives = const [];
  bool _liveLoadInProgress = false;
  bool _refreshAfterLoad = false;
  bool _submittingProposal = false;
  String? _liveLoadError;
  Timer? _liveRefreshTimer;
  PublicTableChangeSubscription? _driveSubscription;

  @override
  void initState() {
    super.initState();
    _liveMode = AppRepository.isLive;
    if (_liveMode) {
      OfflineSyncService.instance.addListener(_onBackendStatusChanged);
      _driveSubscription = AppRepository.supabase?.listenToPublicTables({
        'blood_drives_public',
      }, _scheduleLiveRefresh);
      unawaited(_loadLiveDrives());
    } else {
      _repo.addListener(_refresh);
    }
  }

  void _onBackendStatusChanged() {
    final offline = OfflineSyncService.instance;
    if (!mounted || !offline.hasCheckedConnection) return;
    if (!offline.isOnline) {
      setState(() {
        _liveDrives = const [];
        _liveLoadInProgress = false;
        _liveLoadError = 'Drive data is hidden while offline.';
      });
    } else {
      unawaited(_loadLiveDrives());
    }
  }

  @override
  void dispose() {
    if (_liveMode) {
      OfflineSyncService.instance.removeListener(_onBackendStatusChanged);
    }
    _driveSubscription?.cancel();
    _liveRefreshTimer?.cancel();
    _repo.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  List<BloodDrive> get _allDrives => _liveMode ? _liveDrives : _repo.allDrives;

  void _scheduleLiveRefresh(String _) {
    _liveRefreshTimer?.cancel();
    _liveRefreshTimer = Timer(const Duration(milliseconds: 180), () {
      if (mounted) unawaited(_loadLiveDrives(showLoading: false));
    });
  }

  Future<void> _loadLiveDrives({bool showLoading = true}) async {
    if (OfflineSyncService.instance.hasCheckedConnection &&
        !OfflineSyncService.instance.isOnline) {
      _onBackendStatusChanged();
      return;
    }
    final supabase = AppRepository.supabase;
    if (!mounted) return;
    if (supabase == null) {
      setState(() {
        _liveLoadError = 'Supabase is unavailable. Reconnect and retry.';
      });
      return;
    }
    if (_liveLoadInProgress) {
      _refreshAfterLoad = true;
      return;
    }

    _liveLoadInProgress = true;
    if (showLoading) {
      setState(() {
        _liveLoadError = null;
      });
    }

    try {
      final drives = await supabase.allDrives();
      if (!mounted ||
          (OfflineSyncService.instance.hasCheckedConnection &&
              !OfflineSyncService.instance.isOnline)) {
        _onBackendStatusChanged();
        return;
      }
      setState(() {
        _liveDrives = drives;
        _liveLoadError = null;
      });
    } catch (error, stackTrace) {
      debugPrint('Failed to load staff blood drives: $error');
      debugPrintStack(stackTrace: stackTrace);
      if (mounted) {
        setState(() {
          _liveLoadError = 'Could not load the drive list. Please retry.';
        });
      }
    } finally {
      _liveLoadInProgress = false;
      if (_refreshAfterLoad && mounted) {
        _refreshAfterLoad = false;
        unawaited(_loadLiveDrives(showLoading: false));
      }
    }
  }

  /// Only an admin approves, rejects or cancels a public drive.
  bool get _isAdmin => widget.currentUser.role == UserRole.admin;

  /// Staff and admins may upload a drive thumbnail independently of approval.
  bool get _canManageThumbnails =>
      _liveMode && canManageBloodDriveThumbnails(widget.currentUser.role);

  /// Chapter staff and admins may propose; only admins decide.
  bool get _canPropose => widget.currentUser.role.isAdminSide;

  @override
  Widget build(BuildContext context) {
    final pad = context.pagePadding;
    final allDrives = _allDrives;
    final pending = allDrives
        .where((d) => d.approval == DriveApproval.pending)
        .toList();
    final scheduled =
        allDrives.where((d) => d.approval == DriveApproval.approved).toList()
          ..sort((a, b) => a.startsAt.compareTo(b.startsAt));
    final cancelled = allDrives
        .where((d) => d.approval == DriveApproval.cancelled)
        .toList();
    final rejected = allDrives
        .where((d) => d.approval == DriveApproval.rejected)
        .toList();

    return SingleChildScrollView(
      padding: widget.embedded
          ? EdgeInsets.fromLTRB(pad.left, 0, pad.right, pad.bottom)
          : pad,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_liveMode && _liveLoadInProgress) const LinearProgressIndicator(),
          if (_liveLoadError != null) ...[
            SurfaceCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_liveLoadError!),
                  TextButton.icon(
                    onPressed: () => unawaited(_loadLiveDrives()),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: TabangSpace.md),
          ],
          if (!widget.embedded)
            PageHeader(
              title: 'Blood drives',
              subtitle: _isAdmin
                  ? 'Publish new drives directly, and review staff proposals.'
                  : 'Propose a drive for admin approval, then manage it once approved.',
              actions: [
                if (_canPropose)
                  FilledButton.icon(
                    onPressed: _submittingProposal
                        ? null
                        : () => _openAddDrive(),
                    icon: const Icon(Icons.add, size: 15),
                    label: const Text('Add drive'),
                  ),
                const HelpTip(
                  title: 'Drive approval',
                  message:
                      'Staff propose a drive; it stays Awaiting approval until '
                      'an admin approves it. Only approved drives reach the '
                      'donor Home page, drive list and map pins.\n\n'
                      'An admin can reject a proposal with a reason, or cancel '
                      'an approved drive if the venue falls through. Rejected '
                      'and cancelled drives stay here so they can be restored.',
                ),
              ],
            )
          else
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Propose a drive, then track it here until an admin '
                    'approves it.',
                    style: TextStyle(fontSize: 12.5, color: context.textMuted),
                  ),
                ),
                if (_canPropose)
                  FilledButton.icon(
                    onPressed: _submittingProposal
                        ? null
                        : () => _openAddDrive(),
                    icon: const Icon(Icons.add, size: 15),
                    label: const Text('Add drive'),
                  ),
                const SizedBox(width: TabangSpace.sm),
                const HelpTip(
                  title: 'Drive approval',
                  message:
                      'Staff propose a drive; it stays Awaiting approval until '
                      'an admin approves it. Only approved drives reach the '
                      'donor Home page, drive list and map pins.\n\n'
                      'An admin can reject a proposal with a reason, or cancel '
                      'an approved drive if the venue falls through. Rejected '
                      'and cancelled drives stay here so they can be restored.',
                ),
              ],
            ),
          const SizedBox(height: TabangSpace.lg),

          if (pending.isNotEmpty) ...[
            _sectionLabel(context, 'Awaiting approval'),
            for (final drive in pending) _pendingCard(context, drive),
            const SizedBox(height: TabangSpace.lg),
          ],

          _sectionLabel(context, 'Scheduled'),
          if (scheduled.isEmpty)
            const EmptyState(
              art: TabangArt.inventory,
              title: 'No drives scheduled',
              message:
                  'Approved drives appear here and on the donor Home page.',
            )
          else
            for (final drive in scheduled) _scheduledCard(context, drive),

          if (rejected.isNotEmpty) ...[
            const SizedBox(height: TabangSpace.lg),
            _sectionLabel(context, 'Rejected'),
            for (final drive in rejected) _rejectedCard(context, drive),
          ],

          if (cancelled.isNotEmpty) ...[
            const SizedBox(height: TabangSpace.lg),
            _sectionLabel(context, 'Cancelled'),
            for (final drive in cancelled) _cancelledCard(context, drive),
          ],
        ],
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: TabangSpace.sm),
      child: SectionLabel(text),
    );
  }

  // ------------------------------------------------------------------ cards

  Widget _pendingCard(BuildContext context, BloodDrive drive) {
    final proposer = _repo.userById(drive.proposedById ?? '');
    final busy = _busyDriveIds.contains(drive.id);
    return Padding(
      padding: const EdgeInsets.only(bottom: TabangSpace.sm),
      child: SurfaceCard(
        padding: const EdgeInsets.all(TabangSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _driveThumbnail(context, drive, allowActions: _canManageThumbnails, busy: busy),
            Row(
              children: [
                Expanded(child: _driveTitle(context, drive)),
                StatusPill(
                  drive.approval.label,
                  tone: Tone.warning,
                  dense: true,
                ),
              ],
            ),
            _driveFacts(context, drive),
            if (drive.description?.trim().isNotEmpty == true)
              Padding(
                padding: const EdgeInsets.only(top: TabangSpace.xs),
                child: Text(
                  drive.description!,
                  style: TextStyle(fontSize: 12, height: 1.4, color: context.textMuted),
                ),
              ),
            if (proposer != null)
              Text(
                'Proposed by ${proposer.alias}',
                style: TextStyle(fontSize: 11.5, color: context.textMuted),
              ),
            if (drive.reviewNote != null)
              Text(
                'Note: ${drive.reviewNote}',
                style: TextStyle(fontSize: 11.5, color: context.textMuted),
              ),
            const SizedBox(height: TabangSpace.sm),
            Wrap(
              spacing: TabangSpace.sm,
              runSpacing: TabangSpace.sm,
              children: [
                if (_isAdmin) ...[
                  FilledButton(
                    onPressed: busy ? null : () => _approve(drive),
                    child: const Text('Approve'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => _reject(drive),
                    child: const Text('Reject'),
                  ),
                ] else
                  Text(
                    'An admin must approve this before it is published.',
                    style: TextStyle(fontSize: 11.5, color: context.textMuted),
                  ),
                if (_canManageThumbnails)
                  TextButton.icon(
                    onPressed: busy ? null : () => _editDriveDescription(drive),
                    icon: const Icon(Icons.edit_outlined, size: 15),
                    label: const Text('Edit description'),
                  ),
                if (!_isAdmin &&
                    (_canPropose ||
                        drive.proposedById == widget.currentUser.id))
                  TextButton.icon(
                    onPressed: busy ? null : () => _withdraw(drive),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 38),
                      padding: const EdgeInsets.symmetric(
                        horizontal: TabangSpace.md,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.undo_outlined, size: 15),
                    label: const Text('Withdraw'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _scheduledCard(BuildContext context, BloodDrive drive) {
    final busy = _busyDriveIds.contains(drive.id);
    return Padding(
      padding: const EdgeInsets.only(bottom: TabangSpace.sm),
      child: SurfaceCard(
        padding: const EdgeInsets.all(TabangSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _driveThumbnail(context, drive, allowActions: _canManageThumbnails, busy: busy),
            Row(
              children: [
                Expanded(child: _driveTitle(context, drive)),
                StatusPill(
                  drive.status,
                  tone: drive.status == 'Ongoing' ? Tone.success : Tone.info,
                  dense: true,
                ),
              ],
            ),
            _driveFacts(context, drive),
            if (drive.description?.trim().isNotEmpty == true)
              Padding(
                padding: const EdgeInsets.only(top: TabangSpace.xs),
                child: Text(
                  drive.description!,
                  style: TextStyle(fontSize: 12, height: 1.4, color: context.textMuted),
                ),
              ),
            if (_canManageThumbnails || _isAdmin) ...[
              const SizedBox(height: TabangSpace.sm),
              Wrap(
                spacing: TabangSpace.sm,
                runSpacing: TabangSpace.sm,
                children: [
                  if (_canManageThumbnails)
                    TextButton.icon(
                      onPressed: busy ? null : () => _editDriveDescription(drive),
                      icon: const Icon(Icons.edit_outlined, size: 15),
                      label: const Text('Edit description'),
                    ),
                  if (_isAdmin)
                    TextButton.icon(
                      onPressed: busy ? null : () => _cancel(drive),
                      icon: const Icon(Icons.event_busy_outlined, size: 16),
                      label: const Text('Cancel drive'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _rejectedCard(BuildContext context, BloodDrive drive) {
    final busy = _busyDriveIds.contains(drive.id);
    return Padding(
      padding: const EdgeInsets.only(bottom: TabangSpace.sm),
      child: SurfaceCard(
        padding: const EdgeInsets.all(TabangSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _driveThumbnail(context, drive, allowActions: false, busy: busy),
            Row(
              children: [
                Expanded(child: _driveTitle(context, drive)),
                const StatusPill('Rejected', tone: Tone.danger, dense: true),
              ],
            ),
            if (drive.reviewNote != null)
              Text(
                drive.reviewNote!,
                style: TextStyle(fontSize: 11.5, color: context.textMuted),
              ),
            if (_isAdmin) ...[
              const SizedBox(height: TabangSpace.sm),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: busy ? null : () => _undoRejection(drive),
                  child: const Text('Back to the queue'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _cancelledCard(BuildContext context, BloodDrive drive) {
    final busy = _busyDriveIds.contains(drive.id);
    return Padding(
      padding: const EdgeInsets.only(bottom: TabangSpace.sm),
      child: SurfaceCard(
        padding: const EdgeInsets.all(TabangSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _driveThumbnail(context, drive, allowActions: false, busy: busy),
            Row(
              children: [
                Expanded(child: _driveTitle(context, drive)),
                const StatusPill('Cancelled', tone: Tone.neutral, dense: true),
              ],
            ),
            _driveFacts(context, drive),
            if (_isAdmin) ...[
              const SizedBox(height: TabangSpace.sm),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: busy ? null : () => _restore(drive),
                  child: const Text('Restore drive'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _driveThumbnail(
    BuildContext context,
    BloodDrive drive, {
    required bool allowActions,
    required bool busy,
  }) {
    final path = drive.photoAsset?.trim();
    final hasImage = path != null && path.isNotEmpty;
    final imageUrl = path == null || path.isEmpty || path.startsWith('assets/')
        ? null
        : AppRepository.supabase?.bloodDriveThumbnailUrl(path);

    Widget preview;
    if (path == null || path.isEmpty) {
      preview = Container(
        width: double.infinity,
        height: 148,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: context.surfaceAlt,
          borderRadius: BorderRadius.circular(TabangRadius.md),
          border: Border.all(color: context.border),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.image_not_supported_outlined, color: context.textMuted, size: 28),
            const SizedBox(height: 5),
            Text('No image', style: TextStyle(fontSize: 11.5, color: context.textMuted)),
          ],
        ),
      );
    } else {
      final Widget image = path.startsWith('assets/')
          ? Image.asset(
              path,
              width: double.infinity,
              height: 148,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const SizedBox(
                height: 148,
                child: Center(child: Text('Image preview unavailable')),
              ),
            )
          : imageUrl == null
          ? const SizedBox(
              height: 148,
              child: Center(child: Text('Image preview unavailable')),
            )
          : Image.network(
              imageUrl,
              width: double.infinity,
              height: 148,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const SizedBox(
                height: 148,
                child: Center(child: Text('Image preview unavailable')),
              ),
            );
      preview = ClipRRect(
        borderRadius: BorderRadius.circular(TabangRadius.md),
        child: SizedBox(width: double.infinity, height: 148, child: image),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: TabangSpace.sm),
      child: Stack(
        children: [
          preview,
          if (allowActions)
            Positioned(
              top: 6,
              right: 6,
              child: Material(
                color: context.surface.withValues(alpha: 0.94),
                borderRadius: BorderRadius.circular(TabangRadius.md),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: hasImage ? 'Replace thumbnail' : 'Import thumbnail',
                      visualDensity: VisualDensity.compact,
                      onPressed: busy ? null : () => _uploadThumbnail(drive),
                      icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                    ),
                    if (hasImage)
                      IconButton(
                        tooltip: 'Remove thumbnail',
                        visualDensity: VisualDensity.compact,
                        onPressed: busy ? null : () => _removeThumbnail(drive),
                        icon: const Icon(Icons.delete_outline, size: 18),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _driveTitle(BuildContext context, BloodDrive drive) {
    return Text(
      drive.title,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        color: context.textColor,
      ),
    );
  }

  Widget _driveFacts(BuildContext context, BloodDrive drive) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(
        '${drive.venue} · ${drive.barangay} · '
        '${formatDateTime(drive.startsAt)} to '
        '${formatDateTime(drive.endsAt)} · '
        '${drive.expectedDonors} expected',
        style: TextStyle(fontSize: 11.5, color: context.textMuted),
      ),
    );
  }

  // ---------------------------------------------------------------- actions

  Future<void> _uploadThumbnail(BloodDrive drive) async {
    if (!_canManageThumbnails || _busyDriveIds.contains(drive.id)) return;

    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
    );
    if (file == null || !mounted) return;

    final extension = (file.extension ??
            (file.name.contains('.') ? file.name.split('.').last : ''))
        .toLowerCase();
    if (!const {'jpg', 'jpeg', 'png', 'webp'}.contains(extension)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const TabangSnackBar(
          content: Text('Choose a JPG, PNG, or WebP thumbnail.'),
        ),
      );
      return;
    }

    late final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not read the image: $error')),
      );
      return;
    }
    if (!mounted) return;
    if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) {
      ScaffoldMessenger.of(context).showSnackBar(
        const TabangSnackBar(
          content: Text('Choose a non-empty image no larger than 5 MB.'),
        ),
      );
      return;
    }

    final useImage = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Preview drive thumbnail'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(TabangRadius.md),
                child: Image.memory(
                  bytes,
                  width: double.infinity,
                  height: 190,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const SizedBox(
                    height: 190,
                    child: Center(child: Text('Image preview unavailable')),
                  ),
                ),
              ),
              const SizedBox(height: TabangSpace.sm),
              Text(file.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: dialogContext.textMuted)),
              const SizedBox(height: 4),
              const Text('This image will replace the current public drive thumbnail.'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(dialogContext, true),
            icon: const Icon(Icons.check, size: 16),
            label: const Text('Use this thumbnail'),
          ),
        ],
      ),
    );
    if (useImage != true || !mounted) return;

    setState(() => _busyDriveIds.add(drive.id));
    String? uploadedPath;
    var attached = false;
    try {
      final supabase = AppRepository.supabase;
      if (supabase == null) {
        throw StateError('The connected drive service is unavailable.');
      }
      uploadedPath = await supabase.uploadBloodDriveThumbnail(
        driveId: drive.id,
        bytes: bytes,
        extension: extension,
      );
      await supabase.setBloodDriveThumbnail(
        driveId: drive.id,
        photoPath: uploadedPath,
      );
      attached = true;

      final oldPath = drive.photoAsset;
      if (oldPath != null &&
          oldPath.startsWith('blood-drive-thumbnails/') &&
          oldPath != uploadedPath) {
        try {
          await supabase.removeBloodDriveThumbnail(oldPath);
        } catch (cleanupError) {
          debugPrint(
            'Could not remove the previous drive thumbnail: $cleanupError',
          );
        }
      }

      await _loadLiveDrives(showLoading: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Thumbnail updated for "${drive.title}".'),
        ),
      );
    } catch (error) {
      if (uploadedPath != null && !attached) {
        try {
          await AppRepository.supabase?.removeBloodDriveThumbnail(uploadedPath);
        } catch (cleanupError) {
          debugPrint(
            'Could not clean up the unused drive thumbnail: $cleanupError',
          );
        }
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Could not update drive thumbnail: $error'),
        ),
      );
    } finally {
      if (mounted) setState(() => _busyDriveIds.remove(drive.id));
    }
  }

  Future<void> _editDriveDescription(BloodDrive drive) async {
    final controller = TextEditingController(text: drive.description ?? '');
    final next = await showDialog<String?>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Edit drive description'),
        content: SizedBox(
          width: 440,
          child: TextField(
            controller: controller,
            autofocus: true,
            minLines: 3,
            maxLines: 6,
            maxLength: 2000,
            decoration: const InputDecoration(
              labelText: 'Description',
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
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, ''),
            child: const Text('Clear'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (next == null || !mounted) return;
    final ok = await _runDriveAction(
      drive: drive,
      operation: 'update this drive description',
      liveAction: (supabase) => supabase.updateBloodDriveDescription(
        driveId: drive.id,
        description: next.isEmpty ? null : next,
      ),
      demoAction: () => _repo.updateBloodDriveDescription(
        drive.id,
        actorId: widget.currentUser.id,
        description: next.isEmpty ? null : next,
      ),
    );
    if (ok == true && mounted) {
      _report(context, next.isEmpty ? 'Drive description cleared.' : 'Drive description updated.');
    }
  }

  Future<void> _removeThumbnail(BloodDrive drive) async {
    if (!_canManageThumbnails ||
        drive.photoAsset == null ||
        _busyDriveIds.contains(drive.id)) {
      return;
    }

    final confirmed = await confirmAction(
      context,
      title: 'Remove drive thumbnail?',
      message: 'The drive will remain listed, but its image will be removed.',
      confirmLabel: 'Remove image',
    );
    if (!confirmed || !mounted) return;

    setState(() => _busyDriveIds.add(drive.id));
    try {
      final backend = AppRepository.supabase;
      if (backend == null) {
        throw StateError('The connected drive service is unavailable.');
      }
      final oldPath = drive.photoAsset!;
      final cleared = await backend.clearBloodDriveThumbnail(drive.id);
      if (!cleared) {
        // Realtime can refresh the card just before the user confirms the
        // removal. Treat an already-cleared row as success instead of showing
        // a Postgres-style "not changed" error from a stale card.
        await _loadLiveDrives(showLoading: false);
        final stillAttached = _allDrives.any(
          (item) => item.id == drive.id && item.photoAsset != null,
        );
        if (stillAttached) {
          throw StateError('The thumbnail is still attached. Refresh and retry.');
        }
      }
      try {
        await backend.removeBloodDriveThumbnail(oldPath);
      } catch (cleanupError) {
        debugPrint(
          'Drive thumbnail metadata was cleared, but storage cleanup failed: '
          '$cleanupError',
        );
      }
      await _loadLiveDrives(showLoading: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Thumbnail removed from "${drive.title}".')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not remove drive thumbnail: $error')),
      );
    } finally {
      if (mounted) setState(() => _busyDriveIds.remove(drive.id));
    }
  }

  Future<void> _approve(BloodDrive drive) async {
    if (!_isAdmin || _busyDriveIds.contains(drive.id)) return;
    final approvalDraft = await showDialog<_DriveApprovalDraft>(
      context: context,
      builder: (_) => _ApproveDriveDialog(
        drive: drive,
        allowThumbnail: _liveMode,
      ),
    );
    if (approvalDraft == null || !mounted) return;
    final approved = await _runDriveAction(
      drive: drive,
      operation: 'approve this drive',
      liveAction: (supabase) async {
        String? uploadedPhotoPath;
        try {
          if (approvalDraft.thumbnailBytes != null) {
            uploadedPhotoPath = await supabase.uploadBloodDriveThumbnail(
              driveId: drive.id,
              bytes: approvalDraft.thumbnailBytes!,
              extension: approvalDraft.thumbnailExtension!,
            );
          }
          return await supabase.approveDrive(
            drive.id,
            photoPath: uploadedPhotoPath,
          );
        } catch (error) {
          if (uploadedPhotoPath != null) {
            try {
              await supabase.removeBloodDriveThumbnail(uploadedPhotoPath);
            } catch (cleanupError) {
              debugPrint(
                'Could not clean up an unapproved drive thumbnail: '
                '$cleanupError',
              );
            }
          }
          rethrow;
        }
      },
      demoAction: () =>
          _repo.approveDrive(drive.id, actorId: widget.currentUser.id),
    );
    if (approved == null || !mounted) return;
    _report(
      context,
      approved
          ? '${drive.title} is scheduled.'
          : 'That drive is no longer pending.',
      undo: approved
          ? () => _runDriveAction(
              drive: drive,
              operation: 'undo this approval',
              liveAction: (supabase) => supabase.undoDriveApproval(drive.id),
              demoAction: () => _repo.undoDriveApproval(
                drive.id,
                actorId: widget.currentUser.id,
              ),
            )
          : null,
      undone: 'Approval undone; the drive is back in the queue.',
    );
  }

  Future<void> _reject(BloodDrive drive) async {
    final reason = TextEditingController();
    final confirmed = await showDialogAndWaitForTransition<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reject this drive?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'The proposer sees your reason.',
              style: TextStyle(fontSize: 12.5, color: dialogContext.textMuted),
            ),
            const SizedBox(height: TabangSpace.sm),
            TextField(
              controller: reason,
              autofocus: true,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Reason (optional)',
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Reject'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      reason.dispose();
      return;
    }
    final reasonText = reason.text;
    reason.dispose();
    final rejected = await _runDriveAction(
      drive: drive,
      operation: 'reject this drive',
      liveAction: (supabase) =>
          supabase.rejectDriveProposal(drive.id, reason: reasonText),
      demoAction: () => _repo.rejectDriveProposal(
        drive.id,
        actorId: widget.currentUser.id,
        reason: reasonText,
      ),
    );
    if (rejected == null || !mounted) return;
    _report(
      context,
      rejected
          ? '${drive.title} was rejected.'
          : 'That drive is no longer pending.',
      undo: rejected
          ? () => _runDriveAction(
              drive: drive,
              operation: 'undo this rejection',
              liveAction: (supabase) => supabase.undoDriveRejection(drive.id),
              demoAction: () => _repo.undoDriveRejection(
                drive.id,
                actorId: widget.currentUser.id,
              ),
            )
          : null,
      undone: 'Rejection undone; the drive is back in the queue.',
    );
  }

  Future<void> _cancel(BloodDrive drive) async {
    final reason = TextEditingController();
    final confirmed = await showDialogAndWaitForTransition<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Cancel this drive?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${drive.title} will be removed from donor listings. You can '
              'restore it later.',
              style: TextStyle(fontSize: 12.5, color: dialogContext.textMuted),
            ),
            const SizedBox(height: TabangSpace.sm),
            TextField(
              controller: reason,
              autofocus: true,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Reason (optional)',
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep drive'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Cancel drive'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      reason.dispose();
      return;
    }
    final reasonText = reason.text;
    reason.dispose();
    final cancelled = await _runDriveAction(
      drive: drive,
      operation: 'cancel this drive',
      liveAction: (supabase) =>
          supabase.cancelBloodDrive(drive.id, reason: reasonText),
      demoAction: () => _repo.cancelBloodDrive(
        drive.id,
        actorId: widget.currentUser.id,
        reason: reasonText,
      ),
    );
    if (cancelled == null || !mounted) return;
    _report(
      context,
      cancelled
          ? '${drive.title} was cancelled.'
          : 'That drive is not scheduled.',
      undo: cancelled
          ? () => _runDriveAction(
              drive: drive,
              operation: 'undo this cancellation',
              liveAction: (supabase) =>
                  supabase.undoDriveCancellation(drive.id),
              demoAction: () => _repo.undoDriveCancellation(
                drive.id,
                actorId: widget.currentUser.id,
              ),
            )
          : null,
      undone: 'Cancellation undone; the drive is scheduled again.',
    );
  }

  Future<void> _withdraw(BloodDrive drive) async {
    final ok = await confirmAction(
      context,
      title: 'Withdraw this proposal?',
      message: '${drive.title} will be removed from the approval queue.',
      confirmLabel: 'Withdraw',
      destructive: true,
    );
    if (!ok || !mounted) return;
    final withdrawn = await _runDriveAction(
      drive: drive,
      operation: 'withdraw this proposal',
      liveAction: (supabase) => supabase.withdrawDriveProposal(drive.id),
      demoAction: () =>
          _repo.withdrawDriveProposal(drive.id, actorId: widget.currentUser.id),
    );
    if (withdrawn == null || !mounted) return;
    _report(
      context,
      withdrawn ? 'Proposal withdrawn.' : 'That proposal cannot be withdrawn.',
    );
  }

  Future<void> _undoRejection(BloodDrive drive) async {
    final restored = await _runDriveAction(
      drive: drive,
      operation: 'reopen this drive',
      liveAction: (supabase) => supabase.undoDriveRejection(drive.id),
      demoAction: () =>
          _repo.undoDriveRejection(drive.id, actorId: widget.currentUser.id),
    );
    if (restored == false && mounted) {
      _showDriveError('That drive is no longer rejected. Refresh and retry.');
    }
  }

  Future<void> _restore(BloodDrive drive) async {
    final restored = await _runDriveAction(
      drive: drive,
      operation: 'restore this drive',
      liveAction: (supabase) => supabase.undoDriveCancellation(drive.id),
      demoAction: () =>
          _repo.undoDriveCancellation(drive.id, actorId: widget.currentUser.id),
    );
    if (restored == false && mounted) {
      _showDriveError('That drive is no longer cancelled. Refresh and retry.');
    }
  }

  Future<bool?> _runDriveAction({
    required BloodDrive drive,
    required String operation,
    required Future<BloodDrive> Function(SupabaseRepository) liveAction,
    required bool Function() demoAction,
  }) async {
    if (!mounted || _busyDriveIds.contains(drive.id)) return null;
    setState(() => _busyDriveIds.add(drive.id));
    try {
      if (_liveMode) {
        if (!await showInternetRequiredDialog(
          context,
          action: operation,
        )) {
          return null;
        }
        final supabase = AppRepository.supabase;
        if (supabase == null) throw StateError('Supabase is unavailable.');
        await liveAction(supabase);
        await _loadLiveDrives(showLoading: false);
        return true;
      }
      return demoAction();
    } catch (error, stackTrace) {
      debugPrint('Failed to $operation: $error');
      debugPrintStack(stackTrace: stackTrace);
      if (mounted) {
        _showDriveError('Could not $operation. Refresh and try again.');
      }
      return null;
    } finally {
      if (mounted) setState(() => _busyDriveIds.remove(drive.id));
    }
  }

  void _showDriveError(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(TabangSnackBar(content: Text(message)));
  }

  /// Reports the outcome of a decision and, when it worked, offers Undo.
  void _report(
    BuildContext context,
    String message, {
    Future<bool?> Function()? undo,
    String? undone,
  }) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      TabangSnackBar(
        content: Text(message),
        action: undo == null
            ? null
            : SnackBarAction(
                label: 'Undo',
                onPressed: () =>
                    unawaited(_completeUndo(undo, undone, messenger)),
              ),
      ),
    );
  }

  Future<void> _completeUndo(
    Future<bool?> Function() undo,
    String? undone,
    ScaffoldMessengerState messenger,
  ) async {
    final result = await undo();
    if (!mounted || !messenger.mounted || result == null) return;
    messenger.showSnackBar(
      TabangSnackBar(
        content: Text(
          result
              ? (undone ?? 'Drive action undone.')
              : 'That action is no longer available.',
        ),
      ),
    );
  }

  Future<void> _openAddDrive() {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => _AddDriveDialog(
        onSubmit: _submitDriveDraft,
        adminPublishing: _isAdmin,
      ),
    );
  }

  Future<bool> _submitDriveDraft(_DriveDraft draft) async {
    if (!mounted || _submittingProposal) return false;

    if (_isAdmin) {
      final confirmed = await confirmAction(
        context,
        title: 'Upload this blood drive?',
        message:
            'This drive will be published directly to recipient and donor Home pages. Confirm that the details and thumbnail preview are correct.',
        confirmLabel: 'Upload and publish',
      );
      if (!confirmed || !mounted) return false;
    }

    if (_liveMode &&
        !await showInternetRequiredDialog(
          context,
          action: _isAdmin
              ? 'upload and publish a blood drive'
              : 'submit a blood-drive proposal for admin approval',
        )) {
      return false;
    }
    setState(() => _submittingProposal = true);
    try {
      final BloodDrive? drive;
      if (_liveMode) {
        final supabase = AppRepository.supabase;
        if (supabase == null) throw StateError('Supabase is unavailable.');
        drive = await supabase.proposeBloodDrive(
          title: draft.title,
          venue: draft.venue,
          barangay: draft.barangay,
          startsAt: draft.startsAt,
          endsAt: draft.endsAt,
          expectedDonors: draft.expectedDonors,
          lat: draft.lat,
          lng: draft.lng,
          note: draft.note,
          description: draft.description,
        );
      } else {
        drive = _repo.proposeBloodDrive(
          actorId: widget.currentUser.id,
          title: draft.title,
          venue: draft.venue,
          barangay: draft.barangay,
          startsAt: draft.startsAt,
          endsAt: draft.endsAt,
          expectedDonors: draft.expectedDonors,
          lat: draft.lat,
          lng: draft.lng,
          note: draft.note,
          description: draft.description,
        );
      }
      final submittedDrive = drive;
      if (submittedDrive == null || !mounted) return false;

      var thumbnailWarning = false;
      if (_liveMode && _isAdmin) {
        final backend = AppRepository.supabase;
        if (backend == null) throw StateError('Supabase is unavailable.');
        String? uploadedPath;
        try {
          if (draft.thumbnailBytes != null) {
            uploadedPath = await backend.uploadBloodDriveThumbnail(
              driveId: submittedDrive.id,
              bytes: draft.thumbnailBytes!,
              extension: draft.thumbnailExtension!,
            );
          }
          await backend.approveDrive(
            submittedDrive.id,
            photoPath: uploadedPath,
          );
        } catch (error, stackTrace) {
          debugPrint('Could not publish admin-created blood drive: $error');
          debugPrintStack(stackTrace: stackTrace);
          if (uploadedPath != null) {
            try {
              await AppRepository.supabase?.removeBloodDriveThumbnail(uploadedPath);
            } catch (cleanupError) {
              debugPrint('Could not clean up uncommitted drive image: $cleanupError');
            }
          }
          try {
            await backend.withdrawDriveProposal(submittedDrive.id);
          } catch (cleanupError) {
            debugPrint('Could not withdraw failed admin-created drive: $cleanupError');
          }
          rethrow;
        }
      } else if (!_liveMode && _isAdmin) {
        if (!_repo.approveDrive(
          submittedDrive.id,
          actorId: widget.currentUser.id,
        )) {
          throw StateError('The admin-created drive could not be published.');
        }
      } else if (_liveMode && draft.thumbnailBytes != null) {
        String? uploadedPath;
        try {
          final backend = AppRepository.supabase;
          if (backend == null) throw StateError('Supabase is unavailable.');
          uploadedPath = await backend.uploadBloodDriveThumbnail(
            driveId: submittedDrive.id,
            bytes: draft.thumbnailBytes!,
            extension: draft.thumbnailExtension!,
          );
          await backend.setBloodDriveThumbnail(
            driveId: submittedDrive.id,
            photoPath: uploadedPath,
          );
        } catch (error, stackTrace) {
          debugPrint('Could not attach proposed-drive thumbnail: $error');
          debugPrintStack(stackTrace: stackTrace);
          thumbnailWarning = true;
          if (uploadedPath != null) {
            try {
              await AppRepository.supabase?.removeBloodDriveThumbnail(uploadedPath);
            } catch (cleanupError) {
              debugPrint('Could not clean up proposed-drive thumbnail: $cleanupError');
            }
          }
        }
      }

      if (_liveMode) {
        await _loadLiveDrives(showLoading: false);
      }
      if (!mounted) return false;

      _report(
        context,
        _isAdmin
            ? '${submittedDrive.title} was published directly to the recipient and donor Home pages.'
                '${thumbnailWarning ? ' The drive was published, but its thumbnail could not be attached.' : ''}'
            : '${submittedDrive.title} was sent for admin approval.'
                '${thumbnailWarning ? ' The proposal was saved, but its thumbnail could not be attached.' : ''}',
        undo: () => _runDriveAction(
          drive: submittedDrive,
          operation: _isAdmin ? 'unpublish this drive' : 'withdraw this proposal',
          liveAction: (supabase) => _isAdmin
              ? supabase.undoDriveApproval(submittedDrive.id)
              : supabase.withdrawDriveProposal(submittedDrive.id),
          demoAction: () => _isAdmin
              ? _repo.undoDriveApproval(
                  submittedDrive.id,
                  actorId: widget.currentUser.id,
                )
              : _repo.withdrawDriveProposal(
                  submittedDrive.id,
                  actorId: widget.currentUser.id,
                ),
        ),
        undone: _isAdmin ? 'Drive unpublished.' : 'Proposal withdrawn.',
      );
      return true;
    } catch (error, stackTrace) {
      debugPrint('Failed to propose a blood drive: $error');
      debugPrintStack(stackTrace: stackTrace);
      rethrow;
    } finally {
      if (mounted) setState(() => _submittingProposal = false);
    }
  }
}

/// The optional image selected by an administrator while approving a drive.
class _DriveApprovalDraft {
  const _DriveApprovalDraft({
    this.thumbnailBytes,
    this.thumbnailExtension,
  });

  final Uint8List? thumbnailBytes;
  final String? thumbnailExtension;
}

/// Admin approval dialog. Thumbnail selection is intentionally absent from the
/// staff proposal form so only an administrator can add the public event image.
class _ApproveDriveDialog extends StatefulWidget {
  const _ApproveDriveDialog({
    required this.drive,
    required this.allowThumbnail,
  });

  final BloodDrive drive;
  final bool allowThumbnail;

  @override
  State<_ApproveDriveDialog> createState() => _ApproveDriveDialogState();
}

class _ApproveDriveDialogState extends State<_ApproveDriveDialog> {
  static const int _maxThumbnailBytes = 5 * 1024 * 1024;

  Uint8List? _thumbnailBytes;
  String? _thumbnailExtension;
  String? _thumbnailName;
  String? _selectionError;

  Future<void> _pickThumbnail() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
    );
    if (file == null || !mounted) return;
    final extension = (file.extension ??
            (file.name.contains('.') ? file.name.split('.').last : ''))
        .toLowerCase();
    if (!const {'jpg', 'jpeg', 'png', 'webp'}.contains(extension)) {
      setState(() {
        _selectionError = 'Choose a JPG, PNG, or WebP image.';
      });
      return;
    }

    late final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _selectionError = 'The selected image could not be read. Try another file.';
      });
      return;
    }
    if (!mounted) return;
    if (bytes.isEmpty) {
      setState(() {
        _selectionError = 'The selected image is empty. Choose another file.';
      });
      return;
    }
    if (bytes.length > _maxThumbnailBytes) {
      setState(() {
        _selectionError = 'The image must be 5 MB or smaller.';
      });
      return;
    }

    setState(() {
      _thumbnailBytes = bytes;
      _thumbnailExtension = extension;
      _thumbnailName = file.name;
      _selectionError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Approve blood drive'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.drive.title,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: TabangSpace.xs),
              Text(
                'Approving publishes this drive to the donor Home page and map.',
                style: TextStyle(fontSize: 12.5, color: context.textMuted),
              ),
              if (widget.allowThumbnail && widget.drive.photoAsset == null) ...[
                const SizedBox(height: TabangSpace.lg),
                Text(
                  'Event thumbnail (optional)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: context.textColor,
                  ),
                ),
                const SizedBox(height: TabangSpace.xs),
                Text(
                  'Only an administrator can add this image. JPG, PNG, or WebP · up to 5 MB.',
                  style: TextStyle(fontSize: 11.5, color: context.textMuted),
                ),
                const SizedBox(height: TabangSpace.sm),
                if (_thumbnailBytes != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(TabangRadius.md),
                    child: Image.memory(
                      _thumbnailBytes!,
                      width: double.infinity,
                      height: 150,
                      fit: BoxFit.cover,
                    ),
                  )
                else
                  Container(
                    height: 116,
                    width: double.infinity,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: context.surfaceAlt,
                      border: Border.all(color: context.border),
                      borderRadius: BorderRadius.circular(TabangRadius.md),
                    ),
                    child: Icon(
                      Icons.image_outlined,
                      size: 34,
                      color: context.textMuted,
                    ),
                  ),
                const SizedBox(height: TabangSpace.sm),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _thumbnailName ?? 'No thumbnail selected',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: context.textMuted,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _pickThumbnail,
                      icon: Icon(
                        _thumbnailBytes == null
                            ? Icons.add_photo_alternate_outlined
                            : Icons.change_circle_outlined,
                        size: 16,
                      ),
                      label: Text(
                        _thumbnailBytes == null ? 'Choose image' : 'Replace',
                      ),
                    ),
                    if (_thumbnailBytes != null)
                      IconButton(
                        tooltip: 'Remove thumbnail',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(() {
                          _thumbnailBytes = null;
                          _thumbnailExtension = null;
                          _thumbnailName = null;
                          _selectionError = null;
                        }),
                        icon: const Icon(Icons.close, size: 17),
                      ),
                  ],
                ),
                if (_selectionError != null) ...[
                  const SizedBox(height: TabangSpace.xs),
                  Text(
                    _selectionError!,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ] else if (widget.drive.photoAsset != null) ...[
                const SizedBox(height: TabangSpace.md),
                Builder(
                  builder: (context) {
                    final path = widget.drive.photoAsset!;
                    final imageUrl = path.startsWith('assets/')
                        ? null
                        : AppRepository.supabase?.bloodDriveThumbnailUrl(path);
                    final Widget preview;
                    if (path.startsWith('assets/')) {
                      preview = Image.asset(
                        path,
                        width: double.infinity,
                        height: 150,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const SizedBox(
                          height: 150,
                          child: Center(
                            child: Text('Existing thumbnail preview unavailable'),
                          ),
                        ),
                      );
                    } else if (imageUrl != null && imageUrl.isNotEmpty) {
                      preview = Image.network(
                        imageUrl,
                        width: double.infinity,
                        height: 150,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const SizedBox(
                          height: 150,
                          child: Center(
                            child: Text('Existing thumbnail preview unavailable'),
                          ),
                        ),
                      );
                    } else {
                      preview = const SizedBox(
                        height: 150,
                        child: Center(
                          child: Text('Connect to preview the existing thumbnail'),
                        ),
                      );
                    }
                    return ClipRRect(
                      borderRadius: BorderRadius.circular(TabangRadius.md),
                      child: preview,
                    );
                  },
                ),
                const SizedBox(height: TabangSpace.sm),
                Text(
                  'The staff-uploaded thumbnail is already attached. It will be reused when you approve this drive; no second upload is needed.',
                  style: TextStyle(fontSize: 11.5, color: context.textMuted),
                ),
              ] else ...[
                const SizedBox(height: TabangSpace.md),
                Text(
                  'Thumbnail uploads require the connected chapter storage.',
                  style: TextStyle(fontSize: 11.5, color: context.textMuted),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(
            context,
            _DriveApprovalDraft(
              thumbnailBytes: _thumbnailBytes,
              thumbnailExtension: _thumbnailExtension,
            ),
          ),
          icon: const Icon(Icons.check, size: 16),
          label: const Text('Approve drive'),
        ),
      ],
    );
  }
}

/// What the add-drive form produces.
class _DriveDraft {
  const _DriveDraft({
    required this.title,
    required this.venue,
    required this.barangay,
    required this.startsAt,
    required this.endsAt,
    required this.expectedDonors,
    this.lat,
    this.lng,
    this.note,
    this.description,
    this.thumbnailBytes,
    this.thumbnailExtension,
    this.thumbnailName,
  });

  final String title;
  final String venue;
  final String barangay;
  final DateTime startsAt;
  final DateTime endsAt;
  final int expectedDonors;

  /// True OSM coordinates of the pinned venue, when the proposer placed it on
  /// the map. Null falls back to the barangay centroid.
  final double? lat;
  final double? lng;
  final String? note;
  final String? description;
  final Uint8List? thumbnailBytes;
  final String? thumbnailExtension;
  final String? thumbnailName;
}

/// Venue, barangay, window, thumbnail and headcount for a proposed drive.
class _AddDriveDialog extends StatefulWidget {
  const _AddDriveDialog({
    required this.onSubmit,
    required this.adminPublishing,
  });

  /// Returns true when the drive was accepted, so the dialog can close.
  final Future<bool> Function(_DriveDraft draft) onSubmit;
  final bool adminPublishing;

  @override
  State<_AddDriveDialog> createState() => _AddDriveDialogState();
}

class _AddDriveDialogState extends State<_AddDriveDialog> {
  final _formKey = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _venue = TextEditingController();
  final _donors = TextEditingController(text: '60');
  final _note = TextEditingController();
  final _description = TextEditingController();
  bool _submitting = false;
  String? _submitError;

  String? _barangay;

  /// Venue pin in the map frame. The barangay is detected from it when the
  /// proposer places it on the map.
  LatLng? _pin;
  static const int _maxThumbnailBytes = 5 * 1024 * 1024;
  Uint8List? _thumbnailBytes;
  String? _thumbnailExtension;
  String? _thumbnailName;
  String? _thumbnailError;

  DateTime _startDate = DateTime.now().add(const Duration(days: 7));
  TimeOfDay _startTime = const TimeOfDay(hour: 9, minute: 0);
  TimeOfDay _endTime = const TimeOfDay(hour: 15, minute: 0);

  DateTime get _startsAt => DateTime(
    _startDate.year,
    _startDate.month,
    _startDate.day,
    _startTime.hour,
    _startTime.minute,
  );
  DateTime get _endsAt => DateTime(
    _startDate.year,
    _startDate.month,
    _startDate.day,
    _endTime.hour,
    _endTime.minute,
  );

  Future<void> _pickThumbnail() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
    );
    if (file == null || !mounted) return;

    final extension = (file.extension ??
            (file.name.contains('.') ? file.name.split('.').last : ''))
        .toLowerCase();
    if (!const {'jpg', 'jpeg', 'png', 'webp'}.contains(extension)) {
      setState(() => _thumbnailError = 'Choose a JPG, PNG, or WebP image.');
      return;
    }

    late final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } catch (_) {
      if (mounted) {
        setState(() => _thumbnailError = 'The selected image could not be read.');
      }
      return;
    }
    if (!mounted) return;
    if (bytes.isEmpty || bytes.length > _maxThumbnailBytes) {
      setState(() => _thumbnailError = 'Choose a non-empty image no larger than 5 MB.');
      return;
    }
    setState(() {
      _thumbnailBytes = bytes;
      _thumbnailExtension = extension;
      _thumbnailName = file.name;
      _thumbnailError = null;
    });
  }

  @override
  void dispose() {
    _title.dispose();
    _venue.dispose();
    _donors.dispose();
    _note.dispose();
    _description.dispose();
    super.dispose();
  }

  /// Map feature names and dropdown labels can use different aliases.
  /// Always return the exact option label so the form validator and selected
  /// dropdown value agree after a pin is placed.
  String? _barangayOption(String? value) {
    final raw = value?.trim();
    if (raw == null || raw.isEmpty) return null;
    final canonical = DigosBarangays.canonical(raw) ?? raw;
    for (final option in DigosBarangays.all) {
      final optionCanonical = DigosBarangays.canonical(option) ?? option;
      if (option == canonical ||
          optionCanonical.toLowerCase() == canonical.toLowerCase()) {
        return option;
      }
    }
    return null;
  }

  /// Opens the map picker; a chosen point fills [_pin] and, when it lands
  /// inside a barangay, auto-detects [_barangay].
  Future<void> _pickLocation() async {
    final result = await showDialog<_PickResult>(
      context: context,
      builder: (context) => _LocationPickerDialog(initial: _pin),
    );
    if (result == null) return;
    final detected = _barangayOption(result.barangay) ??
        _barangayOption(DigosVectorMap.barangayAt(result.point));
    setState(() {
      _pin = result.point;
      // Keep the value identical to one of the dropdown's options; this also
      // resets the keyed FormField so validation no longer sees a stale null.
      _barangay = detected;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add a blood drive'),
      content: SizedBox(
        width: 420,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.adminPublishing
                      ? 'Your upload will publish this drive directly to recipient and donor Home pages.'
                      : 'Your proposal will be sent to a chapter admin for approval before donors see it.',
                  style: TextStyle(fontSize: 12.5, color: context.textMuted),
                ),
                const SizedBox(height: TabangSpace.md),
                Text(
                  'Drive thumbnail (optional)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: context.textColor,
                  ),
                ),
                const SizedBox(height: TabangSpace.xs),
                if (_thumbnailBytes != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(TabangRadius.md),
                    child: Image.memory(
                      _thumbnailBytes!,
                      width: double.infinity,
                      height: 150,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => const SizedBox(
                        height: 150,
                        child: Center(child: Text('Image preview unavailable')),
                      ),
                    ),
                  )
                else
                  Container(
                    width: double.infinity,
                    height: 104,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: context.surfaceAlt,
                      borderRadius: BorderRadius.circular(TabangRadius.md),
                      border: Border.all(color: context.border),
                    ),
                    child: Icon(Icons.image_outlined, size: 30, color: context.textMuted),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _thumbnailName ?? 'No thumbnail selected',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: context.textMuted),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _submitting ? null : _pickThumbnail,
                      icon: const Icon(Icons.add_photo_alternate_outlined, size: 16),
                      label: Text(_thumbnailBytes == null ? 'Import image' : 'Replace'),
                    ),
                    if (_thumbnailBytes != null)
                      IconButton(
                        tooltip: 'Remove selected image',
                        onPressed: _submitting ? null : () => setState(() {
                          _thumbnailBytes = null;
                          _thumbnailExtension = null;
                          _thumbnailName = null;
                          _thumbnailError = null;
                        }),
                        icon: const Icon(Icons.close, size: 17),
                      ),
                  ],
                ),
                if (_thumbnailError != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: TabangSpace.xs),
                    child: Text(
                      _thumbnailError!,
                      style: const TextStyle(color: TabangColors.danger, fontSize: 11.5),
                    ),
                  ),
                Text(
                  widget.adminPublishing
                      ? 'The selected image is previewed here and uploads with the published drive.'
                      : 'The selected image is previewed here and uploads with the proposal.',
                  style: TextStyle(fontSize: 11, color: context.textMuted),
                ),
                const SizedBox(height: TabangSpace.md),
                TextFormField(
                  controller: _title,
                  decoration: const InputDecoration(
                    labelText: 'Drive title',
                    hintText: 'e.g. Barangay Ruparan Health Drive',
                    isDense: true,
                  ),
                  validator: (value) => (value ?? '').trim().isEmpty
                      ? 'Give the drive a title'
                      : null,
                ),
                const SizedBox(height: TabangSpace.sm),
                TextFormField(
                  controller: _venue,
                  decoration: const InputDecoration(
                    labelText: 'Venue',
                    hintText: 'e.g. Ruparan Covered Court',
                    isDense: true,
                  ),
                  validator: (value) =>
                      (value ?? '').trim().isEmpty ? 'Where is it held?' : null,
                ),
                const SizedBox(height: TabangSpace.sm),
                OutlinedButton.icon(
                  onPressed: _pickLocation,
                  icon: const Icon(Icons.place_outlined, size: 16),
                  label: Text(
                    _pin == null
                        ? 'Pin the venue on the map'
                        : 'Venue pinned · change location',
                  ),
                ),
                if (_pin != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    _barangay == null
                        ? 'That point is outside a barangay — tap inside one.'
                        : 'Barangay detected: $_barangay (filled in below, '
                              'editable).',
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      color: _barangay == null
                          ? TabangColors.danger
                          : context.textMuted,
                    ),
                  ),
                ],
                const SizedBox(height: TabangSpace.sm),
                TabangDropdown<String>(
                  key: ValueKey<String?>(_barangay),
                  value: _barangay,
                  isDense: true,
                  decoration: const InputDecoration(
                    labelText: 'Barangay',
                    isDense: true,
                  ),
                  items: [
                    for (final name in DigosBarangays.all)
                      DropdownMenuItem(value: name, child: Text(name)),
                  ],
                  onChanged: (value) => setState(() => _barangay = value),
                  validator: (value) =>
                      value == null ? 'Which barangay hosts it?' : null,
                ),
                const SizedBox(height: TabangSpace.sm),
                Row(
                  children: [
                    Expanded(
                      child: _picker(
                        context,
                        label: 'Date',
                        value: formatDate(_startDate),
                        onTap: () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: _startDate,
                            firstDate: DateTime.now(),
                            lastDate: DateTime.now().add(
                              const Duration(days: 365),
                            ),
                          );
                          if (picked != null) {
                            setState(() => _startDate = picked);
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: TabangSpace.sm),
                    Expanded(
                      child: _picker(
                        context,
                        label: 'Starts',
                        value: _startTime.format(context),
                        onTap: () async {
                          final picked = await showTimePicker(
                            context: context,
                            initialTime: _startTime,
                          );
                          if (picked != null) {
                            setState(() => _startTime = picked);
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: TabangSpace.sm),
                    Expanded(
                      child: _picker(
                        context,
                        label: 'Ends',
                        value: _endTime.format(context),
                        onTap: () async {
                          final picked = await showTimePicker(
                            context: context,
                            initialTime: _endTime,
                          );
                          if (picked != null) setState(() => _endTime = picked);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: TabangSpace.sm),
                TextFormField(
                  controller: _donors,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Expected donors',
                    isDense: true,
                  ),
                  validator: (value) {
                    final parsed = int.tryParse((value ?? '').trim());
                    if (parsed == null || parsed <= 0) {
                      return 'How many donors do you expect?';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: TabangSpace.sm),
                TextFormField(
                  controller: _description,
                  maxLines: 4,
                  maxLength: 2000,
                  decoration: const InputDecoration(
                    labelText: 'Drive description (optional)',
                    hintText: 'What is happening at this blood drive?',
                    alignLabelWithHint: true,
                    isDense: true,
                  ),
                ),
                const SizedBox(height: TabangSpace.sm),
                TextFormField(
                  controller: _note,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Note for the admin (optional)',
                    isDense: true,
                  ),
                ),
                if (_submitError != null) ...[
                  const SizedBox(height: TabangSpace.sm),
                  Text(
                    _submitError!,
                    style: const TextStyle(color: TabangColors.danger),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submitting
              ? null
              : () async {
                  if (_formKey.currentState?.validate() != true) return;
                  setState(() {
                    _submitting = true;
                    _submitError = null;
                  });
                  try {
                    final accepted = await widget.onSubmit(
                      _DriveDraft(
                        title: _title.text,
                        venue: _venue.text,
                        barangay: _barangay!,
                        startsAt: _startsAt,
                        endsAt: _endsAt,
                        expectedDonors: int.parse(_donors.text.trim()),
                        lat: _pin == null
                            ? null
                            : DigosVectorMap.fromMapFrame(_pin!).latitude,
                        lng: _pin == null
                            ? null
                            : DigosVectorMap.fromMapFrame(_pin!).longitude,
                        note: _note.text,
                        description: _description.text.trim(),
                        thumbnailBytes: _thumbnailBytes,
                        thumbnailExtension: _thumbnailExtension,
                        thumbnailName: _thumbnailName,
                      ),
                    );
                    if (!mounted || !context.mounted) return;
                    if (!accepted) {
                      setState(() {
                        _submitError = 'The drive must end after it starts.';
                      });
                      return;
                    }
                    Navigator.pop(context);
                  } catch (_) {
                    if (mounted) {
                      setState(() {
                        _submitError =
                            'Could not submit the proposal. Check your connection '
                            'and try again.';
                      });
                    }
                  } finally {
                    if (mounted) setState(() => _submitting = false);
                  }
                },
          child: _submitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  widget.adminPublishing ? 'Upload to Home page' : 'Send for approval',
                ),
        ),
      ],
    );
  }

  Widget _picker(
    BuildContext context, {
    required String label,
    required String value,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(TabangRadius.sm),
      child: InputDecorator(
        decoration: InputDecoration(labelText: label, isDense: true),
        child: Text(value, style: const TextStyle(fontSize: 13)),
      ),
    );
  }
}

/// What the location picker returns: the map-frame point and the barangay
/// detected under it (null when the tap fell outside every barangay).
class _PickResult {
  const _PickResult(this.point, this.barangay);

  final LatLng point;
  final String? barangay;
}

/// Tap-to-pin venue picker.
///
/// The proposer taps anywhere on the Digos map; the pin lands exactly there and
/// the barangay under it is detected from the same polygons the rest of the app
/// uses. The chosen point is returned in the map frame and converted back to
/// OSM coordinates by the caller, so the drive's marker round-trips.
class _LocationPickerDialog extends StatefulWidget {
  const _LocationPickerDialog({this.initial});

  final LatLng? initial;

  @override
  State<_LocationPickerDialog> createState() => _LocationPickerDialogState();
}

class _LocationPickerDialogState extends State<_LocationPickerDialog> {
  final MapController _controller = MapController();
  late LatLng? _pin = widget.initial;
  String? _barangay;

  @override
  void initState() {
    super.initState();
    // Resolve the barangay for an already-chosen pin so the footer is correct
    // on open.
    final initial = widget.initial;
    if (initial != null) _barangay = DigosVectorMap.barangayAt(initial);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Pin the drive venue'),
      content: SizedBox(
        width: 620,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Tap the exact spot. The barangay is detected from where you '
              'pin, then filled into the form.',
              style: TextStyle(fontSize: 12.5, color: context.textMuted),
            ),
            const SizedBox(height: TabangSpace.sm),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(TabangRadius.sm),
                child: DigosVectorMap(
                  controller: _controller,
                  donorCounts: const {},
                  drives: const [],
                  selectedBarangay: null,
                  mapDark: context.isDark,
                  venuePin: _pin,
                  onSelectBarangay: (_) {},
                  onDriveTap: (_) {},
                  onFacilityTap: (_) {},
                  onMapTap: (point, barangay) => setState(() {
                    _pin = point;
                    _barangay = barangay;
                  }),
                ),
              ),
            ),
            const SizedBox(height: TabangSpace.sm),
            Row(
              children: [
                Icon(
                  Icons.place_outlined,
                  size: 16,
                  color: _pin == null
                      ? context.textMuted
                      : TabangColors.crimson,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _pin == null
                        ? 'No location pinned yet.'
                        : _barangay == null
                        ? 'Pinned — that point is outside a barangay.'
                        : 'Pinned in $_barangay.',
                    style: TextStyle(fontSize: 12.5, color: context.textColor),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _pin == null
              ? null
              : () => Navigator.pop(context, _PickResult(_pin!, _barangay)),
          child: const Text('Use this location'),
        ),
      ],
    );
  }
}
