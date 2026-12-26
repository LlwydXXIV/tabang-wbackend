import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../core/app_repo.dart';
import '../../core/eligibility.dart';
import '../../core/models.dart';
import '../../core/operations_map_filter.dart';
import '../../core/document_permissions.dart';
import '../../core/pdf_export.dart';
import '../../core/repository.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/digos_map_pane.dart';
import '../../widgets/digos_vector_map.dart';
import '../../widgets/donor_list_card.dart';
import '../../widgets/illustrations.dart';
import '../../widgets/map_split_handle.dart';
import '../../widgets/request_document_list.dart';
import '../../widgets/request_list_card.dart';
import '../../widgets/request_review_dialogs.dart';
import '../../widgets/tabang_pdf_preview_page.dart';
import '../../widgets/user_record_dialog.dart';

List<DigosFacilityPin> _facilityPinsFromRows(
  List<Map<String, dynamic>> rows,
) {
  final pins = <DigosFacilityPin>[];
  for (final row in rows) {
    final latitude = (row['lat'] as num?)?.toDouble();
    final longitude = (row['lng'] as num?)?.toDouble();
    final name = (row['name'] as String?)?.trim() ?? '';
    if (latitude == null || longitude == null || name.isEmpty) continue;

    final kind = row['kind'] == 'chapter' ? 'chapter' : 'hospital';
    final address = (row['address'] as String?)?.trim() ?? '';
    final barangay = (row['barangay'] as String?)?.trim() ?? '';
    final noteParts = <String>[
      kind == 'chapter'
          ? 'Blood bank and donation site'
          : 'Participating hospital',
      if (address.isNotEmpty) address,
      if (barangay.isNotEmpty) barangay,
    ];
    pins.add(
      DigosFacilityPin(
        name: name,
        kind: kind,
        point: LatLng(latitude, longitude),
        note: noteParts.join(' · '),
      ),
    );
  }
  return List.unmodifiable(pins);
}

/// How the map and the request panel share a screen.
///
/// The divider cycles between map-only, list-only and the balanced split on
/// narrow screens. On wide screens it toggles between map-only and the list.
enum _OperationsMapMode { mapOnly, half, hidden }

/// Staff/admin operational map.
///
/// This is the community Find Donor map with staff data: the same map surface,
/// the same overlay chrome, the same Expand/Collapse switch and the same
/// side-panel anatomy. The list holds the open request queue and the donor
/// directory; everything else is shared.
class OperationsMapPage extends StatefulWidget {
  const OperationsMapPage({
    super.key,
    required this.user,
    this.onOpenInventory,
    this.onOpenRequests,
    this.onOpenUsers,
    this.onOpenMessages,
    this.embedded = false,
    this.refreshToken = 0,
    this.liveRequests,
    this.liveDonors,
    this.liveDrives,
    this.liveFacilityRows,
    this.liveUsers,
    this.liveResponsesByRequestId,
    this.liveMapError,
    this.liveMapLoading = false,
    this.onRefresh,
  });

  final AppUser user;
  final VoidCallback? onOpenInventory;

  /// Jumps to the Inventory page's Requests tab and scrolls to this request.
  final ValueChanged<String>? onOpenRequests;
  final VoidCallback? onOpenUsers;

  /// Opens the shell's Messages tab on a conversation with the given user id.
  /// When null the donor card simply omits its Message action.
  final ValueChanged<String>? onOpenMessages;

  /// Embedded inside [OperationsWorkspacePage]. Kept for API compatibility;
  /// the map always fills its slot the way Find Donor does.
  final bool embedded;

  /// Used by standalone hosts to explicitly refresh the map.
  final int refreshToken;

  /// Shared live snapshot provided by [OperationsWorkspacePage], avoiding a
  /// second set of reads for data the parent already loaded.
  final List<BloodRequest>? liveRequests;
  final List<AppUser>? liveDonors;
  final List<BloodDrive>? liveDrives;
  final List<Map<String, dynamic>>? liveFacilityRows;
  final List<AppUser>? liveUsers;
  final Map<String, List<RequestResponse>>? liveResponsesByRequestId;
  final String? liveMapError;
  final bool liveMapLoading;
  final VoidCallback? onRefresh;

  @override
  State<OperationsMapPage> createState() => _OperationsMapPageState();
}

class _OperationsMapPageState extends State<OperationsMapPage> {
  final TabangRepository _repo = TabangRepository.instance;
  final MapController _mapController = MapController();
  final Map<String, Set<String>> _reviewedRequestDocumentKeys = {};

  bool _liveLoading = false;
  String? _liveError;
  List<BloodRequest> _liveRequests = const [];
  List<AppUser> _liveDonors = const [];
  List<BloodDrive> _liveDrives = const [];
  List<DigosFacilityPin> _liveFacilities = const [];
  List<AppUser> _liveUsers = const [];
  Map<String, List<RequestResponse>> _liveResponsesByRequestId = const {};
  bool _liveLoadInFlight = false;
  bool _liveReloadQueued = false;

  bool get _hasSharedLiveSnapshot =>
      widget.liveRequests != null &&
      widget.liveDonors != null &&
      widget.liveDrives != null &&
      widget.liveFacilityRows != null &&
      widget.liveUsers != null &&
      widget.liveResponsesByRequestId != null;

  void _applySharedLiveSnapshot() {
    _liveRequests = widget.liveRequests ?? const [];
    _liveDonors = widget.liveDonors ?? const [];
    _liveDrives = widget.liveDrives ?? const [];
    _liveFacilities = _facilityPinsFromRows(widget.liveFacilityRows ?? const []);
    _liveUsers = widget.liveUsers ?? const [];
    _liveResponsesByRequestId = widget.liveResponsesByRequestId ?? const {};
    _liveLoading = widget.liveMapLoading;
    _liveError = widget.liveMapError;
  }

  bool get _liveMode => AppRepository.isLive;
  List<BloodRequest> get _allRequests =>
      _liveMode ? _liveRequests : _repo.requests;
  List<AppUser> get _allDonors =>
      _liveMode ? _liveDonors : _repo.donors;
  List<BloodDrive> get _allDrives =>
      _liveMode ? _liveDrives : _repo.drives;

  AppUser? _userById(String id) {
    if (!_liveMode) return _repo.userById(id);
    for (final user in _liveUsers) {
      if (user.id == id) return user;
    }
    return null;
  }

  List<RequestResponse> _responsesFor(String requestId) => _liveMode
      ? (_liveResponsesByRequestId[requestId] ?? const [])
      : _repo.responsesFor(requestId);

  String? _selected;
  BloodType? _bloodType;
  final ValueNotifier<String> _query = ValueNotifier<String>('');
  _OperationsMapMode _mapMode = _OperationsMapMode.half;

  /// Fraction of the phone's body height given to the map (0–1). Tapping the
  /// divider cycles between 0, [_halfFraction], and 1.
  double _mapFraction = 0.52;

  /// Width of the desktop request panel. Tapping the vertical divider toggles
  /// between this normal width and zero (map only).
  double _panelWidth = _widePanelWidth;

  /// Staff can switch the heat ramp between the amber request-workload view
  /// (default) and the community donor-density view. The legend switch and the
  /// panel tab both drive it through [_selectPaneTab]; this flag and `_paneTab`
  /// are set together there so they cannot disagree.
  bool _showDonorDensity = false;

  /// 0 = requests, 1 = donors.
  int _paneTab = 0;
  bool _showRejectedRequests = false;

  /// The operations map always follows the application theme from Settings.
  bool _mapDark = false;

  @override
  void initState() {
    super.initState();
    if (_liveMode) {
      if (_hasSharedLiveSnapshot) {
        _applySharedLiveSnapshot();
      } else {
        _loadLiveData();
      }
    } else {
      _repo.addListener(_refresh);
    }
  }

  Future<void> _loadLiveData() async {
    if (_liveLoadInFlight) {
      _liveReloadQueued = true;
      return;
    }
    final repository = AppRepository.supabase;
    if (repository == null) {
      if (mounted) {
        setState(() => _liveError = 'Supabase is unavailable.');
      }
      return;
    }

    _liveLoadInFlight = true;
    final hasData = _liveRequests.isNotEmpty ||
        _liveDonors.isNotEmpty ||
        _liveDrives.isNotEmpty ||
        _liveFacilities.isNotEmpty;
    if (mounted) {
      setState(() {
        _liveLoading = !hasData;
        _liveError = null;
      });
    }
    try {
      final values = await Future.wait<Object>([
        repository.getAllRequests(),
        repository.staffDonorDirectory(),
        repository.allDrives(),
        repository.facilities(),
        repository.getAllUsers(),
        repository.responses(),
      ]);
      final responsesByRequestId = <String, List<RequestResponse>>{};
      for (final response in values[5] as List<RequestResponse>) {
        responsesByRequestId
            .putIfAbsent(response.requestId, () => <RequestResponse>[])
            .add(response);
      }
      if (!mounted) return;
      setState(() {
        _liveRequests = values[0] as List<BloodRequest>;
        _liveDonors = values[1] as List<AppUser>;
        _liveDrives = values[2] as List<BloodDrive>;
        _liveFacilities = _facilityPinsFromRows(
          values[3] as List<Map<String, dynamic>>,
        );
        _liveUsers = values[4] as List<AppUser>;
        _liveResponsesByRequestId = responsesByRequestId;
        _liveLoading = false;
        _liveError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _liveLoading = false;
        _liveError = error.toString();
      });
    } finally {
      _liveLoadInFlight = false;
      if (mounted && _liveReloadQueued) {
        _liveReloadQueued = false;
        _loadLiveData();
      }
    }
  }

  @override
  void didUpdateWidget(OperationsMapPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_liveMode && _hasSharedLiveSnapshot) {
      final changed =
          !identical(widget.liveRequests, oldWidget.liveRequests) ||
          !identical(widget.liveDonors, oldWidget.liveDonors) ||
          !identical(widget.liveDrives, oldWidget.liveDrives) ||
          !identical(widget.liveFacilityRows, oldWidget.liveFacilityRows) ||
          !identical(widget.liveUsers, oldWidget.liveUsers) ||
          !identical(
            widget.liveResponsesByRequestId,
            oldWidget.liveResponsesByRequestId,
          ) ||
          widget.liveMapError != oldWidget.liveMapError ||
          widget.liveMapLoading != oldWidget.liveMapLoading;
      if (changed) setState(_applySharedLiveSnapshot);
    } else if (widget.refreshToken != oldWidget.refreshToken && _liveMode) {
      _loadLiveData();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _mapDark = Theme.of(context).brightness == Brightness.dark;
  }

  @override
  void dispose() {
    if (!_liveMode) _repo.removeListener(_refresh);
    _query.dispose();
    _mapController.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  // ---------------------------------------------------------------- map data

  List<DigosDriveMarker> get _driveMarkers {
    final markers = <DigosDriveMarker>[];
    for (final drive in _allDrives) {
      if (drive.status == 'Completed') continue;
      final barangay =
          DigosBarangays.canonical(drive.barangay) ?? drive.barangay;
      // Venue seeds are true OSM coordinates; centroids are already in the
      // hand-traced map frame. Rebase only the former so the marker sits on
      // its venue under the nudged raster.
      final point = (drive.lat != null && drive.lng != null)
          ? DigosVectorMap.toMapFrame(LatLng(drive.lat!, drive.lng!))
          : DigosVectorMap.centroidOf(barangay);
      if (point == null) continue;
      markers.add(
        DigosDriveMarker(title: drive.title, barangay: barangay, point: point),
      );
    }
    return markers;
  }

  Map<String, int> get _eligibleDonorCounts {
    final counts = <String, int>{};
    for (final donor in _allDonors) {
      if (donor.directoryIsEligible != true) continue;
      if (_bloodType != null && donor.bloodType != _bloodType) continue;
      counts.update(donor.barangay, (value) => value + 1, ifAbsent: () => 1);
    }
    return counts;
  }

  /// Actionable requests per barangay, filtered by the same blood-type chips
  /// the community map uses.
  ///
  /// Matches the panel list exactly: **Awaiting verification** requests count
  /// too, otherwise a queue made up only of newly submitted requests paints no
  /// heat at all and the map reads as empty.
  Map<String, int> get _requestCounts {
    final counts = <String, int>{};
    for (final request in _allRequests) {
      if (request.status != RequestStatus.pendingReview &&
          request.status != RequestStatus.open &&
          request.status != RequestStatus.matched) {
        continue;
      }
      if (_bloodType != null && request.bloodType != _bloodType) continue;
      counts.update(request.barangay, (value) => value + 1, ifAbsent: () => 1);
    }
    return counts;
  }

  List<BloodRequest> _visibleRequestsFor(String search) {
    final q = search.trim().toLowerCase();
    final allRequests = _liveMode ? _allRequests : _repo.requests;
    final source = _showRejectedRequests
        ? allRequests.where(
            (request) => request.status == RequestStatus.rejected,
          )
        : _liveMode
        ? _repo.prioritizedRequests(
            allRequests.where(
              (request) =>
                  request.status == RequestStatus.pendingReview ||
                  request.status == RequestStatus.open ||
                  request.status == RequestStatus.matched,
            ),
          )
        : _repo.staffRequestQueue;
    final list = source.where((request) {
      if (_selected != null && request.barangay != _selected) return false;
      if (_bloodType != null && request.bloodType != _bloodType) return false;
      if (q.isEmpty) return true;
      return request.id.toLowerCase().contains(q) ||
          request.patientAlias.toLowerCase().contains(q) ||
          request.hospital.toLowerCase().contains(q) ||
          request.barangay.toLowerCase().contains(q) ||
          request.bloodType.label.toLowerCase().contains(q);
    }).toList();
    return list;
  }

  /// Staff oversight shows every registered donor, including unverified or
  /// temporarily ineligible accounts. Public donor matching remains restricted
  /// by [_eligibleDonorCounts] and is not changed by this staff-only list.
  List<AppUser> get _visibleDonors => filterOperationsDonors(
    donors: _allDonors,
    bloodType: _bloodType,
    barangay: _selected,
  );

  // ------------------------------------------------------------------- build

  /// Mirrors Find Donor's transition timing so both maps feel identical.
  static const Duration _paneAnimation = Duration(milliseconds: 280);

  /// Minimum height a panel is laid out at while it animates away; below this
  /// it is clipped rather than reflowed into its own header.
  // The panel header occupies slightly more than 200 px on phones when
  // the split animation passes through its minimum visible list height.
  // Keep enough vertical room during that transition to avoid a RenderFlex
  // overflow while the map and list exchange space.
  static const double _minPaneLayoutHeight = 216;

  /// Width of the request panel on a wide window.
  static const double _widePanelWidth = 330;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_liveLoading) const LinearProgressIndicator(minHeight: 2),
        if (_liveError != null)
          Material(
            color: Theme.of(context).colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Could not load live operations data: $_liveError',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onErrorContainer,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: widget.onRefresh ?? _loadLiveData,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Same breakpoint as Find Donor: only phones stack the map above the
              // panel.
              final narrow = constraints.maxWidth < 760;
              return narrow
                  ? _buildNarrowLayout(
                      context,
                      width: constraints.maxWidth,
                      height: constraints.maxHeight,
                    )
                  : _buildWideLayout(context, width: constraints.maxWidth);
            },
          ),
        ),
      ],
    );
  }

  /// The map fraction that the narrow split snaps back to.
  static const double _halfFraction = 0.52;

  /// Phone arrangement: tapping the divider cycles between map-only,
  /// list-only, and the normal half-and-half split.
  Widget _buildNarrowLayout(
    BuildContext context, {
    required double width,
    required double height,
  }) {
    final available = math.max(0.0, height - MapSplitHandle.extent);
    final mapTarget = switch (_mapMode) {
      _OperationsMapMode.hidden => 0.0,
      _OperationsMapMode.mapOnly => available,
      _OperationsMapMode.half => math.min(
        available,
        math.max(220.0, available * _mapFraction),
      ),
    };
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: mapTarget, end: mapTarget),
      duration: _paneAnimation,
      curve: Curves.easeOutCubic,
      builder: (context, animatedHeight, _) {
        final mapHeight = animatedHeight.clamp(0.0, available);
        final listHeight = math.max(0.0, available - mapHeight);
        final layoutHeight = math.max(listHeight, _minPaneLayoutHeight);
        return Column(
          children: [
            if (mapHeight >= 1)
              SizedBox(
                width: width,
                height: mapHeight,
                child: _buildMapPane(context, compact: true),
              ),
            MapSplitHandle(
              key: const ValueKey('mapSplitHandle'),
              vertical: false,
              tooltip: _mapMode == _OperationsMapMode.mapOnly
                  ? 'Tap to show the request list'
                  : _mapMode == _OperationsMapMode.hidden
                  ? 'Tap to show the map'
                  : 'Tap to switch the map and request list',
              onTap: _toggleNarrowSplit,
            ),
            Expanded(
              child: listHeight < 1
                  ? const SizedBox.shrink()
                  : ClipRect(
                      child: OverflowBox(
                        alignment: Alignment.topCenter,
                        minHeight: layoutHeight,
                        maxHeight: layoutHeight,
                        child: _buildPanel(context, compact: true),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }

  /// On narrow screens the divider cycles map-only -> list-only -> split.
  void _toggleNarrowSplit() {
    setState(() {
      if (_mapMode == _OperationsMapMode.half) {
        _mapMode = _OperationsMapMode.mapOnly;
        _mapFraction = 1;
      } else if (_mapMode == _OperationsMapMode.mapOnly) {
        _mapMode = _OperationsMapMode.hidden;
        _mapFraction = 0;
      } else {
        _mapMode = _OperationsMapMode.half;
        _mapFraction = _halfFraction;
      }
    });
  }

  /// Wide arrangement: tapping the vertical divider toggles the request list.
  Widget _buildWideLayout(BuildContext context, {required double width}) {
    final maxPanel = math.max(260.0, math.min(520.0, width * 0.55));
    final panelTarget = _mapMode == _OperationsMapMode.mapOnly
        ? 0.0
        : _panelWidth.clamp(0.0, maxPanel);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: panelTarget, end: panelTarget),
      duration: _paneAnimation,
      curve: Curves.easeOutCubic,
      builder: (context, animatedWidth, _) {
        final panelWidth = animatedWidth.clamp(0.0, maxPanel);
        final contentWidth = math.max(panelWidth, _widePanelWidth);
        return Row(
          children: [
            // Same element slot at every width, so collapsing the last few
            // pixels does not rebuild the map and reset its camera.
            Expanded(child: _buildMapPane(context, compact: false)),
            MapSplitHandle(
              key: const ValueKey('mapSplitHandle'),
              vertical: true,
              tooltip: panelWidth < 1
                  ? 'Tap to show the request list'
                  : 'Tap to hide the request list',
              onTap: _toggleWideSplit,
            ),
            SizedBox(
              width: panelWidth,
              child: panelWidth < 0.5
                  ? const SizedBox.shrink()
                  : ClipRect(
                      child: OverflowBox(
                        alignment: Alignment.centerLeft,
                        minWidth: _widePanelWidth,
                        maxWidth: contentWidth,
                        child: SizedBox(
                          width: contentWidth,
                          child: Container(
                            decoration: BoxDecoration(
                              color: context.surface,
                              border: Border(
                                left: BorderSide(color: context.border),
                              ),
                            ),
                            child: _buildPanel(context, compact: false),
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }

  /// On wide screens the divider toggles between the map and request list.
  void _toggleWideSplit() {
    setState(() {
      if (_mapMode == _OperationsMapMode.mapOnly || _panelWidth < 1) {
        _mapMode = _OperationsMapMode.half;
        _panelWidth = _widePanelWidth;
      } else {
        _mapMode = _OperationsMapMode.mapOnly;
        _panelWidth = 0;
      }
    });
  }

  Widget _buildMapPane(BuildContext context, {required bool compact}) {
    final selected = _selected;
    final requestsHere = selected == null
        ? 0
        : _allRequests.where((request) =>
            request.barangay == selected &&
            (request.status == RequestStatus.pendingReview ||
                request.status == RequestStatus.open ||
                request.status == RequestStatus.matched)).length;
    final registrationsHere = _liveMode
        ? null
        : selected == null
        ? 0
        : _repo.pendingApplicationsByBarangay()[selected]?.toInt() ?? 0;
    final summary = selected == null
        ? null
        : _liveMode
        ? '$requestsHere request${requestsHere == 1 ? '' : 's'}'
        : '$requestsHere request${requestsHere == 1 ? '' : 's'}'
              ' · $registrationsHere registration'
              '${registrationsHere == 1 ? '' : 's'}';

    return DigosMapPane(
      controller: _mapController,
      donorCounts: _liveMode
          ? _eligibleDonorCounts
          : _repo.donorCountsByBarangay(),
      // A null requestCounts makes the shared map paint the donor-density
      // ramp; the legend switch decides which ramp is live.
      requestCounts: _showDonorDensity ? null : _requestCounts,
      drives: _driveMarkers,
      facilities: _liveMode ? _liveFacilities : digosFacilityPins,
      selectedBarangay: selected,
      selectedSummary: summary,
      mapDark: _mapDark,
      showMapThemeToggle: false,
      onSelectBarangay: (name) => setState(() => _selected = name),
      onDriveTap: (barangay) => setState(() => _selected = barangay),
      onFacilityTap: (pin) => showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(pin.name),
          content: Text(pin.note),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
      compact: compact,
      chips: [
        _typeChip(context, null, 'ALL'),
        ...BloodType.values.map((t) => _typeChip(context, t, t.label)),
      ],
      legend: _buildLegend(context, compact: compact),
      listCollapsed: _mapMode == _OperationsMapMode.mapOnly,
      // The restore bubble returns to the normal half split.
      onToggleList: () => setState(() {
        _mapMode = _mapMode == _OperationsMapMode.mapOnly
            ? _OperationsMapMode.half
            : _OperationsMapMode.mapOnly;
        if (_mapMode == _OperationsMapMode.half) {
          _mapFraction = _halfFraction;
          _panelWidth = _widePanelWidth;
        }
      }),
      listLabel: 'request list',
      listIcon: _paneTab == 0
          ? Icons.assignment_outlined
          : Icons.person_add_alt_1_outlined,
    );
  }

  Widget _typeChip(BuildContext context, BloodType? type, String label) {
    final selected = _bloodType == type;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(TabangRadius.pill),
        onTap: () => setState(() => _bloodType = type),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? TabangColors.crimson : context.surface,
            borderRadius: BorderRadius.circular(TabangRadius.pill),
            border: Border.all(
              color: selected ? TabangColors.crimson : context.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: selected ? Colors.white : context.textColor,
            ),
          ),
        ),
      ),
    );
  }

  /// Selecting a panel tab also picks the heat layer, mirroring Find Donor's
  /// `_selectPaneTab`: the Requests tab paints the amber request ramp and the
  /// Donors tab donor density, so the legend switch and the tab cannot
  /// disagree. Both controls route through here.
  void _selectPaneTab(int tab) {
    if (tab == 1) _query.value = '';
    setState(() {
      _paneTab = tab;
      // 0 = requests, 1 = donors.
      _showDonorDensity = tab == 1;
    });
  }

  Widget _buildLegend(BuildContext context, {required bool compact}) {
    // Staff get both ramps through one two-state switch: the amber
    // request-workload heat (the default, matching the old operations map) and
    // the same warm donor-density ramp the community map uses.
    final donor = _showDonorDensity;
    return DigosLegendPanel(
      // No legend title: the layer chips below already name the active ramp
      // ("Donor density" / "Requests"), so a heading repeated the switch.
      title: '',
      compact: compact,
      header: Wrap(
        spacing: 4,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _layerToggle(context, compact: compact, donor: true),
          _layerToggle(context, compact: compact, donor: false),
        ],
      ),
      entries: donor
          ? [
              DigosLegendEntry(
                color: digosHeatColor(0, dark: _mapDark),
                label: compact ? '0' : 'No available donors',
              ),
              DigosLegendEntry(
                color: digosHeatColor(1, dark: _mapDark),
                label: compact ? '1–2' : '1–2 donors',
              ),
              DigosLegendEntry(
                color: digosHeatColor(4, dark: _mapDark),
                label: compact ? '3–5' : '3–5 donors',
              ),
              DigosLegendEntry(
                color: digosHeatColor(7, dark: _mapDark),
                label: compact ? '6+' : '6+ donors',
              ),
            ]
          : [
              DigosLegendEntry(
                color: digosRequestColor(0, dark: _mapDark),
                label: compact ? '0' : 'None open',
              ),
              DigosLegendEntry(
                color: digosRequestColor(1, dark: _mapDark),
                label: compact ? '1' : '1 request',
              ),
              DigosLegendEntry(
                color: digosRequestColor(3, dark: _mapDark),
                label: compact ? '2–3' : '2–3 requests',
              ),
              DigosLegendEntry(
                color: digosRequestColor(6, dark: _mapDark),
                label: compact ? '4+' : '4+ requests',
              ),
            ],
      footer: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.bloodtype, size: 12, color: TabangColors.crimson),
          const SizedBox(width: 4),
          Text(
            'Chapter',
            style: TextStyle(fontSize: 11, color: context.textMuted),
          ),
        ],
      ),
    );
  }

  /// Small two-state switch inside the map legend card.
  Widget _layerToggle(
    BuildContext context, {
    required bool compact,
    required bool donor,
  }) {
    final selected = _showDonorDensity == donor;
    return InkWell(
      key: ValueKey(donor ? 'operationsHeatDonors' : 'operationsHeatRequests'),
      borderRadius: BorderRadius.circular(TabangRadius.xs),
      onTap: () => _selectPaneTab(donor ? 1 : 0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: selected
              ? (context.isDark
                    ? TabangColors.crimson.withValues(alpha: 0.22)
                    : TabangColors.crimsonSoft)
              : null,
          borderRadius: BorderRadius.circular(TabangRadius.xs),
          border: Border.all(
            color: selected
                ? TabangColors.crimson.withValues(alpha: 0.45)
                : context.border,
          ),
        ),
        child: Text(
          donor ? (compact ? 'Donors' : 'Donor density') : 'Requests',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: selected ? TabangColors.crimson : context.textMuted,
          ),
        ),
      ),
    );
  }

  /// Keeps the Requests/Donors tabs as simple navigation labels. The
  /// changing queue count is shown once, beside the active panel heading.
  Widget _tabLabel(String label) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(label, softWrap: false),
    );
  }

  Widget _buildPanel(BuildContext context, {required bool compact}) {
    return ValueListenableBuilder<String>(
      valueListenable: _query,
      builder: (context, query, _) {
        final requests = _visibleRequestsFor(query);
        final donors = _visibleDonors;
    final heading = _paneTab == 0
        ? _showRejectedRequests
            ? (_selected == null ? 'Rejected requests' : 'Rejected in $_selected')
            : (_selected == null ? 'Open requests' : 'Requests in $_selected')
        : (_selected == null ? 'Donors' : 'Donors in $_selected');
    final count = _paneTab == 0 ? requests.length : donors.length;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            TabangSpace.lg,
            TabangSpace.lg,
            TabangSpace.lg,
            TabangSpace.sm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Same anatomy as Find Donor: heading first, then the divider
              // below the map, segmented tabs, and search field.
              Row(
                // Same anatomy as Find Donor: the count sits beside the
                // heading, the clear-filter action stays at the far right.
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            heading,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.15,
                              color: context.textColor,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: TabangSpace.sm),
                        CountBadge(
                          count,
                          semanticLabel:
                              '$count '
                              '${_paneTab == 0 ? 'open requests' : 'donors'}',
                        ),
                      ],
                    ),
                  ),
                  if (_selected != null)
                    Tooltip(
                      message: 'Clear barangay filter',
                      child: InkWell(
                        key: const ValueKey('clearOperationsBarangayFilter'),
                        onTap: () => setState(() => _selected = null),
                        borderRadius: BorderRadius.circular(20),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.close,
                            size: 14,
                            color: context.textMuted,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: TabangSpace.sm),
              SizedBox(
                width: double.infinity,
                // Text-only segments, exactly like Find Donor: with icons the
                // labels wrap in a 330 px side panel.
                child: SegmentedButton<int>(
                  segments: [
                    ButtonSegment(
                      value: 0,
                      label: _tabLabel('Requests'),
                    ),
                    ButtonSegment(
                      value: 1,
                      label: _tabLabel('Donors'),
                    ),
                  ],
                  selected: {_paneTab},
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    padding: WidgetStatePropertyAll(
                      EdgeInsets.symmetric(horizontal: 6),
                    ),
                    textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 12)),
                  ),
                  onSelectionChanged: (selection) =>
                      _selectPaneTab(selection.first),
                ),
              ),
              if (_paneTab == 0) ...[
                const SizedBox(height: TabangSpace.sm),
                Wrap(
                  spacing: TabangSpace.xs,
                  runSpacing: TabangSpace.xs,
                  children: [
                    ChoiceChip(
                      label: const Text('Open queue'),
                      selected: !_showRejectedRequests,
                      onSelected: (_) => setState(
                        () => _showRejectedRequests = false,
                      ),
                    ),
                    ChoiceChip(
                      label: const Text('Rejected'),
                      selected: _showRejectedRequests,
                      onSelected: (_) => setState(
                        () => _showRejectedRequests = true,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: TabangSpace.sm),
                TextField(
                  onChanged: (value) => _query.value = value,
                  style: const TextStyle(fontSize: 13),
                  decoration: InputDecoration(
                    hintText: _showRejectedRequests
                        ? 'Search rejected request # or barangay'
                        : 'Search request # or barangay',
                    isDense: true,
                    prefixIcon: const Icon(Icons.search, size: 16),
                  ),
                ),
              ],
            ],
          ),
        ),
        Divider(height: 1, color: context.border),
        Expanded(
          child: _paneTab == 0
              ? (requests.isEmpty
                    ? EmptyState(
                        art: TabangArt.requests,
                        title: _showRejectedRequests
                            ? 'No rejected requests'
                            : 'Nothing open',
                        message: _showRejectedRequests
                            ? 'Rejected requests that can be restored will appear here.'
                            : _selected == null
                            ? 'No request needs staff action right now.'
                            : 'No request needs staff action in $_selected.',
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.all(TabangSpace.md),
                        itemCount: requests.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: TabangSpace.sm),
                        itemBuilder: (context, i) =>
                            _requestCard(context, requests[i]),
                      ))
              : (donors.isEmpty
                    ? EmptyState(
                        art: TabangArt.donors,
                        title: 'No donors here',
                        message: _selected == null
                            ? 'No donor is currently listed for this chapter.'
                            : 'No donor is listed in $_selected right now.',
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.all(TabangSpace.md),
                        itemCount: donors.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: TabangSpace.sm),
                        itemBuilder: (context, i) =>
                            _donorCard(context, donors[i]),
                      )),
        ),
      ],
    );
      },
    );
  }

  // -------------------------------------------------------------- card bodies

  /// Staff see the same donor card the community map shows, with a tap that
  /// opens the account record and a Message action that reuses the shell's
  /// Messages tab.
  Widget _donorCard(BuildContext context, AppUser donor) {
    return DonorListCard(
      donor: donor,
      eligibility: EligibilityEngine.evaluate(donor),
      commitmentId: _liveMode
          ? null
          : _repo.activeCommitmentFor(donor.id)?.id,
      onTap: () => showUserRecordDialog(
        context,
        donor,
        allowPdfExport: canPrintMemberDocuments(widget.user.role),
      ),
      onTapHint: 'Open ${donor.mapHandle}\'s record',
      actions: [
        TextButton.icon(
          onPressed: () => showUserRecordDialog(
            context,
            donor,
            allowPdfExport: canPrintMemberDocuments(widget.user.role),
          ),
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 30),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          icon: const Icon(Icons.badge_outlined, size: 16),
          label: const Text('Record', style: TextStyle(fontSize: 12)),
        ),
        if (widget.onOpenMessages != null)
          TextButton.icon(
            onPressed: () => widget.onOpenMessages!(donor.id),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 30),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: const Icon(Icons.forum_outlined, size: 16),
            label: const Text('Message', style: TextStyle(fontSize: 12)),
          ),
      ],
    );
  }

  Widget _requestCard(BuildContext context, BloodRequest request) {
    final requester = _userById(request.requesterId);
    // Same compact action rhythm as the community map: the narrow side panel
    // cannot take the default 48 px buttons, which wrapped each card into a
    // ragged third row.
    final textStyle = TextButton.styleFrom(
      minimumSize: const Size(0, 30),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final filledStyle = FilledButton.styleFrom(
      minimumSize: const Size(0, 30),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return RequestListCard(
      request: request,
      requester: requester,
      onTap: widget.onOpenRequests == null
          ? () => _showRequestDetails(context, request)
          : null,
      actions: [
        if (request.status == RequestStatus.rejected &&
            widget.user.role.canFulfillRequests)
          OutlinedButton.icon(
            onPressed: () => _restoreRejectedRequest(context, request),
            style: textStyle,
            icon: const Icon(Icons.restore, size: 15),
            label: const Text('Restore'),
          ),
        if (widget.user.role.canFulfillRequests &&
            request.status != RequestStatus.rejected) ...[
          if (request.isAwaitingReview) ...[
            TextButton(
              onPressed: () => _reject(context, request),
              style: textStyle,
              child: const Text('Reject'),
            ),
            FilledButton(
              onPressed: () => _verify(context, request),
              style: filledStyle,
              child: const Text('Verify'),
            ),
          ] else if (request.canBeRejected) ...[
            TextButton(
              onPressed: () => _reject(context, request),
              style: textStyle,
              child: const Text('Reject'),
            ),
            if (request.canBeFulfilled)
              FilledButton(
                onPressed: () => _fulfil(context, request),
                style: filledStyle,
                child: const Text('Mark fulfilled'),
              )
            else
              TextButton(
                onPressed: () => _showRequestDetails(context, request),
                style: textStyle,
                child: const Text('Awaiting donor'),
              ),
          ],
        ],
        // Staff no longer pick donors: verification opens the request and the
        // requester selects from the people who responded.
        if (widget.onOpenRequests != null)
          TextButton.icon(
            onPressed: () => widget.onOpenRequests!(request.id),
            style: textStyle,
            icon: const Icon(Icons.arrow_forward, size: 15),
            label: const Text('Open in Requests'),
          ),
      ],
    );
  }

  // -------------------------------------------------------------- card bodies

  // ----------------------------------------------------------------- actions

  /// Verification shows the actual attachments and confirms the booked slot.
  void _verify(BuildContext context, BloodRequest request) {
    showVerifyRequestDialog(context, request, actor: widget.user);
  }

  void _reject(BuildContext context, BloodRequest request) {
    showRejectRequestDialog(context, request, actor: widget.user);
  }

  Future<void> _restoreRejectedRequest(
    BuildContext context,
    BloodRequest request,
  ) async {
    if (!widget.user.role.canFulfillRequests) return;
    try {
      final bool restored;
      if (_liveMode) {
        final backend = AppRepository.supabase;
        if (backend == null) {
          throw StateError('The live request service is unavailable.');
        }
        restored = await backend.undoRejectRequest(
          request.id,
          actorId: widget.user.id,
        );
      } else {
        restored = _repo.undoRejectRequest(
          request.id,
          actorId: widget.user.id,
        );
      }
      if (!restored) {
        throw StateError('The rejected request was not restored.');
      }
      if (!mounted || !context.mounted) return;
      setState(() => _showRejectedRequests = false);
      if (_liveMode) {
        if (widget.onRefresh != null) {
          widget.onRefresh!();
        } else {
          await _loadLiveData();
        }
      }
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text(
            'Request ${request.id} was restored to the review queue.',
          ),
        ),
      );
    } catch (error) {
      if (!context.mounted) return;
      final message = error.toString().toLowerCase().contains(
            'request_rejected_read_only',
          )
          ? 'The rejected request is protected. Refresh the queue and try Restore again.'
          : 'Could not restore the rejected request: $error';
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text(message)),
      );
    }
  }

  void _showRequestDetails(BuildContext context, BloodRequest request) {
    final responders = _responsesFor(request.id);
    final selectedCount = responders
        .where((r) => r.status == ResponseStatus.selected)
        .length;
    final requester = _userById(request.requesterId);

    String documentReviewKey(RequestDocument document) => [
      document.kind,
      document.fileName,
      document.storagePath ?? '',
    ].join('|');

    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final reviewedDocumentKeys = _reviewedRequestDocumentKeys.putIfAbsent(
          request.id,
          () => <String>{},
        );

        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final reviewedKinds = RequestDocuments.required
                .where(
                  (kind) => request.documents.any(
                    (document) =>
                        document.kind == kind &&
                        document.hasPreview &&
                        reviewedDocumentKeys.contains(
                          documentReviewKey(document),
                        ),
                  ),
                )
                .toSet();
            final reviewedDocuments = request.documents
                .where(
                  (document) => reviewedDocumentKeys.contains(
                    documentReviewKey(document),
                  ),
                )
                .toList(growable: false);
            final packetFields = bloodRequestReviewPacketFields(
              request,
              requester: requester,
              documents: reviewedDocuments,
              reviewedDocumentKinds: reviewedKinds,
            );
            final missingPacketFields =
                missingRequiredTabangPdfFields(packetFields);
            final packetReady = missingPacketFields.isEmpty;
            final missingItems = missingPacketFields.map((field) {
              const documentPrefix = 'Required document: ';
              if (field.startsWith(documentPrefix)) {
                final kind = field.substring(documentPrefix.length);
                final attachmentExists = request.documents.any(
                  (document) => document.kind == kind && document.hasPreview,
                );
                return attachmentExists
                    ? 'Review and confirm $kind'
                    : 'Attach $kind';
              }
              return field;
            }).toList(growable: false);

            Future<void> openRequestPdf() async {
              final fields = [
                ...packetFields,
                TabangPdfField(
                  'Further action required',
                  missingItems.isEmpty ? 'None' : missingItems.join('; '),
                  requiredForExport: false,
                ),
                TabangPdfField(
                  'Chapter document review',
                  packetReady
                      ? 'All required documents reviewed and confirmed'
                      : '${reviewedKinds.length} of '
                            '${RequestDocuments.required.length} required '
                            'documents reviewed and confirmed',
                  requiredForExport: false,
                ),
              ];

              if (!packetReady) {
                Navigator.of(dialogContext).push(
                  MaterialPageRoute<void>(
                    builder: (_) => TabangPdfPreviewPage(
                      title: 'Blood request preview',
                      buildBytes: () => buildTabangFormPdfBytes(
                        title: 'Blood request record',
                        subtitle:
                            'Request ${request.id} · Staff copy · Preview only',
                        fields: fields,
                      ),
                    ),
                  ),
                );
                return;
              }

              try {
                await printTabangFormPdf(
                  title: 'Blood request record',
                  subtitle: 'Request ${request.id} · Staff copy',
                  fileName: 'tabang-blood-request.pdf',
                  fields: fields,
                );
              } catch (error) {
                if (!dialogContext.mounted) return;
                ScaffoldMessenger.of(dialogContext).showSnackBar(
                  TabangSnackBar(
                    content: Text('Could not prepare the request PDF: $error'),
                  ),
                );
              }
            }

            return AlertDialog(
              title: Text('Request ${request.id}'),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Patient: ${request.patientAlias}'),
                      Text(
                        'Need: ${request.bloodType.label} · '
                        '${request.component.label} · ${request.unitsNeeded} unit(s)',
                      ),
                      Text(
                        'Urgency: ${request.urgency.label} · ${request.urgency.detail}',
                      ),
                      Text('Status: ${request.status.label}'),
                      Text(
                        'Responses: $selectedCount selected · '
                        '${responders.length} response(s)',
                      ),
                      Text('Hospital: ${request.hospital}'),
                      Text('Barangay: ${request.barangay}'),
                      Text('Source: ${request.source.label}'),
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 4,
                          runSpacing: 2,
                          children: [
                            const Text('Requested by'),
                            UserMention(userId: request.requesterId),
                            if (responders.isNotEmpty) ...[
                              const SizedBox(width: 6),
                              const Text('· Responders:'),
                              for (final response in responders)
                                UserMention(
                                  userId: response.donorId,
                                  fallback: response.donorAlias,
                                ),
                            ],
                          ],
                        ),
                      ),
                      if (request.scheduledFor != null)
                        Text(
                          'Booked slot: ${formatDateTime(request.scheduledFor!)}',
                        ),
                      if (request.documents.isNotEmpty) ...[
                        const SizedBox(height: TabangSpace.sm),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Documents',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: dialogContext.textColor,
                                ),
                              ),
                            ),
                            Text(
                              '${reviewedKinds.length}/${RequestDocuments.required.length} reviewed',
                              style: TextStyle(
                                fontSize: 11,
                                color: packetReady
                                    ? TabangColors.success
                                    : dialogContext.textMuted,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        RequestDocumentList(
                          documents: request.documents,
                          currentUser: widget.user,
                          dense: true,
                          isDocumentReviewed: (document) =>
                              reviewedDocumentKeys.contains(
                                documentReviewKey(document),
                              ),
                          onReviewChanged: (document, reviewed) {
                            setDialogState(() {
                              final key = documentReviewKey(document);
                              if (reviewed) {
                                reviewedDocumentKeys.add(key);
                              } else {
                                reviewedDocumentKeys.remove(key);
                              }
                            });
                          },
                        ),
                      ],
                      if (!packetReady) ...[
                        const SizedBox(height: TabangSpace.sm),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(TabangSpace.sm),
                          decoration: BoxDecoration(
                            color: dialogContext.surfaceAlt,
                            borderRadius: BorderRadius.circular(TabangRadius.xs),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'PDF preview only — still needed',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: dialogContext.textColor,
                                ),
                              ),
                              const SizedBox(height: 4),
                              for (final item in missingItems)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 2),
                                  child: Text(
                                    '• $item',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: dialogContext.textMuted,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                      if (request.assignedUnitIds.isNotEmpty)
                        Text('Held units: ${request.assignedUnitIds.join(', ')}'),
                      if (request.staffFulfilmentNote != null) ...[
                        const SizedBox(height: TabangSpace.sm),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(TabangSpace.sm),
                          decoration: BoxDecoration(
                            color: dialogContext.infoBg,
                            borderRadius: BorderRadius.circular(TabangRadius.xs),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.info_outline,
                                size: 15,
                                color: dialogContext.isDark
                                    ? TabangColors.infoOnDark
                                    : TabangColors.info,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  request.staffFulfilmentNote!,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    height: 1.45,
                                    color: dialogContext.textColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (request.reviewNote != null &&
                          request.reviewNote!.trim().isNotEmpty)
                        Text('Review note: ${request.reviewNote}'),
                      if (request.note != null && request.note!.trim().isNotEmpty)
                        Text('Note: ${request.note}'),
                    ],
                  ),
                ),
              ),
              actions: [
                Tooltip(
                  message: packetReady
                      ? 'All required request details and documents are confirmed.'
                      : 'Preview only. Still needed: ${missingItems.join(', ')}.',
                  child: TextButton.icon(
                    onPressed: openRequestPdf,
                    icon: Icon(
                      packetReady
                          ? Icons.picture_as_pdf_outlined
                          : Icons.visibility_outlined,
                      size: 16,
                    ),
                    label: Text(
                      packetReady ? 'Print / Save PDF' : 'Preview PDF',
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: requester == null
                      ? null
                      : () {
                          showUserRecordDialog(
                            dialogContext,
                            requester,
                            allowPdfExport:
                                canPrintMemberDocuments(widget.user.role),
                          );
                        },
                  icon: Icon(
                    packetReady
                        ? Icons.verified_outlined
                        : Icons.pending_actions_outlined,
                    size: 16,
                    color: packetReady
                        ? TabangColors.success
                        : dialogContext.textMuted,
                  ),
                  label: const Text('Requester details'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Close'),
                ),
                if (widget.user.role.canFulfillRequests &&
                    request.canBeRejected) ...[
                  TextButton(
                    onPressed: () {
                      Navigator.pop(dialogContext);
                      _reject(context, request);
                    },
                    child: const Text('Reject'),
                  ),
                  if (request.isAwaitingReview)
                    FilledButton(
                      onPressed: () {
                        Navigator.pop(dialogContext);
                        _verify(context, request);
                      },
                      child: const Text('Verify'),
                    )
                  else if (request.canBeFulfilled)
                    FilledButton(
                      onPressed: () {
                        Navigator.pop(dialogContext);
                        _fulfil(context, request);
                      },
                      child: const Text('Mark fulfilled'),
                    ),
                ],
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _fulfil(BuildContext context, BloodRequest request) async {
    var ok = false;
    String? error;
    if (_liveMode) {
      try {
        ok = await AppRepository.supabase!.markRequestFulfilled(
          request.id,
          actorId: widget.user.id,
        );
        if (ok) await _loadLiveData();
      } catch (exception) {
        error = exception.toString();
      }
    } else {
      ok = _repo.markRequestFulfilled(
        request.id,
        actorId: widget.user.id,
      );
    }
    if (!mounted || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(
          ok
              ? '${request.id} marked fulfilled.'
              : error ??
                    request.staffFulfilmentNote ??
                    '${request.id} cannot be fulfilled in its current state.',
        ),
        action: ok && !_liveMode
            ? SnackBarAction(
                label: 'Undo',
                onPressed: () => _repo.reopenFulfilledRequest(
                  request.id,
                  actorId: widget.user.id,
                ),
              )
            : null,
      ),
    );
  }
}
