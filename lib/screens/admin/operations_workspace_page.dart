import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../widgets/common.dart';
import '../../core/app_repo.dart';
import '../../core/supabase/public_table_change_hub.dart';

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
  bool _inventoryLoading = false;
  bool _hasLoadedInventory = false;
  bool _inventoryLoadInFlight = false;
  bool _inventoryReloadQueued = false;
  String? _inventoryError;
  PublicTableChangeSubscription? _publicChangeSubscription;
  Timer? _realtimeRefreshTimer;
  bool _mapLoadInFlight = false;
  bool _mapReloadQueued = false;
  bool _refreshing = false;
  bool _loadInFlight = false;
  bool _reloadQueued = false;
  String? _loadError;
  String? _liveMapError;

  @override
  void initState() {
    super.initState();
    if (AppRepository.isLive) {
      if (AppRepository.supabase?.supportsRealtime == true) {
        _publicChangeSubscription = AppRepository.supabase!.listenToPublicTables(
          PublicTableChangeHub.supportedTables,
          (_) {
            _realtimeRefreshTimer?.cancel();
            _realtimeRefreshTimer = Timer(
              const Duration(milliseconds: 250),
              () {
                if (!mounted) return;
                final refreshes = <Future<void>>[_loadLiveData()];
                if (_visitedSections.contains(0)) {
                  refreshes.add(_loadMapData(force: true));
                }
                if (_visitedSections.contains(1)) {
                  refreshes.add(_loadInventoryData(force: true));
                }
                unawaited(Future.wait(refreshes));
              },
          );
        },
      );
      }
    }
    _loadLiveData();
    if (_visitedSections.contains(0)) _loadMapData();
    if (_visitedSections.contains(1)) _loadInventoryData();
  }

  Future<void> _loadLiveData() async {
    if (!AppRepository.isLive) {
      if (mounted) {
        setState(() {
          // The in-memory repository is already available synchronously.
          _hasLoadedData = true;
          _loading = false;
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
        _loadError = null;
      });
    }

    try {
      final repository = AppRepository.supabase;
      if (repository == null) {
        throw StateError('The Supabase connection is unavailable.');
      }

      // Requests, people and responses power the default Operations map.
      // Inventory units and removal history load only when Inventory opens.
      final results = await Future.wait<Object>([
        repository.getAllRequests(),
        repository.getAllUsers(),
        repository.responses(),
      ]).timeout(const Duration(seconds: 25));
      final requests = results[0] as List<BloodRequest>;
      final users = results[1] as List<AppUser>;
      final responses = results[2] as List<RequestResponse>;
      final responsesByRequest = <String, List<RequestResponse>>{};
      for (final response in responses) {
        responsesByRequest
            .putIfAbsent(response.requestId, () => <RequestResponse>[])
            .add(response);
      }

      if (mounted) {
        setState(() {
          _liveRequests = requests;
          _liveUsers = users;
          _liveResponsesByRequestId = responsesByRequest;
          _hasLoadedData = true;
          _loadError = null;
          _loading = false;
          _refreshing = false;
        });
      }
    } catch (error, stackTrace) {
      debugPrint('Failed to load Operations data: $error\n$stackTrace');
      if (mounted) {
        setState(() {
          _loadError = error is TimeoutException
              ? 'Operations data is taking too long to respond. Check your connection and retry.'
              : 'Could not refresh Operations. Your last loaded data is still shown. Check the connection and retry.';
          _loading = false;
          _refreshing = false;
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

  Future<void> _loadInventoryData({bool force = false}) async {
    if (!AppRepository.isLive) {
      if (mounted) {
        setState(() {
          _hasLoadedInventory = true;
          _inventoryLoading = false;
          _inventoryError = null;
        });
      }
      return;
    }
    if (!force && _hasLoadedInventory && _inventoryError == null) return;
    if (_inventoryLoadInFlight) {
      _inventoryReloadQueued = _inventoryReloadQueued || force;
      return;
    }

    _inventoryLoadInFlight = true;
    if (mounted) {
      setState(() {
        _inventoryLoading = true;
        _inventoryError = null;
      });
    }

    try {
      final repository = AppRepository.supabase;
      if (repository == null) {
        throw StateError('The Supabase connection is unavailable.');
      }
      final results = await Future.wait<Object>([
        repository.getAllUnits(),
        repository.removedBloodUnits(),
      ]).timeout(const Duration(seconds: 25));
      if (!mounted) return;
      setState(() {
        _liveUnits = results[0] as List<BloodUnit>;
        _liveRemovedUnits = results[1] as List<RemovedUnitRecord>;
        _hasLoadedInventory = true;
        _inventoryLoading = false;
        _inventoryError = null;
      });
    } catch (error, stackTrace) {
      debugPrint('Failed to load inventory data: $error\n$stackTrace');
      if (mounted) {
        setState(() {
          _inventoryError = error is TimeoutException
              ? 'Inventory is taking too long to respond. Check your connection and retry.'
              : 'Could not load inventory. Check the connection and retry.';
          _inventoryLoading = false;
        });
      }
    } finally {
      _inventoryLoadInFlight = false;
      if (mounted && _inventoryReloadQueued) {
        _inventoryReloadQueued = false;
        _loadInventoryData(force: true);
      }
    }
  }

  Future<void> _loadMapData({bool force = false}) async {
    if (!AppRepository.isLive) {
      if (mounted) setState(() => _mapLoading = false);
      return;
    }
    if (!force && _hasLoadedMapData && _liveMapError == null) return;
    if (_mapLoadInFlight) {
      _mapReloadQueued = _mapReloadQueued || force;
      return;
    }

    _mapLoadInFlight = true;
    if (mounted) {
      setState(() {
        _mapLoading = true;
        _liveMapError = null;
      });
    }

    try {
      final repository = AppRepository.supabase;
      if (repository == null) {
        throw StateError('The Supabase connection is unavailable.');
      }
      final results = await Future.wait<Object>([
        repository.staffDonorDirectory(),
        repository.allDrives(),
        repository.facilities(),
      ]);
      if (!mounted) return;
      setState(() {
        _liveDonors = results[0] as List<AppUser>;
        _liveDrives = results[1] as List<BloodDrive>;
        _liveFacilityRows = results[2] as List<Map<String, dynamic>>;
        _hasLoadedMapData = true;
        _liveMapError = null;
        _mapLoading = false;
      });
    } catch (error, stackTrace) {
      debugPrint('Could not refresh Operations map data: $error\n$stackTrace');
      if (mounted) {
        setState(() {
          _liveMapError =
              'Could not refresh map data. Retry when your connection is available.';
          _mapLoading = false;
        });
      }
    } finally {
      _mapLoadInFlight = false;
      if (mounted && _mapReloadQueued) {
        _mapReloadQueued = false;
        _loadMapData(force: true);
      }
    }
  }

  Future<void> _refreshOperations() async {
    if (!AppRepository.isLive) return;
    final refreshes = <Future<void>>[_loadLiveData()];
    if (_section == 0) refreshes.add(_loadMapData(force: true));
    if (_section == 1) refreshes.add(_loadInventoryData(force: true));
    await Future.wait(refreshes);
  }

  @override
  void dispose() {
    _publicChangeSubscription?.cancel();
    _publicChangeSubscription = null;
    _realtimeRefreshTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(OperationsWorkspacePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSection != oldWidget.initialSection) {
      _section = widget.initialSection.clamp(0, 2);
      _visitedSections.add(_section);
      if (_section == 0 && !_hasLoadedMapData) _loadMapData();
      if (_section == 1 && !_hasLoadedInventory) _loadInventoryData();
    }
  }

  void _select(int section) {
    if (_section == section) return;
    setState(() {
      _section = section;
      _visitedSections.add(section);
    });
    if (section == 0 && !_hasLoadedMapData) _loadMapData();
    if (section == 1 && !_hasLoadedInventory) _loadInventoryData();
  }

  void _openRequests(String requestId) {
    setState(() {
      _section = 1;
      _visitedSections.add(1);
      _focusRequestId = requestId;
      _requestsTabToken++;
    });
    if (!_hasLoadedInventory) _loadInventoryData();
  }

  Widget _buildInventorySection() {
    if (!_hasLoadedData || !_hasLoadedInventory) {
      if (_inventoryError != null) {
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Padding(
              padding: const EdgeInsets.all(TabangSpace.xl),
              child: EmptyState(
                icon: Icons.inventory_2_outlined,
                title: 'Inventory unavailable',
                message: _inventoryError!,
                action: FilledButton.icon(
                  onPressed: _inventoryLoading
                      ? null
                      : () => _loadInventoryData(force: true),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
              ),
            ),
          ),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }

    return InventoryManagementPage(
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
    );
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
                _buildInventorySection()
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
    if (context.isPhone) {
      return DropdownButtonFormField<int>(
        initialValue: section,
        isExpanded: true,
        decoration: const InputDecoration(
          labelText: 'Operations view',
          isDense: true,
        ),
        items: const [
          DropdownMenuItem(
            value: 0,
            child: Text('Map and requests'),
          ),
          DropdownMenuItem(
            value: 1,
            child: Text('Blood inventory'),
          ),
          DropdownMenuItem(
            value: 2,
            child: Text('Blood drives'),
          ),
        ],
        onChanged: (value) {
          if (value != null) onSelect(value);
        },
      );
    }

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
