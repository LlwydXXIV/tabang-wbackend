import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/app_repo.dart';
import '../../core/models.dart';
import '../../theme.dart';
import '../../widgets/common.dart';

/// Administrator-only inbox for project feedback and issue reports.
///
/// This is separate from [UserReport], which is the moderation queue for
/// reports about other community accounts.
class ProjectReportsPage extends StatefulWidget {
  const ProjectReportsPage({super.key, required this.currentUser});

  final AppUser currentUser;

  @override
  State<ProjectReportsPage> createState() => _ProjectReportsPageState();
}

class _ProjectReportsPageState extends State<ProjectReportsPage> {
  List<ProjectFeedback> _items = const [];
  bool _loading = true;
  bool _hasLoaded = false;
  String? _error;
  ProjectFeedbackStatus? _filter;
  final Set<String> _busyIds = {};
  final Map<String, TextEditingController> _notes = {};
  Future<void> Function()? _detachFeedbackChanges;
  bool _loadInFlight = false;
  bool _reloadQueued = false;

  @override
  void initState() {
    super.initState();
    if (widget.currentUser.role == UserRole.admin) {
      final backend = AppRepository.supabase;
      if (backend != null) {
        try {
          _detachFeedbackChanges = backend.listenToProjectFeedback(
            _queueRealtimeReload,
          );
        } catch (error) {
          debugPrint('Could not subscribe to project reports: $error');
        }
      }
      _load();
    } else {
      _loading = false;
    }
  }

  @override
  void dispose() {
    final detach = _detachFeedbackChanges;
    _detachFeedbackChanges = null;
    if (detach != null) unawaited(detach());
    for (final controller in _notes.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _queueRealtimeReload() {
    if (!mounted) return;
    if (_loadInFlight) {
      _reloadQueued = true;
      return;
    }
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_loadInFlight) {
      _reloadQueued = true;
      return;
    }
    final backend = AppRepository.supabase;
    if (backend == null) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'The TABANG backend is unavailable.';
      });
      return;
    }

    _loadInFlight = true;
    setState(() {
      _loading = !_hasLoaded;
      _error = null;
    });
    try {
      final items = await backend.projectFeedback();
      if (!mounted) return;
      setState(() {
        _items = items;
        _hasLoaded = true;
        _loading = false;
        for (final item in items) {
          _notes.putIfAbsent(
            item.id,
            () => TextEditingController(text: item.adminNote ?? ''),
          );
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load project reports. Check access and connection.';
      });
    } finally {
      _loadInFlight = false;
      if (mounted && _reloadQueued) {
        _reloadQueued = false;
        unawaited(_load());
      }
    }
  }

  Future<void> _update(
    ProjectFeedback item,
    ProjectFeedbackStatus status, {
    bool saveNote = false,
  }) async {
    final backend = AppRepository.supabase;
    if (backend == null || _busyIds.contains(item.id)) return;
    final note = _notes[item.id]?.text.trim();
    setState(() => _busyIds.add(item.id));
    try {
      final changed = await backend.updateProjectFeedback(
        feedbackId: item.id,
        status: status,
        adminNote: saveNote ? note : item.adminNote,
      );
      if (!mounted) return;
      if (!changed) throw StateError('The report was not updated.');
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Report marked ' + status.label.toLowerCase() + '.'),
        ),
      );
      await _load();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Could not update this report: ' + error.toString()),
        ),
      );
    } finally {
      if (mounted) setState(() => _busyIds.remove(item.id));
    }
  }

  String _dateLabel(DateTime value) {
    final local = value.toLocal();
    final year = local.year.toString().padLeft(4, '0');
    final month = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '$year-$month-$day · $hour:$minute';
  }

  @override
  Widget build(BuildContext context) {
    if (widget.currentUser.role != UserRole.admin) {
      return const Center(
        child: EmptyState(
          icon: Icons.lock_outline,
          title: 'Administrator access required',
          message: 'Project feedback is visible only to system administrators.',
        ),
      );
    }

    final visible = _items
        .where((item) => _filter == null || item.status == _filter)
        .toList(growable: false);
    final openCount = _items
        .where((item) => item.status == ProjectFeedbackStatus.open)
        .length;
    final reviewingCount = _items
        .where((item) => item.status == ProjectFeedbackStatus.reviewing)
        .length;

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
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: TabangSpace.sm,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'System Reports & Issues',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: context.textColor,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'System problems, data corrections and feedback submitted to administrators.',
                    style: TextStyle(fontSize: 12, color: context.textMuted),
                  ),
                ],
              ),
              Wrap(
                spacing: TabangSpace.sm,
                children: [
                  StatusPill(
                    openCount.toString() + ' open',
                    tone: Tone.warning,
                    dense: true,
                  ),
                  StatusPill(
                    reviewingCount.toString() + ' reviewing',
                    tone: Tone.info,
                    dense: true,
                  ),
                  IconButton(
                    tooltip: 'Refresh reports',
                    onPressed: _loadInFlight ? null : _load,
                    icon: _loadInFlight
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
        if (_error != null && _hasLoaded)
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
                    _error!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: context.textMuted,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _loadInFlight ? null : _load,
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: TabangSpace.lg),
          child: Row(
            children: [
              _filterChip('All', null),
              for (final status in ProjectFeedbackStatus.values)
                _filterChip(status.label, status),
            ],
          ),
        ),
        const SizedBox(height: TabangSpace.sm),
        Expanded(
          child: _loading && !_hasLoaded
              ? const Center(child: CircularProgressIndicator())
              : _error != null && !_hasLoaded
              ? Center(
                  child: EmptyState(
                    icon: Icons.cloud_off_outlined,
                    title: 'Reports unavailable',
                    message: _error!,
                    action: OutlinedButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                  ),
                )
              : visible.isEmpty
              ? EmptyState(
                  icon: Icons.inbox_outlined,
                  title: _items.isEmpty
                      ? 'No system reports yet'
                      : 'No matching reports',
                  message: _items.isEmpty
                      ? 'Community reports and system issues will appear here.'
                      : 'Choose another status filter to see more reports.',
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(
                      TabangSpace.lg,
                      TabangSpace.sm,
                      TabangSpace.lg,
                      TabangSpace.lg,
                    ),
                    itemCount: visible.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: TabangSpace.sm),
                    itemBuilder: (context, index) =>
                        _buildReportCard(visible[index]),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _filterChip(String label, ProjectFeedbackStatus? status) {
    return Padding(
      padding: const EdgeInsets.only(right: TabangSpace.xs),
      child: ChoiceChip(
        label: Text(label),
        selected: _filter == status,
        onSelected: (_) => setState(() => _filter = status),
      ),
    );
  }

  Widget _buildReportCard(ProjectFeedback item) {
    final busy = _busyIds.contains(item.id);
    final noteController = _notes.putIfAbsent(
      item.id,
      () => TextEditingController(text: item.adminNote ?? ''),
    );
    final tone = switch (item.status) {
      ProjectFeedbackStatus.open => Tone.warning,
      ProjectFeedbackStatus.reviewing => Tone.info,
      ProjectFeedbackStatus.resolved => Tone.success,
      ProjectFeedbackStatus.dismissed => Tone.neutral,
    };

    return SurfaceCard(
      padding: const EdgeInsets.all(TabangSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: TabangSpace.sm,
            runSpacing: TabangSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                item.category,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: context.textColor,
                ),
              ),
              StatusPill(item.status.label, tone: tone, dense: true),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            (item.reporterHandle ?? item.reporterAlias) + ' · ' + _dateLabel(item.createdAt),
            style: TextStyle(fontSize: 11.5, color: context.textMuted),
          ),
          const SizedBox(height: TabangSpace.sm),
          SelectableText(
            item.message,
            style: TextStyle(
              fontSize: 13,
              height: 1.45,
              color: context.textColor,
            ),
          ),
          const SizedBox(height: TabangSpace.md),
          TextField(
            controller: noteController,
            minLines: 1,
            maxLines: 3,
            enabled: !busy,
            decoration: const InputDecoration(
              labelText: 'Internal admin note',
              hintText: 'Record the investigation or resolution',
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: TabangSpace.sm),
          Wrap(
            spacing: TabangSpace.sm,
            runSpacing: TabangSpace.sm,
            children: [
              OutlinedButton.icon(
                onPressed: busy
                    ? null
                    : () => _update(item, item.status, saveNote: true),
                icon: const Icon(Icons.save_outlined, size: 15),
                label: const Text('Save note'),
              ),
              if (item.status != ProjectFeedbackStatus.reviewing)
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => _update(item, ProjectFeedbackStatus.reviewing),
                  child: const Text('Reviewing'),
                ),
              if (item.status != ProjectFeedbackStatus.resolved)
                FilledButton.tonal(
                  onPressed: busy
                      ? null
                      : () => _update(
                          item,
                          ProjectFeedbackStatus.resolved,
                          saveNote: true,
                        ),
                  child: const Text('Resolve'),
                ),
              if (item.status != ProjectFeedbackStatus.dismissed)
                TextButton(
                  onPressed: busy
                      ? null
                      : () => _update(
                          item,
                          ProjectFeedbackStatus.dismissed,
                          saveNote: true,
                        ),
                  child: const Text('Dismiss'),
                ),
            ],
          ),
          if (busy)
            const Padding(
              padding: EdgeInsets.only(top: TabangSpace.sm),
              child: LinearProgressIndicator(),
            ),
        ],
      ),
    );
  }
}
