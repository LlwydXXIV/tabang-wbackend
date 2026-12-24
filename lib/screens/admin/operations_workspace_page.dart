import 'package:flutter/material.dart';

import '../../widgets/common.dart';
import '../../core/app_repo.dart';

import '../../core/models.dart';
import '../../theme.dart';
import '../../widgets/layout.dart';
import 'drive_management_page.dart';
import 'inventory_management.dart';
import 'operations_map_page.dart';

/// Unified staff operations workspace.
///
/// Map and Inventory used to sit side by side in the top-level staff sidebar,
/// which made both look like separate reporting destinations and crowded the
/// rail. They are two views of the same job, so they share one destination.
/// A single segmented control sits above the content at every width: an inner
/// left sidebar on desktop duplicated the top-level navigation and pushed the
/// map into a narrower column for no benefit.
class OperationsWorkspacePage extends StatefulWidget {
  const OperationsWorkspacePage({
    super.key,
    required this.user,
    this.initialSection = 0,
    this.onOpenUsers,
    this.onOpenMessages,
  });

  final AppUser user;
  final int initialSection;
  final VoidCallback? onOpenUsers;
  final ValueChanged<String>? onOpenMessages;

  @override
  State<OperationsWorkspacePage> createState() =>
      _OperationsWorkspacePageState();
}

class _OperationsWorkspacePageState extends State<OperationsWorkspacePage> {
  late int _section = widget.initialSection.clamp(0, 2);
  late final Set<int> _visitedSections = <int>{_section};
  bool _sectionsVisible = true;
  int _requestsTabToken = 0;
  String? _focusRequestId;

  // NEW: Live data variables
  List<BloodRequest>? _liveRequests;
  List<BloodUnit>? _liveUnits;
  List<AppUser>? _liveUsers;
  List<RemovedUnitRecord>? _liveRemovedUnits;
  List<AppUser> _liveDonors = const [];
  List<BloodDrive> _liveDrives = const [];
  List<Map<String, dynamic>> _liveFacilityRows = const [];
  Map<String, List<RequestResponse>> _liveResponsesByRequestId = {};
  bool _loading = true;
  bool _hasLoadedData = false;
  bool _mapLoading = true;
  bool _hasLoadedMapData = false;
  bool _refreshing = false;
  bool _loadInFlight = false;
  bool _reloadQueued = false;
  String? _loadError;
  String? _liveMapError;

  @override
  void initState() {
    super.initState();
    _loadLiveData();
  }

  Future<void> _loadLiveData() async {
    if (!AppRepository.isLive) {
      if (mounted) {
        setState(() {
          _loading = false;
          _mapLoading = false;
        });
      }
      return;
    }
    if (_loadInFlight) {
      _reloadQueued = true;
      return;
    }

    _loadInFlight = true;
    if (mounted) {
      setState(() {
        _loading = !_hasLoadedData;
        _refreshing = _hasLoadedData;
        _mapLoading = !_hasLoadedMapData;
        _loadError = null;
        _liveMapError = null;
      });
    }

    try {
      final repository = AppRepository.supabase;
      if (repository == null) {
        throw StateError('The Supabase connection is unavailable.');
      }

      // Start both groups immediately, but do not make the map's supporting
      // directory reads block the requests and inventory workspace.
      final coreFuture = Future.wait<Object>([
        repository.getAllRequests(),
        repository.getAllUnits(),
        repository.getAllUsers(),
        repository.responses(),
        repository.removedBloodUnits(),
      ]);
      final mapFuture = () async {
        try {
          return await Future.wait<Object>([
            repository.staffDonorDirectory(),
            repository.allDrives(),
            repository.facilities(),
          ]);
        } catch (error, stackTrace) {
          debugPrint(
            'Could not refresh Operations map data: $error\n$stackTrace',
          );
          return null;
        }
      }();

      final coreResults = await coreFuture;
      final requests = coreResults[0] as List<BloodRequest>;
      final units = coreResults[1] as List<BloodUnit>;
      final users = coreResults[2] as List<AppUser>;
      final responses = coreResults[3] as List<RequestResponse>;
      final removedUnits = coreResults[4] as List<RemovedUnitRecord>;
      final responsesByRequest = <String, List<RequestResponse>>{};
      for (final response in responses) {
        responsesByRequest
            .putIfAbsent(response.requestId, () => <RequestResponse>[])
            .add(response);
      }

      // Render as soon as essential Operations data is ready. The map remains
      // visible with its vector base and a small progress indicator while its
      // donor/drive/facility snapshot finishes independently.
      if (mounted) {
        setState(() {
          _liveRequests = requests;
          _liveUnits = units;
          _liveUsers = users;
          _liveRemovedUnits = removedUnits;
          _liveResponsesByRequestId = responsesByRequest;
          _hasLoadedData = true;
          _loadError = null;
          _loading = false;
          _refreshing = false;
        });
      }

      final mapResults = await mapFuture;
      if (mounted) {
        setState(() {
          if (mapResults != null) {
            _liveDonors = mapResults[0] as List<AppUser>;
            _liveDrives = mapResults[1] as List<BloodDrive>;
            _liveFacilityRows =
                mapResults[2] as List<Map<String, dynamic>>;
            _liveMapError = null;
            _hasLoadedMapData = true;
          } else {
            _liveMapError =
                'Could not refresh map data. Retry when your connection is available.';
          }
          _mapLoading = false;
        });
      }
    } catch (error, stackTrace) {
      debugPrint('Failed to load Operations data: $error\n$stackTrace');
      if (mounted) {
        setState(() {
          _loadError =
              'Could not refresh Operations. Your last loaded data is still shown. Check the connection and retry.';
          _loading = false;
          _refreshing = false;
          _mapLoading = false;
        });
      }
    } finally {
      _loadInFlight = false;
      if (mounted && _reloadQueued) {
        _reloadQueued = false;
        _loadLiveData();
      }
    }
  }

  Future<void> _refreshOperations() async {
    if (!AppRepository.isLive) return;
    await _loadLiveData();
  }

  @override
  void didUpdateWidget(OperationsWorkspacePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSection != oldWidget.initialSection) {
      _section = widget.initialSection.clamp(0, 2);
      _visitedSections.add(_section);
    }
  }

  void _select(int section) {
    if (_section == section) return;
    setState(() {
      _section = section;
      _visitedSections.add(section);
    });
  }

  void _openRequests(String requestId) {
    setState(() {
      _section = 1;
      _visitedSections.add(1);
      _focusRequestId = requestId;
      _requestsTabToken++;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (_loadError != null && !_hasLoadedData) {
      return Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Padding(
              padding: const EdgeInsets.all(TabangSpace.xl),
              child: EmptyState(
                icon: Icons.cloud_off_outlined,
                title: 'Operations unavailable',
                message: _loadError!,
                action: FilledButton.icon(
                  onPressed: _refreshOperations,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final pad = context.pagePadding;
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            pad.left,
            _sectionsVisible ? pad.top : 2,
            pad.right,
            _sectionsVisible ? TabangSpace.md : 0,
          ),
          child: AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _sectionsVisible
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: _SectionBar(
                              section: _section,
                              onSelect: _select,
                            ),
                          ),
                          const SizedBox(width: TabangSpace.sm),
                          IconButton(
                            key: const ValueKey('hideOperationSections'),
                            onPressed: () =>
                                setState(() => _sectionsVisible = false),
                            tooltip: 'Hide section tabs',
                            icon: const Icon(
                              Icons.keyboard_arrow_up,
                              size: 18,
                            ),
                            style: IconButton.styleFrom(
                              foregroundColor: context.textMuted,
                              side: BorderSide(color: context.border),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  TabangRadius.sm,
                                ),
                              ),
                              padding: const EdgeInsets.all(8),
                              minimumSize: const Size(38, 38),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                          ),
                        ],
                      ),
                      if (AppRepository.isLive)
                        Align(
                          alignment: Alignment.centerRight,
                          child: IconButton(
                            tooltip: 'Refresh operations',
                            onPressed: _refreshing ? null : _refreshOperations,
                            icon: _refreshing
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(Icons.refresh, size: 18),
                            style: IconButton.styleFrom(
                              foregroundColor: context.textMuted,
                              side: BorderSide(color: context.border),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  TabangRadius.sm,
                                ),
                              ),
                              padding: const EdgeInsets.all(8),
                              minimumSize: const Size(38, 38),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                          ),
                        ),
                    ],
                  )
                : Align(
                    alignment: Alignment.centerRight,
                    child: Tooltip(
                      message: 'Show section tabs',
                      child: InkWell(
                        key: const ValueKey('showOperationSections'),
                        onTap: () => setState(() => _sectionsVisible = true),
                        borderRadius: BorderRadius.circular(TabangRadius.xs),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.keyboard_arrow_down,
                            size: 18,
                            color: context.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
        ),
        if (_loadError != null && _hasLoadedData)
          Padding(
            padding: EdgeInsets.fromLTRB(pad.left, 0, pad.right, TabangSpace.sm),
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
                    _loadError!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: context.textMuted,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _refreshing ? null : _refreshOperations,
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        Expanded(
          child: IndexedStack(
            index: _section,
            children: [
              if (_visitedSections.contains(0))
                OperationsMapPage(
                  user: widget.user,
                  embedded: true,
                  liveRequests: _liveRequests,
                  liveDonors: _liveDonors,
                  liveDrives: _liveDrives,
                  liveFacilityRows: _liveFacilityRows,
                  liveUsers: _liveUsers,
                  liveResponsesByRequestId: _liveResponsesByRequestId,
                  liveMapError: _liveMapError,
                  liveMapLoading: _mapLoading,
                  onRefresh: _refreshOperations,
                  onOpenRequests: _openRequests,
                  onOpenUsers: widget.onOpenUsers,
                  onOpenMessages: widget.onOpenMessages,
                )
              else
                const SizedBox.shrink(),
              if (_visitedSections.contains(1))
                InventoryManagementPage(
                  currentUser: widget.user,
                  embedded: true,
                  openRequestsToken: _requestsTabToken,
                  focusRequestId: _focusRequestId,
                  liveRequests: _liveRequests,
                  liveUnits: _liveUnits,
                  liveUsers: _liveUsers,
                  liveRemovedUnits: _liveRemovedUnits,
                  liveResponsesByRequestId: _liveResponsesByRequestId,
                  onRequestChanged: _refreshOperations,
                )
              else
                const SizedBox.shrink(),
              if (_visitedSections.contains(2))
                DriveManagementPage(currentUser: widget.user, embedded: true)
              else
                const SizedBox.shrink(),
            ],
          ),
        ),
      ],
    );
  }
}

class _SectionBar extends StatelessWidget {
  const _SectionBar({required this.section, required this.onSelect});

  final int section;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: SegmentedButton<int>(
        segments: const [
          ButtonSegment(
            value: 0,
            icon: Icon(Icons.map_outlined, size: 15),
            label: Text('Map', softWrap: false),
          ),
          ButtonSegment(
            value: 1,
            icon: Icon(Icons.inventory_2_outlined, size: 15),
            label: Text('Inventory', softWrap: false),
          ),
          ButtonSegment(
            value: 2,
            icon: Icon(Icons.event_outlined, size: 15),
            label: Text('Drives', softWrap: false),
          ),
        ],
        selected: {section},
        showSelectedIcon: false,
        onSelectionChanged: (selection) => onSelect(selection.first),
      ),
    );
  }
}
