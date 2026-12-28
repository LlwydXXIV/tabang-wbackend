import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/app_repo.dart';
import '../../core/offline_sync_service.dart';
import '../../core/eligibility.dart';
import '../../core/models.dart';
import '../../core/request_ownership.dart';
import '../../core/repository.dart';
import '../../core/supabase/public_table_change_hub.dart';
import '../../theme.dart';
import '../../widgets/layout.dart';
import '../../widgets/blood_request_dialog.dart';
import '../../widgets/common.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/illustrations.dart';
import '../../widgets/request_document_list.dart';
import '../../widgets/tabang_dropdown.dart';
import '../../widgets/offline_status_banner.dart';

/// Blood request board.
///
/// This is the request half of the workflow described on p.21 of the paper.
/// Recipients post a need; the app checks whether compatible stock exists and
/// offers a blood-bank submission or a donor-network post. Donors see only
/// donor-network requests they are component-compatible with and eligible to
/// serve. A response is an offer, not a fulfilled unit: the requester selects a
/// donor, a private coordination thread is created, and only staff can mark the
/// request fulfilled after the donation is recorded.
/// Donors get three distinct views: the public donor-network feed (including
/// their own published posts, marked as theirs), their private submissions,
/// and the donation side.
enum _DonorRequestsTab { serve, mine, donate }

class RequestsPage extends StatefulWidget {
  const RequestsPage({
    super.key,
    required this.user,
    this.onOpenDonorHub,
    this.focusRequestId,
    this.focusRequestToken = 0,
  });

  final AppUser user;

  /// Opens Donor Hub, where the donor form and verification live.
  final VoidCallback? onOpenDonorHub;

  /// When set, the board scrolls to and highlights this request once it is
  /// laid out — the map's "Open in Requests" hand-off.
  final String? focusRequestId;

  /// Bumped by the shell on every hand-off. A counter rather than only the id
  /// so tapping the same request twice still scrolls back to it after the
  /// first highlight has cleared.
  final int focusRequestToken;

  @override
  State<RequestsPage> createState() => _RequestsPageState();
}

class _RequestsPageState extends State<RequestsPage> {
  final TabangRepository _repo = TabangRepository.instance;

  List<BloodRequest>? _liveRequests;
  Map<String, List<RequestResponse>> _liveResponsesByRequestId = {};
  List<BloodDrive>? _liveDrives;
  Map<String, int> _liveDriveInterestCounts = {};
  Set<String> _liveDriveInterestIds = {};
  final Set<String> _pendingDriveInterestIds = {};
  bool _loadingLiveDonations = false;
  String? _liveDonationsError;
  int _driveLoadGeneration = 0;
  final Set<String> _cancellingRequestIds = {};
  final Set<String> _editingRequestIds = {};
  final Set<String> _respondingRequestIds = {};
  bool _loading = true;
  String? _loadError;

  RequestUrgency? _urgencyFilter;

  /// Lifecycle filter: All, Awaiting verification, Open or Matched. The board
  /// lists verified community requests; a user's own unverified submissions
  /// stay in Mine, and staff review them in Operations. The filter still lets
  /// the requester narrow their own records.
  RequestStatus? _statusFilter;

  /// Donors get three tabs: public requests, their own submissions, and the
  /// donation side (drives, eligibility, what to bring).
  _DonorRequestsTab _donorTab = _DonorRequestsTab.serve;

  /// The request currently highlighted as the jump target.
  String? _focusRequestId;

  final GlobalKey _focusKey = GlobalKey();

  /// Clears the transient crimson outline once the user has had time to see
  /// where they landed. Without this the first jump target stayed outlined
  /// forever, even after another request was opened.
  Timer? _focusClearTimer;
  PublicTableChangeSubscription? _publicRequestSubscription;
  Timer? _publicRequestRefreshTimer;
  bool _liveLoadInProgress = false;
  bool _refreshRequestsAfterLoad = false;
  int _requestLoadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _focusRequestId = widget.focusRequestId;
    if (_focusRequestId != null) {
      _scheduleFocusScroll();
    }
    _repo.addListener(_refresh);
    if (AppRepository.isLive) {
      OfflineSyncService.instance.addListener(_onBackendStatusChanged);
      _publicRequestSubscription = AppRepository.supabase!.listenToPublicTables(
        {'request_public', 'blood_drives_public'},
        _schedulePublicRequestRefresh,
      );
      unawaited(_loadLiveDonationData());
    }
    _loadLiveRequests();
  }

  void _onBackendStatusChanged() {
    final offline = OfflineSyncService.instance;
    if (!mounted || !offline.hasCheckedConnection) return;
    if (!offline.isOnline) {
      _requestLoadGeneration++;
      _driveLoadGeneration++;
      setState(() {
        _liveRequests = const [];
        _liveResponsesByRequestId = {};
        _liveDrives = const [];
        _liveDriveInterestCounts = {};
        _liveDriveInterestIds = {};
        _pendingDriveInterestIds.clear();
        _loading = false;
        _loadingLiveDonations = false;
        _loadError = 'Connect to the internet to load live requests.';
        _liveDonationsError = 'Connect to the internet to load live drives.';
      });
    } else {
      unawaited(_loadLiveRequests(showLoading: true));
      unawaited(_loadLiveDonationData(showLoading: true));
    }
  }

  void _schedulePublicRequestRefresh(String _) {
    _publicRequestRefreshTimer?.cancel();
    _publicRequestRefreshTimer = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      unawaited(_loadLiveRequests());
      unawaited(_loadLiveDonationData());
    });
  }

  Future<void> _loadLiveDonationData({bool showLoading = false}) async {
    if (!AppRepository.isLive) return;
    if (OfflineSyncService.instance.hasCheckedConnection &&
        !OfflineSyncService.instance.isOnline) {
      _onBackendStatusChanged();
      return;
    }
    final backend = AppRepository.supabase;
    final authenticatedUserId = backend?.auth.currentUser?.id;
    if (backend == null ||
        authenticatedUserId == null ||
        authenticatedUserId != widget.user.id) {
      if (mounted) {
        setState(() {
          _liveDrives = const [];
          _liveDriveInterestCounts = {};
          _liveDriveInterestIds = {};
          _liveDonationsError = 'Sign in again to load blood drives.';
          _loadingLiveDonations = false;
        });
      }
      return;
    }

    final generation = ++_driveLoadGeneration;
    if ((showLoading || _liveDrives == null) && mounted) {
      setState(() {
        _loadingLiveDonations = true;
        _liveDonationsError = null;
      });
    }

    try {
      final values = await Future.wait<Object>([
        backend.drives(),
        backend.driveInterestSummary(),
      ]);
      final drives = values[0] as List<BloodDrive>;
      final summaryRows = values[1] as List<Map<String, dynamic>>;
      final counts = <String, int>{};
      final interested = <String>{};
      for (final row in summaryRows) {
        final driveId = row['drive_id'] as String?;
        if (driveId == null) continue;
        counts[driveId] = (row['interested_count'] as num?)?.toInt() ?? 0;
        if (row['is_interested'] == true) interested.add(driveId);
      }

      if (!mounted ||
          generation != _driveLoadGeneration ||
          backend.auth.currentUser?.id != authenticatedUserId ||
          (OfflineSyncService.instance.hasCheckedConnection &&
              !OfflineSyncService.instance.isOnline)) {
        return;
      }
      setState(() {
        _liveDrives = drives;
        _liveDriveInterestCounts = counts;
        _liveDriveInterestIds = interested;
        _liveDonationsError = null;
        _loadingLiveDonations = false;
      });
    } catch (error, stackTrace) {
      debugPrint('Failed to load live blood drives: $error');
      debugPrintStack(stackTrace: stackTrace);
      if (!mounted || generation != _driveLoadGeneration) return;
      setState(() {
        _liveDrives = const [];
        _liveDriveInterestCounts = {};
        _liveDriveInterestIds = {};
        _liveDonationsError =
            'Blood drives are unavailable. Check your internet connection.';
        _loadingLiveDonations = false;
      });
    }
  }

  Future<void> _toggleLiveDriveInterest(BloodDrive drive) async {
    if (!await showInternetRequiredDialog(
      context,
      action: 'change your blood-drive registration',
    )) {
      return;
    }
    final backend = AppRepository.supabase;
    if (backend == null || _pendingDriveInterestIds.contains(drive.id)) return;
    setState(() => _pendingDriveInterestIds.add(drive.id));
    try {
      final joined = await backend.toggleDriveInterestLive(drive.id);
      await _loadLiveDonationData();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text(
            joined
                ? 'You are on the list for ${drive.title}.'
                : 'You left the list for ${drive.title}.',
          ),
        ),
      );
    } catch (error, stackTrace) {
      debugPrint('Failed to update drive interest: $error');
      debugPrintStack(stackTrace: stackTrace);
      final registrationClosed = error
          .toString()
          .toLowerCase()
          .contains('drive_registration_closed');
      if (registrationClosed) {
        await _loadLiveDonationData();
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text(
            registrationClosed
                ? 'Registration for this drive has closed. The drive details were refreshed.'
                : 'Could not update your drive registration. Please try again.',
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _pendingDriveInterestIds.remove(drive.id));
      }
    }
  }

  Future<void> _loadLiveRequests({bool showLoading = false}) async {
    if (AppRepository.isLive &&
        OfflineSyncService.instance.hasCheckedConnection &&
        !OfflineSyncService.instance.isOnline) {
      _onBackendStatusChanged();
      return;
    }
    if (!AppRepository.isLive) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = null;
        });
      }
      return;
    }

    final liveRepository = AppRepository.supabase;
    final authenticatedUserId = liveRepository?.auth.currentUser?.id;
    if (liveRepository == null ||
        authenticatedUserId == null ||
        authenticatedUserId.isEmpty ||
        authenticatedUserId != widget.user.id) {
      if (mounted) {
        setState(() {
          _liveRequests = null;
          _liveResponsesByRequestId = {};
          _loadError = null;
          _loading = false;
        });
      }
      return;
    }

    final loadGeneration = _requestLoadGeneration;

    if (showLoading && mounted) {
      setState(() => _loading = true);
    }

    if (_liveLoadInProgress) {
      _refreshRequestsAfterLoad = true;
      return;
    }
    _liveLoadInProgress = true;

    try {
      final publicReqs = await liveRepository.getPublicRequests();
      final myReqs = await liveRepository.getMyRequests(
        authenticatedUserId: authenticatedUserId,
      );
      final ownResponseLists = await Future.wait(
        myReqs.map(
          (request) async => MapEntry(
            request.id,
            await liveRepository.requestResponses(request.id),
          ),
        ),
      );
      final myDonorResponses = await liveRepository.myRequestResponses(
        authenticatedUserId: authenticatedUserId,
      );
      final responseMap = <String, List<RequestResponse>>{};
      for (final entry in ownResponseLists) {
        responseMap[entry.key] = entry.value;
      }
      for (final response in myDonorResponses) {
        responseMap.putIfAbsent(response.requestId, () => []).add(response);
      }

      if (!mounted ||
          loadGeneration != _requestLoadGeneration ||
          liveRepository.auth.currentUser?.id != authenticatedUserId ||
          widget.user.id != authenticatedUserId) {
        return;
      }

      setState(() {
        _liveRequests = mergeRequestSnapshots(
          ownRequests: myReqs,
          publicRequests: publicReqs,
        );
        _liveResponsesByRequestId = responseMap;
        _loadError = null;
        _loading = false;
      });
    } catch (e, stackTrace) {
      debugPrint('Failed to load requests: $e');
      debugPrintStack(stackTrace: stackTrace);

      if (!mounted ||
          loadGeneration != _requestLoadGeneration ||
          liveRepository.auth.currentUser?.id != authenticatedUserId ||
          widget.user.id != authenticatedUserId) {
        return;
      }

      setState(() {
        _liveRequests = const [];
        _liveResponsesByRequestId = {};
        _loadError =
            'Requests are unavailable. Check your internet connection.';
        _loading = false;
      });
    } finally {
      _liveLoadInProgress = false;
      if (_refreshRequestsAfterLoad && mounted) {
        _refreshRequestsAfterLoad = false;
        unawaited(_loadLiveRequests());
      }
    }
  }

  @override
  void dispose() {
    _focusClearTimer?.cancel();
    _publicRequestSubscription?.cancel();
    _publicRequestRefreshTimer?.cancel();
    _repo.removeListener(_refresh);
    if (AppRepository.isLive) {
      OfflineSyncService.instance.removeListener(_onBackendStatusChanged);
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(RequestsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.user.id != widget.user.id) {
      // A RequestsPage may stay in the shell's IndexedStack while the account
      // changes. Discard the old snapshot before loading the new auth user's
      // private requests.
      _requestLoadGeneration++;
      _liveRequests = null;
      _liveResponsesByRequestId = {};
      _loadError = null;
      _loading = AppRepository.isLive;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadLiveRequests(showLoading: true));
      });
    }
    if (widget.focusRequestToken != oldWidget.focusRequestToken) {
      _beginFocus(widget.focusRequestId);
    }
  }

  /// Makes the focused request visible before scrolling. Filters may hide it;
  /// for a donor, focusing an owned request opens Mine so private details and
  /// requester actions are shown even when that request is also public.
  void _beginFocus(String? requestId) {
    _focusClearTimer?.cancel();
    if (requestId == null) {
      _focusRequestId = null;
      return;
    }
    _focusRequestId = requestId;
    _urgencyFilter = null;
    _statusFilter = null;
    final request = _requestById(requestId);
    if (_isDonor && request != null) {
      _donorTab = _ownsRequest(request)
          ? _DonorRequestsTab.mine
          : _DonorRequestsTab.serve;
    }
    if (_focusRequestId != null) {
      _scheduleFocusScroll();
    }
  }

  BloodRequest? _requestById(String id) {
    final source = _liveRequests ?? _repo.requests;
    for (final request in source) {
      if (request.id == id) return request;
    }
    return null;
  }

  List<RequestResponse> _responsesForRequest(String requestId) =>
      AppRepository.isLive
      ? (_liveResponsesByRequestId[requestId] ?? const [])
      : _repo.responsesFor(requestId);

  RequestResponse? _responseForDonor(String requestId, String donorId) {
    if (!AppRepository.isLive) {
      return _repo.responseForDonor(requestId, donorId);
    }
    for (final response in _liveResponsesByRequestId[requestId] ?? const []) {
      if (response.donorId == donorId) return response;
    }
    return null;
  }

  String _responseDonorLabel(RequestResponse response) {
    if (AppRepository.isLive && response.donorAlias.isNotEmpty) {
      return response.donorAlias;
    }
    return _repo.userById(response.donorId)?.mapHandle ?? 'Donor';
  }

  void _scheduleFocusScroll() {
    // The list is lazy, so the target card may not exist on the first frame.
    // `cacheExtent` builds it when a focus is active; a second post-frame pass
    // covers the frame where that extent has only just been applied.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToFocus();
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToFocus());
    });
    _focusClearTimer = Timer(const Duration(milliseconds: 2800), () {
      if (!mounted || _focusRequestId == null) return;
      setState(() => _focusRequestId = null);
    });
  }

  void _scrollToFocus() {
    final ctx = _focusKey.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      alignment: 0.08,
    );
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  AppUser get _user => _repo.userById(widget.user.id) ?? widget.user;

  String? get _authenticatedUserId => AppRepository.isLive
      ? AppRepository.supabase?.auth.currentUser?.id
      : _user.id;

  bool _ownsRequest(BloodRequest request) =>
      requestBelongsToUser(request, _authenticatedUserId);

  bool get _isDonor => _user.role == UserRole.donor;

  List<BloodRequest> get _baseRequests {
    // If live, ONLY use live data (even if empty).
    // If not live, use in-memory.
    final source = AppRepository.isLive
        ? (_liveRequests ?? [])
        : _repo.requests;

    final own = source.where(_ownsRequest).toList(growable: false);

    if (_isDonor) {
      if (_donorTab == _DonorRequestsTab.mine) return own;

      // Requests is the public donor-network feed, not "other people's
      // requests". A donor's own published request remains visible here too;
      // _buildRequestCard marks it as theirs and suppresses response actions.
      return source
          .where((request) => request.acceptsDonorResponses)
          .toList(growable: false);
    }

    return [
      ...own,
      ...source.where(
        (request) => !_ownsRequest(request) && request.acceptsDonorResponses,
      ),
    ];
  }

  /// Faceted count: applies the candidate value for one of the two filters
  /// while keeping the other one at its current setting. Counting the
  /// dropdown's own current value would make every choice look like the whole
  /// board.
  int _requestCount({RequestUrgency? urgency, RequestStatus? status}) {
    return _baseRequests.where((r) {
      if (urgency != null && r.urgency != urgency) return false;
      if (status != null && r.status != status) return false;
      return true;
    }).length;
  }

  List<BloodRequest> get _visible {
    var list = _baseRequests;

    if (_urgencyFilter != null) {
      list = list.where((r) => r.urgency == _urgencyFilter).toList();
    }
    if (_statusFilter != null) {
      list = list.where((r) => r.status == _statusFilter).toList();
    }
    return _repo.prioritizedRequests(list);
  }

  @override
  Widget build(BuildContext context) {
    if (AppRepository.isLive &&
        AppRepository.supabase?.auth.currentUser?.id != widget.user.id) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    // The _visible getter already applies the filters using _baseRequests
    final requests = _visible;

    // A sliver list builds only the cards that are actually on screen. When a
    // map hand-off asks for one specific request, a large cache extent makes
    // sure that card exists so `ensureVisible` can find it.
    return RefreshIndicator(
      onRefresh: () => _loadLiveRequests(),
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        scrollCacheExtent: _focusRequestId == null
            ? null
            : const ScrollCacheExtent.pixels(12000),
        slivers: [
          if (_loadError != null && _liveRequests != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: context.pagePadding,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _loadError!,
                        style: const TextStyle(
                          color: TabangColors.crimson,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () =>
                          _loadLiveRequests(showLoading: _liveRequests == null),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              context.pagePadding.left,
              context.pagePadding.top,
              context.pagePadding.right,
              0,
            ),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  PageHeader(
                    title: 'Blood requests',
                    subtitle: _isDonor
                        ? _donorTab == _DonorRequestsTab.donate
                              ? 'Attend a drive, check your eligibility and see '
                                    'what staff asks for before a donation.'
                              : _donorTab == _DonorRequestsTab.mine
                              ? 'Requests you posted, with donor responses and '
                                    'fulfilment progress.'
                              : 'Public donor-network requests across Digos '
                                    'City. Your own published posts are marked '
                                    'as yours and cannot receive your response.'
                        : 'Community requests across Digos City, plus the ones '
                              'you posted. Only chapter staff can verify and '
                              'fulfil a request.',
                    actions: [
                      // Donors can need blood too: the same request form is
                      // available to every signed-in role.
                      OutlinedButton.icon(
                        onPressed: () => _showNewRequestDialog(context),
                        icon: const Icon(Icons.add, size: 15),
                        label: const Text('New request'),
                      ),
                    ],
                  ),
                  const SizedBox(height: TabangSpace.lg),

                  if (_isDonor)
                    if (context.isPhone)
                      TabangDropdown<_DonorRequestsTab>(
                        initialValue: _donorTab,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Requests view',
                          isDense: true,
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: _DonorRequestsTab.serve,
                            child: Text('Requests'),
                          ),
                          DropdownMenuItem(
                            value: _DonorRequestsTab.mine,
                            child: Text('My requests'),
                          ),
                          DropdownMenuItem(
                            value: _DonorRequestsTab.donate,
                            child: Text('Donation & drives'),
                          ),
                        ],
                        onChanged: (value) {
                          if (value == null) return;
                          setState(() => _donorTab = value);
                          if (value == _DonorRequestsTab.donate &&
                              AppRepository.isLive) {
                            unawaited(
                              _loadLiveDonationData(showLoading: true),
                            );
                          }
                        },
                      )
                    else
                      SegmentedButton<_DonorRequestsTab>(
                        segments: const [
                          ButtonSegment(
                            value: _DonorRequestsTab.serve,
                            icon: Icon(Icons.campaign_outlined, size: 16),
                            label: Text('Requests'),
                          ),
                          ButtonSegment(
                            value: _DonorRequestsTab.mine,
                            icon: Icon(Icons.assignment_ind_outlined, size: 16),
                            label: Text('Mine'),
                          ),
                          ButtonSegment(
                            value: _DonorRequestsTab.donate,
                            icon: Icon(
                              Icons.volunteer_activism_outlined,
                              size: 16,
                            ),
                            label: Text('Donate'),
                          ),
                        ],
                        selected: {_donorTab},
                        showSelectedIcon: false,
                        onSelectionChanged: (selection) {
                          final value = selection.first;
                          setState(() => _donorTab = value);
                          if (value == _DonorRequestsTab.donate &&
                              AppRepository.isLive) {
                            unawaited(
                              _loadLiveDonationData(showLoading: true),
                            );
                          }
                        },
                      ),
                  const SizedBox(height: TabangSpace.lg),

                  // Dropdown filters, matching the staff Inventory filter bars.
                  // One guide button sits at the end of the toolbar and explains
                  // both controls; two separate tips floated above the filters
                  // and broke the toolbar rhythm.
                  if (!_isDonor || _donorTab != _DonorRequestsTab.donate)
                    TabangFilterBar(
                      trailing: const HelpTip(
                        title: 'Urgency & request states',
                        message:
                            'Urgency\n'
                            'Critical — the patient needs units now; the '
                            'request is released as soon as a compatible unit '
                            'or donor is confirmed (minutes to a few hours).\n\n'
                            'Urgent — needed within 24–48 hours; the chapter '
                            'schedules the next available slot or drive.\n\n'
                            'Routine — planned use (for example before '
                            'surgery), usually three or more days out.\n\n'
                            'Urgency is chosen when the request is posted and '
                            'chapter staff can adjust it.\n\n'
                            'Request states\n'
                            'Awaiting verification — posted, but chapter staff '
                            'have not checked the documents and booked slot '
                            'yet; donors cannot respond until it is verified.\n\n'
                            'Open — verified and broadcast to the donor '
                            'network; compatible donors can respond.\n\n'
                            'Matched — the requester has chosen donor(s); the '
                            'chapter records the donation and marks it '
                            'fulfilled.\n\n'
                            'Fulfilled, Rejected and Cancelled are the closed '
                            'records.',
                      ),
                      filters: [
                        TabangDropdown<RequestUrgency?>(
                          initialValue: _urgencyFilter,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Urgency',
                            isDense: true,
                          ),
                          style: TextStyle(
                            fontSize: 12.5,
                            color: context.textColor,
                          ),
                          items: [
                            const DropdownMenuItem<RequestUrgency?>(
                              value: null,
                              child: Text('All urgencies'),
                            ),
                            ...RequestUrgency.values.map(
                              (u) => DropdownMenuItem<RequestUrgency?>(
                                value: u,
                                child: Text(u.label),
                              ),
                            ),
                          ],
                          onChanged: (v) => setState(() => _urgencyFilter = v),
                          countFor: (value) => _requestCount(
                            urgency: value,
                            status: _statusFilter,
                          ),
                        ),
                        TabangDropdown<RequestStatus?>(
                          initialValue: _statusFilter,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'State',
                            isDense: true,
                          ),
                          style: TextStyle(
                            fontSize: 12.5,
                            color: context.textColor,
                          ),
                          items: [
                            const DropdownMenuItem<RequestStatus?>(
                              value: null,
                              child: Text('Any state'),
                            ),
                            ...RequestStatus.values.map(
                              (s) => DropdownMenuItem<RequestStatus?>(
                                value: s,
                                child: Text(s.label),
                              ),
                            ),
                          ],
                          onChanged: (v) => setState(() => _statusFilter = v),
                          countFor: (value) => _requestCount(
                            urgency: _urgencyFilter,
                            status: value,
                          ),
                        ),
                      ],
                    ),
                  if (!_isDonor || _donorTab != _DonorRequestsTab.donate)
                    const SizedBox(height: TabangSpace.lg),
                ],
              ),
            ),
          ),
          if (_isDonor && _donorTab == _DonorRequestsTab.donate)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                context.pagePadding.left,
                0,
                context.pagePadding.right,
                context.pagePadding.bottom,
              ),
              sliver: SliverToBoxAdapter(child: _buildDonateTab(context)),
            )
          else if (_loadError != null && _liveRequests == null)
            SliverPadding(
              padding: context.pagePadding,
              sliver: SliverToBoxAdapter(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Could not load requests',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: context.textColor,
                      ),
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    Text(
                      _loadError!,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.textMuted),
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TextButton.icon(
                      onPressed: () => _loadLiveRequests(showLoading: true),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            )
          else if (requests.isEmpty)
            SliverPadding(
              padding: context.pagePadding,
              sliver: SliverToBoxAdapter(
                child: EmptyState(
                  art: TabangArt.requests,
                  title: _isDonor
                      ? _donorTab == _DonorRequestsTab.mine
                            ? 'No requests yet'
                            : 'No matching requests'
                      : 'No requests yet',
                  message: _isDonor
                      ? _donorTab == _DonorRequestsTab.mine
                            ? 'Create a request to check blood-bank stock and, '
                                  'if needed, post to the donor network.'
                            : 'Nothing compatible is open right now. Check back '
                                  'later.'
                      : 'Create a request to check blood-bank stock and, if '
                            'needed, post to the donor network.',
                ),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                context.pagePadding.left,
                0,
                context.pagePadding.right,
                context.pagePadding.bottom,
              ),
              sliver: SliverList.builder(
                itemCount: requests.length,
                itemBuilder: (context, i) {
                  final isFocus = requests[i].id == _focusRequestId;
                  return Padding(
                    key: isFocus ? _focusKey : null,
                    padding: const EdgeInsets.only(bottom: TabangSpace.md),
                    child: _buildRequestCard(
                      context,
                      requests[i],
                      isOwn: _ownsRequest(requests[i]),
                      highlighted: isFocus,
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  /// The donor side of the Requests page: drives to attend, eligibility
  /// timing, and what staff asks for before a donation.
  Widget _buildDonateTab(BuildContext context) {
    final user = _user;
    final eligibility = EligibilityEngine.evaluate(user);
    final availableDrives = AppRepository.isLive
        ? (_liveDrives ?? const <BloodDrive>[])
        : _repo.drives;
    final drives = availableDrives
        .where((d) => d.status != 'Completed')
        .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!user.bloodCardVerified)
          SurfaceCard(
            highlighted: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.verified_user_outlined,
                      size: 18,
                      color: TabangColors.crimson,
                    ),
                    const SizedBox(width: TabangSpace.sm),
                    Expanded(
                      child: Text(
                        'Finish donor verification first',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          color: context.textColor,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'You can join a drive list now, but the chapter verifies '
                  'your blood card before you donate. Bring your ID and finish '
                  'the interview, examination and screening.',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: context.textMuted,
                  ),
                ),
                const SizedBox(height: TabangSpace.md),
                if (widget.onOpenDonorHub != null)
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: widget.onOpenDonorHub,
                      icon: const Icon(Icons.edit_note_outlined, size: 17),
                      label: const Text('Open Donor hub'),
                    ),
                  ),
              ],
            ),
          )
        else
          SurfaceCard(
            child: Row(
              children: [
                Icon(
                  eligibility.isEligible
                      ? Icons.check_circle_outline
                      : Icons.schedule,
                  size: 20,
                  color: eligibility.isEligible
                      ? TabangColors.success
                      : TabangColors.warning,
                ),
                const SizedBox(width: TabangSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        eligibility.isEligible
                            ? 'You are eligible to donate'
                            : 'Not yet eligible',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: context.textColor,
                        ),
                      ),
                      Text(
                        eligibility.isEligible
                            ? 'Whole blood, platelets and plasma can all be '
                                  'accepted at the chapter today.'
                            : eligibility.daysRemaining > 0
                            ? 'Next window opens in '
                                  '${eligibility.daysRemaining} day'
                                  '${eligibility.daysRemaining == 1 ? '' : 's'}.'
                            : 'Chapter staff will confirm your next '
                                  'donation window.',
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.45,
                          color: context.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: TabangSpace.xl),
        const SectionLabel('Blood drives you can join'),
        if (AppRepository.isLive &&
            _loadingLiveDonations &&
            _liveDrives == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: TabangSpace.xl),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (AppRepository.isLive && _liveDonationsError != null)
          SurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _liveDonationsError!,
                  style: TextStyle(color: context.textMuted),
                ),
                const SizedBox(height: TabangSpace.sm),
                TextButton.icon(
                  onPressed: () =>
                      unawaited(_loadLiveDonationData(showLoading: true)),
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Retry'),
                ),
              ],
            ),
          )
        else if (drives.isEmpty)
          const EmptyState(
            art: TabangArt.inventory,
            title: 'No drives scheduled',
          )
        else
          for (final drive in drives)
            Padding(
              padding: const EdgeInsets.only(bottom: TabangSpace.md),
              child: _buildDonateDriveCard(context, drive),
            ),
        const SizedBox(height: TabangSpace.lg),
        const SectionLabel('What to bring'),
        SurfaceCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final requirement in kDonorRequirements)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.check_circle_outline,
                        size: 16,
                        color: TabangColors.crimson.withValues(alpha: 0.8),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          requirement,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color: context.textColor,
                          ),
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

  Widget _buildDonateDriveCard(BuildContext context, BloodDrive drive) {
    final live = AppRepository.isLive;
    final interested = live
        ? _liveDriveInterestIds.contains(drive.id)
        : _repo.isInterestedInDrive(drive.id, _user.id);
    final attending = live
        ? (_liveDriveInterestCounts[drive.id] ?? 0)
        : _repo.driveInterestCount(drive.id);
    final pending = _pendingDriveInterestIds.contains(drive.id);
    final registrationOpen =
        drive.isOpenForRegistration && drive.endsAt.isAfter(DateTime.now());

    return SurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.place, size: 18, color: TabangColors.crimson),
              const SizedBox(width: TabangSpace.sm),
              Expanded(
                child: Text(
                  drive.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: context.textColor,
                  ),
                ),
              ),
              StatusPill(
                drive.status,
                tone: drive.status == 'Ongoing' ? Tone.success : Tone.info,
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${drive.venue} · ${formatDateTime(drive.startsAt)}',
            style: TextStyle(fontSize: 12.5, color: context.textMuted),
          ),
          const SizedBox(height: 2),
          Text(
            '$attending donor${attending == 1 ? '' : 's'} on the chapter list · '
            'around ${drive.expectedDonors} expected',
            style: TextStyle(fontSize: 12, color: context.textMuted),
          ),
          const SizedBox(height: TabangSpace.sm),
          SizedBox(
            width: double.infinity,
            child: interested
                ? OutlinedButton.icon(
                    onPressed: pending
                        ? null
                        : () async {
                            // Leaving the list is easy to do by accident and
                            // the button sits under a thumb, so confirm first.
                            final leave = await confirmAction(
                              context,
                              title: 'Leave this drive?',
                              message:
                                  'You will be taken off the chapter list for '
                                  '${drive.title}. You can join again only while '
                                  'registration is open.',
                              confirmLabel: 'Leave',
                              destructive: true,
                            );
                            if (!leave || !mounted) return;
                            if (live) {
                              await _toggleLiveDriveInterest(drive);
                            } else {
                              setState(
                                () => _repo.toggleDriveInterest(
                                  drive.id,
                                  _user.id,
                                ),
                              );
                            }
                          },
                    icon: const Icon(Icons.check, size: 16),
                    label: const Text('On the list — tap to leave'),
                  )
                : FilledButton.tonalIcon(
                    onPressed: pending || !registrationOpen
                        ? null
                        : live
                        ? () => _toggleLiveDriveInterest(drive)
                        : () => setState(
                            () => _repo.toggleDriveInterest(drive.id, _user.id),
                          ),
                    icon: Icon(
                      registrationOpen
                          ? Icons.volunteer_activism_outlined
                          : Icons.event_busy_outlined,
                      size: 16,
                    ),
                    label: Text(
                      registrationOpen
                          ? 'Join this drive'
                          : 'Registration closed',
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildRequestCard(
    BuildContext context,
    BloodRequest request, {
    required bool isOwn,
    bool highlighted = false,
  }) {
    final responses = _responsesForRequest(request.id);
    final myResponse = _isDonor
        ? _responseForDonor(request.id, _user.id)
        : null;
    final compatibleDonors = AppRepository.isLive
        ? null
        : _repo.compatibleDonorsForRequest(request).length;
    final compatibleUnits = AppRepository.isLive
        ? null
        : _repo
              .compatibleUnitsFor(
                recipientType: request.bloodType,
                component: request.component,
              )
              .length;

    final progress = request.unitsNeeded == 0
        ? 0.0
        : (request.unitsFulfilled / request.unitsNeeded).clamp(0.0, 1.0);
    final canCancel = AppRepository.isLive
        ? request.status == RequestStatus.pendingReview ||
              request.status == RequestStatus.open ||
              request.status == RequestStatus.matched
        : request.status != RequestStatus.fulfilled &&
              request.status != RequestStatus.cancelled;
    final channelDetails = request.source == RequestSource.bloodBank
        ? AppRepository.isLive
              ? 'Blood bank · processed by chapter staff'
              : 'Blood bank · $compatibleUnits compatible unit'
                    '${compatibleUnits == 1 ? '' : 's'} in stock, processed by chapter staff'
        : AppRepository.isLive
        ? 'Donor network · eligible donors can respond'
        : 'Donor network · $compatibleDonors compatible eligible donor'
              '${compatibleDonors == 1 ? '' : 's'} can respond';

    // Only the transient jump target outlines the card. Urgency is already a
    // pill, so a permanent crimson border on every critical request made the
    // locator outline ambiguous and look stuck after the next hand-off.
    //
    // The whole card is the affordance for the full record: the three-dot menu
    // repeated "View details" and made the request board look like a settings
    // list. Cancel request stays as an explicit button in the footer.
    return SurfaceCard(
      highlighted: highlighted,
      onTap: () => _showRequestDetails(context, request, isOwn: isOwn),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header: one chip, one title, and the status + urgency markers in
          // the top-right corner. The old row packed up to four pills next to
          // the patient alias and read as noise.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              BloodTypeChip(request.bloodType, size: 44),
              const SizedBox(width: TabangSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            request.patientAlias,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.2,
                              color: context.textColor,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (isOwn) ...[
                          const SizedBox(width: 6),
                          Text(
                            '· your request',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: context.textMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${request.component.label} · '
                      '${request.unitsNeeded} unit'
                      '${request.unitsNeeded == 1 ? '' : 's'}',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: context.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: TabangSpace.sm),
              // Status and urgency share the top-right corner, matching every
              // other request card. The width cap keeps "Awaiting
              // verification" from pushing the patient name out of view.
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 132),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    StatusPill(
                      request.status.label,
                      tone: toneForRequest(request.status),
                      dense: true,
                    ),
                    const SizedBox(height: 4),
                    StatusPill(
                      request.urgency.label,
                      tone: toneForUrgency(request.urgency),
                      dense: true,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: TabangSpace.md),

          // Location and time get their own quiet line.
          Row(
            children: [
              Expanded(
                child: _meta(
                  context,
                  Icons.local_hospital_outlined,
                  request.hospital,
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Wrap(
            spacing: TabangSpace.lg,
            runSpacing: 4,
            children: [
              _meta(context, Icons.place_outlined, request.barangay),
              // A reviewed request reads "Verified" so staff approval is
              // visible inside the list, not only in the full record.
              if (request.reviewedById != null &&
                  request.status != RequestStatus.pendingReview &&
                  request.status != RequestStatus.rejected &&
                  request.status != RequestStatus.cancelled)
                const StatusPill(
                  'Verified',
                  tone: Tone.success,
                  icon: Icons.verified_outlined,
                  dense: true,
                ),
              if (request.scheduledFor != null)
                _meta(
                  context,
                  Icons.event_available_outlined,
                  'Slot ${formatDateTime(request.scheduledFor!)}',
                )
              else
                _meta(
                  context,
                  Icons.schedule,
                  formatRelative(request.createdAt),
                ),
            ],
          ),

          // The requester sees where the review stands: waiting for staff, or
          // rejected with the reason staff entered.
          if (isOwn && request.isAwaitingReview) ...[
            const SizedBox(height: TabangSpace.md),
            _reviewNotice(
              context,
              icon: Icons.pending_actions_outlined,
              color: TabangColors.warning,
              text:
                  'Awaiting chapter verification. Staff are checking the '
                  'documents and the booked slot before this request is '
                  'posted or held from stock.',
            ),
          ] else if (isOwn && request.status == RequestStatus.rejected) ...[
            const SizedBox(height: TabangSpace.md),
            _reviewNotice(
              context,
              icon: Icons.assignment_late_outlined,
              color: TabangColors.danger,
              text:
                  'Rejected by chapter staff: '
                  '${request.reviewNote ?? 'No reason recorded.'}',
            ),
          ] else if (isOwn &&
              (request.status == RequestStatus.matched ||
                  request.status == RequestStatus.open ||
                  request.status == RequestStatus.fulfilled)) ...[
            // The requester must be able to tell verification happened, not
            // just notice that the pending notice vanished.
            const SizedBox(height: TabangSpace.md),
            _reviewNotice(
              context,
              icon: Icons.verified_outlined,
              color: TabangColors.success,
              text: request.status == RequestStatus.fulfilled
                  ? 'Verified and fulfilled by chapter staff. Thank you — '
                        'this donation is recorded in the chapter activity log.'
                  : request.source == RequestSource.bloodBank
                  ? 'Verified by chapter staff — your slot is confirmed and '
                        'compatible units are held for you. '
                        '${request.assignedUnitIds.isEmpty ? '' : '${request.assignedUnitIds.length} unit${request.assignedUnitIds.length == 1 ? '' : 's'} on hold. '}'
                        'Staff will notify you when the units are released.'
                  : 'Verified by chapter staff — your slot is confirmed and '
                        'the request is visible to compatible donors. New '
                        'responses appear on this card.',
            ),
          ],

          // The clinical note is part of the private medical record. It is
          // shown to the requester here and to chapter staff in the review
          // queue, never to another community user reading the board.
          if (isOwn && request.note != null) ...[
            const SizedBox(height: TabangSpace.md),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(TabangSpace.md),
              decoration: BoxDecoration(
                color: context.surfaceAlt,
                borderRadius: BorderRadius.circular(TabangRadius.sm),
              ),
              child: Text(
                request.note!,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: context.textColor,
                ),
              ),
            ),
          ],

          const SizedBox(height: TabangSpace.md),
          // Fulfilment is one line with a bar instead of a third meta pill.
          Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(TabangRadius.pill),
                  child: LinearProgressIndicator(
                    minHeight: 6,
                    value: progress,
                    color: progress >= 1
                        ? TabangColors.success
                        : TabangColors.crimson,
                  ),
                ),
              ),
              const SizedBox(width: TabangSpace.sm),
              Text(
                '${request.unitsFulfilled} of ${request.unitsNeeded} fulfilled',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: context.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: TabangSpace.md),
          // Status and source read as a single sentence, not two pills.
          Text(
            '${request.status.label} · $channelDetails',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.45,
              color: context.textMuted,
            ),
          ),
          if (isOwn && responses.isNotEmpty) ...[
            const SizedBox(height: TabangSpace.md),
            Divider(color: context.border),
            const SizedBox(height: TabangSpace.sm),
            Text(
              'Donor responses (${responses.length})',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: context.textColor,
                letterSpacing: 0.2,
              ),
            ),
            const SizedBox(height: TabangSpace.sm),
            ...responses.map(
              (response) => _buildResponseRow(context, request, response),
            ),
          ],
          const SizedBox(height: TabangSpace.md),
          // Wrap, not Row: on a phone the respond and cancel buttons stack
          // instead of overflowing their card.
          Wrap(
            spacing: TabangSpace.sm,
            runSpacing: TabangSpace.sm,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (myResponse != null)
                StatusPill(
                  myResponse.status == ResponseStatus.pending
                      ? 'Response sent'
                      : myResponse.status.label,
                  tone: myResponse.status == ResponseStatus.selected
                      ? Tone.success
                      : Tone.info,
                  dense: true,
                )
              else if (_isDonor &&
                  !isOwn &&
                  request.status == RequestStatus.open &&
                  request.source == RequestSource.donorNetwork)
                ElevatedButton.icon(
                  onPressed:
                      _canRespond(request) &&
                          !_respondingRequestIds.contains(request.id)
                      ? () => _respondToRequest(context, request)
                      : null,
                  icon: const Icon(Icons.volunteer_activism, size: 14),
                  label: Text(_respondLabel(request)),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: TabangSpace.lg,
                      vertical: TabangSpace.sm,
                    ),
                  ),
                ),
              if (isOwn &&
                  request.status == RequestStatus.pendingReview &&
                  AppRepository.isLive)
                OutlinedButton.icon(
                  onPressed: _editingRequestIds.contains(request.id)
                      ? null
                      : () => unawaited(_editOwnRequest(context, request)),
                  icon: _editingRequestIds.contains(request.id)
                      ? const SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.edit_outlined, size: 15),
                  label: const Text('Edit request'),
                ),
              if (isOwn && canCancel)
                OutlinedButton(
                  onPressed: _cancellingRequestIds.contains(request.id)
                      ? null
                      : () => unawaited(_cancelRequest(context, request)),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: TabangSpace.lg,
                      vertical: TabangSpace.sm,
                    ),
                  ),
                  child: _cancellingRequestIds.contains(request.id)
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Cancel request'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _reviewNotice(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String text,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(TabangSpace.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(TabangRadius.sm),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: TabangSpace.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: context.textColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Full record for one request, opened by tapping its card.
  void _showRequestDetails(
    BuildContext context,
    BloodRequest request, {
    required bool isOwn,
  }) {
    final responses = _responsesForRequest(request.id);
    final compatibleDonors = AppRepository.isLive
        ? null
        : _repo.compatibleDonorsForRequest(request).length;
    final compatibleUnits = AppRepository.isLive
        ? null
        : _repo
              .compatibleUnitsFor(
                recipientType: request.bloodType,
                component: request.component,
              )
              .length;
    final myResponse = _isDonor
        ? _responseForDonor(request.id, _user.id)
        : null;
    // Medical documents, staff review text and the requester's clinical note
    // are private to the requester and chapter staff. A donor browsing the
    // community board must never be able to open another person's uploads.
    final canSeePrivate = isOwn || _user.role.isAdminSide;
    final canRespond =
        _isDonor &&
        !isOwn &&
        myResponse == null &&
        request.acceptsDonorResponses &&
        _canRespond(request);

    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Row(
          children: [
            BloodTypeChip(request.bloodType, size: 32),
            const SizedBox(width: TabangSpace.md),
            Expanded(
              child: Text(
                request.patientAlias,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            StatusPill(
              request.urgency.label,
              tone: toneForUrgency(request.urgency),
              dense: true,
            ),
          ],
        ),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _detail(dialogContext, 'Request ID', request.id),
                _detail(dialogContext, 'Component', request.component.label),
                _detail(
                  dialogContext,
                  'Units',
                  '${request.unitsFulfilled} of ${request.unitsNeeded} '
                      'fulfilled',
                ),
                _detail(dialogContext, 'Patient facility', request.hospital),
                _detail(dialogContext, 'Barangay', request.barangay),
                _detail(
                  dialogContext,
                  'Urgency',
                  '${request.urgency.label} · ${request.urgency.detail}',
                ),
                _detail(dialogContext, 'Status', request.status.label),
                if (request.scheduledFor != null)
                  _detail(
                    dialogContext,
                    'Blood-bank slot',
                    formatDateTime(request.scheduledFor!),
                  ),
                _detail(
                  dialogContext,
                  'Posted',
                  formatRelative(request.createdAt),
                ),
                if (!canSeePrivate &&
                    (request.documents.isNotEmpty ||
                        (request.note != null && request.note!.isNotEmpty) ||
                        (request.reviewNote != null &&
                            request.reviewNote!.isNotEmpty))) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(TabangSpace.md),
                    decoration: BoxDecoration(
                      color: dialogContext.surfaceAlt,
                      borderRadius: BorderRadius.circular(TabangRadius.sm),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.lock_outline,
                          size: 16,
                          color: dialogContext.textMuted,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Medical documents and the requester\'s private '
                            'notes are visible only to the requester and '
                            'chapter staff.',
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.45,
                              color: dialogContext.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (canSeePrivate && request.documents.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Documents',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: dialogContext.textColor,
                    ),
                  ),
                  const SizedBox(height: 4),
                  RequestDocumentList(
                    documents: request.documents,
                    currentUser: widget.user,
                    dense: true,
                  ),
                ],
                if (canSeePrivate &&
                    request.reviewNote != null &&
                    request.reviewNote!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Chapter review note',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: dialogContext.textColor,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(TabangSpace.md),
                    decoration: BoxDecoration(
                      color: TabangColors.danger.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(TabangRadius.sm),
                    ),
                    child: Text(
                      request.reviewNote!,
                      style: const TextStyle(fontSize: 12.5, height: 1.5),
                    ),
                  ),
                ],
                _detail(
                  dialogContext,
                  'Channel',
                  request.source == RequestSource.bloodBank
                      ? AppRepository.isLive
                            ? 'Blood bank · processed by chapter staff'
                            : 'Blood bank · $compatibleUnits compatible unit'
                                  '${compatibleUnits == 1 ? '' : 's'} in stock'
                      : AppRepository.isLive
                      ? 'Donor network · eligible donors can respond'
                      : 'Donor network · $compatibleDonors compatible '
                            'eligible donor${compatibleDonors == 1 ? '' : 's'}',
                ),
                if (canSeePrivate &&
                    request.note != null &&
                    request.note!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Clinical note',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: dialogContext.textColor,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(TabangSpace.md),
                    decoration: BoxDecoration(
                      color: dialogContext.surfaceAlt,
                      borderRadius: BorderRadius.circular(TabangRadius.sm),
                    ),
                    child: Text(
                      request.note!,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.5,
                        color: dialogContext.textColor,
                      ),
                    ),
                  ),
                ],
                if (isOwn && responses.isNotEmpty) ...[
                  const SizedBox(height: TabangSpace.md),
                  Text(
                    'Donor responses (${responses.length})',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: dialogContext.textColor,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ...responses.map(
                    (response) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '• ${_responseDonorLabel(response)}'
                        ' · ${response.status.label} · '
                        '${formatRelative(response.createdAt)}',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: dialogContext.textMuted,
                        ),
                      ),
                    ),
                  ),
                ],
                if (myResponse != null) ...[
                  const SizedBox(height: TabangSpace.md),
                  Text(
                    'Your response: ${myResponse.status.label}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: dialogContext.textColor,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
          if (canRespond)
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(dialogContext);
                _respondToRequest(context, request);
              },
              icon: const Icon(Icons.volunteer_activism, size: 16),
              label: Text(_respondLabel(request)),
            ),
        ],
      ),
    );
  }

  Widget _detail(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 118,
            child: Text(
              label,
              style: TextStyle(fontSize: 12.5, color: context.textMuted),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: context.textColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _meta(BuildContext context, IconData icon, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: context.textMuted),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: context.textMuted),
          ),
        ),
      ],
    );
  }

  Widget _buildResponseRow(
    BuildContext context,
    BloodRequest request,
    RequestResponse response,
  ) {
    final donor = AppRepository.isLive
        ? null
        : _repo.userById(response.donorId);
    final donorLabel = AppRepository.isLive
        ? (response.donorAlias.isEmpty ? 'Donor' : response.donorAlias)
        : donor?.mapHandle ?? 'Donor';
    final eligibility = donor == null
        ? null
        : EligibilityEngine.evaluate(donor, component: request.component);
    final donorType = donor?.bloodType;
    final stillCompatible =
        donorType != null &&
        Compatibility.canDonateComponentTo(
          donorType,
          request.bloodType,
          request.component,
        );
    // A donor selected by another requester stays listed so the requester can
    // see what happened, but cannot be reserved twice from this queue.
    final commitment = AppRepository.isLive
        ? null
        : _repo.commitmentForDonor(
            response.donorId,
            excludingRequestId: request.id,
          );
    final canSelect =
        !AppRepository.isLive &&
        response.status == ResponseStatus.pending &&
        request.status == RequestStatus.open &&
        stillCompatible &&
        (eligibility?.isEligible ?? false) &&
        commitment == null;

    return Container(
      margin: const EdgeInsets.only(bottom: TabangSpace.sm),
      padding: const EdgeInsets.all(TabangSpace.sm),
      decoration: BoxDecoration(
        color: context.surfaceAlt,
        borderRadius: BorderRadius.circular(TabangRadius.xs),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 13,
            backgroundColor: TabangColors.crimson.withValues(alpha: 0.12),
            child: const Text(
              '#',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: TabangColors.crimson,
              ),
            ),
          ),
          const SizedBox(width: TabangSpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      donorLabel,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: context.textColor,
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (donor?.bloodType != null)
                      Text(
                        donor!.bloodType!.label,
                        style: TextStyle(
                          fontSize: 11,
                          color: context.textMuted,
                        ),
                      ),
                    if (donor?.shareBarangay ?? false) ...[
                      const SizedBox(width: 6),
                      Text(
                        donor!.barangay,
                        style: TextStyle(
                          fontSize: 11,
                          color: context.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
                if (response.message != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    response.message!,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.4,
                      color: context.textMuted,
                    ),
                  ),
                ],
                const SizedBox(height: 2),
                Text(
                  commitment != null
                      ? 'Coordinating request ${commitment.requestId} · still '
                            'visible, but cannot be selected twice'
                      : AppRepository.isLive
                      ? 'Response received · ${formatRelative(response.createdAt)}'
                      : eligibility == null
                      ? 'Donor record unavailable'
                      : eligibility.isEligible
                      ? 'Eligible now · responded '
                            '${formatRelative(response.createdAt)}'
                      : '${eligibility.summary} · responded '
                            '${formatRelative(response.createdAt)}',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: commitment != null
                        ? TabangColors.info
                        : eligibility != null &&
                              !eligibility.isEligible &&
                              eligibility.blocker == EligibilityBlocker.cooldown
                        ? TabangColors.warning
                        : context.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: TabangSpace.sm),
          if (response.status == ResponseStatus.selected)
            const StatusPill('Selected', tone: Tone.success, dense: true)
          else if (response.status == ResponseStatus.declined)
            const StatusPill('Declined', tone: Tone.neutral, dense: true)
          else if (commitment != null)
            const StatusPill('Coordinating', tone: Tone.info, dense: true)
          else if (canSelect)
            TextButton(
              onPressed: () => _selectResponse(context, request, response),
              child: const Text('Select donor'),
            ),
        ],
      ),
    );
  }

  bool _canRespond(BloodRequest request) {
    final type = _user.bloodType;
    if (type == null) return false;
    if (!Compatibility.canDonateComponentTo(
      type,
      request.bloodType,
      request.component,
    )) {
      return false;
    }
    return EligibilityEngine.evaluate(
      _user,
      component: request.component,
    ).isEligible;
  }

  String _respondLabel(BloodRequest request) {
    final type = _user.bloodType;
    if (type == null) return 'Blood type missing';
    if (!Compatibility.canDonateComponentTo(
      type,
      request.bloodType,
      request.component,
    )) {
      return 'Not compatible';
    }
    final eligibility = EligibilityEngine.evaluate(
      _user,
      component: request.component,
    );
    if (!eligibility.isEligible) {
      if (eligibility.blocker == EligibilityBlocker.cooldown) {
        return 'In cooldown';
      }
      return 'Not eligible';
    }
    return 'Respond';
  }

  Future<void> _editOwnRequest(
    BuildContext context,
    BloodRequest request,
  ) async {
    if (_editingRequestIds.contains(request.id) ||
        request.status != RequestStatus.pendingReview ||
        !_ownsRequest(request)) {
      return;
    }
    setState(() => _editingRequestIds.add(request.id));
    try {
      final updated = await showEditBloodRequestDialog(
        context,
        _user,
        request,
      );
      if (updated && mounted) {
        await _loadLiveRequests();
        if (!mounted || !context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const TabangSnackBar(
            content: Text('Your request was updated and chapter staff were notified.'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _editingRequestIds.remove(request.id));
      }
    }
  }

  Future<void> _cancelRequest(
    BuildContext context,
    BloodRequest request,
  ) async {
    if (_cancellingRequestIds.contains(request.id)) return;
    setState(() => _cancellingRequestIds.add(request.id));

    var succeeded = false;
    String? errorMessage;
    try {
      if (AppRepository.isLive) {
        succeeded = await AppRepository.supabase!.cancelRequest(request.id);
        if (!succeeded) {
          errorMessage = 'Supabase did not confirm cancellation.';
        }
      } else {
        succeeded = _repo.cancelRequest(request.id, actorId: _user.id);
        if (!succeeded) {
          errorMessage = 'This request can no longer be cancelled.';
        }
      }

      if (succeeded && AppRepository.isLive) {
        await _loadLiveRequests();
      }
    } catch (error) {
      errorMessage = _requestOperationMessage(error);
    } finally {
      if (mounted) {
        setState(() => _cancellingRequestIds.remove(request.id));
      }
    }

    if (!mounted || !context.mounted) return;
    final message = succeeded
        ? 'Request cancelled.'
        : (errorMessage ?? 'Request was not cancelled.');
    ScaffoldMessenger.of(context)
        .showSnackBar(TabangSnackBar(content: Text(message)));
  }

  String _requestOperationMessage(Object error) {
    final raw = error.toString().toLowerCase();
    if (raw.contains('not_authenticated')) {
      return 'Sign in again before changing this request.';
    }
    if (raw.contains('not_allowed') || raw.contains('request_not_allowed')) {
      return 'Your account is not allowed to make this change.';
    }
    if (raw.contains('cannot_cancel_request')) {
      return 'This request has already moved to a status that cannot be '
          'cancelled.';
    }
    if (raw.contains('request_not_found')) {
      return 'This request is no longer available. Refresh and try again.';
    }
    if (raw.contains('request_not_accepting_responses')) {
      return 'This request is closed or no longer accepting responses.';
    }
    if (raw.contains('request_owner_cannot_respond')) {
      return 'You cannot respond to your own request.';
    }
    if (raw.contains('duplicate_response')) {
      return 'You have already responded to this request.';
    }
    if (raw.contains('donor_not_eligible')) {
      return 'Your donor eligibility has changed, so this response was not '
          'sent.';
    }
    if (raw.contains('incompatible_blood_type')) {
      return 'Your blood type is not compatible with this request.';
    }
    if (raw.contains('donor_only')) {
      return 'Only verified donors can respond to requests.';
    }
    return 'Supabase could not complete the request. Please try again.';
  }

  void _respondToRequest(BuildContext context, BloodRequest request) {
    if (_respondingRequestIds.contains(request.id)) return;
    final eligibility = EligibilityEngine.evaluate(
      _user,
      component: request.component,
    );
    if (!eligibility.isEligible) {
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Not eligible right now'),
          content: Text(
            '${eligibility.summary}.\n\n'
            '${eligibility.eligibleFrom != null ? 'You can donate '
                      '${request.component.label.toLowerCase()} again from '
                      '${formatDate(eligibility.eligibleFrom!)}. ' : ''}'
            'TABANG enforces component-specific donation intervals to protect '
            'donor health.',
            style: const TextStyle(fontSize: 13, height: 1.6),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Understood'),
            ),
          ],
        ),
      );
      return;
    }

    setState(() => _respondingRequestIds.add(request.id));

    final message = TextEditingController();
    var sending = false;
    String? sendError;

    Future<void> sendResponse(
      BuildContext dialogContext,
      void Function(void Function()) setDialogState,
    ) async {
      if (sending) return;
      setDialogState(() {
        sending = true;
        sendError = null;
      });

      try {
        if (AppRepository.isLive &&
            !await showInternetRequiredDialog(
              dialogContext,
              action: 'send your response to this blood request',
            )) {
          setDialogState(() => sending = false);
          return;
        }
        if (AppRepository.isLive) {
          await AppRepository.supabase!.respondToRequest(
            requestId: request.id,
            message: message.text,
          );
          await _loadLiveRequests();
          if (dialogContext.mounted) Navigator.pop(dialogContext);
          if (mounted && context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const TabangSnackBar(
                content: Text(
                  'Response sent. The requester has been notified.',
                ),
              ),
            );
          }
          return;
        }

        final response = _repo.respondToRequest(
          requestId: request.id,
          donorId: _user.id,
          message: message.text,
        );
        if (response == null) {
          setDialogState(() {
            sending = false;
            sendError =
                'Could not send response. The request may have '
                'closed or your eligibility changed.';
          });
          return;
        }
        if (dialogContext.mounted) Navigator.pop(dialogContext);
        if (mounted && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const TabangSnackBar(
              content: Text('Response sent. The requester will be notified.'),
            ),
          );
        }
      } catch (error) {
        if (dialogContext.mounted) {
          setDialogState(() {
            sending = false;
            sendError = _requestOperationMessage(error);
          });
        }
      }
    }

    unawaited(
      showDialogAndWaitForTransition<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => PopScope(
            canPop: !sending,
            child: AlertDialog(
              title: const Text('Respond to request'),
              content: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Your anonymous handle "${_user.mapHandle}" and message '
                      'are shared with the requester so they can review your '
                      'response.',
                      style: const TextStyle(fontSize: 13, height: 1.6),
                    ),
                    const SizedBox(height: TabangSpace.md),
                    TextField(
                      controller: message,
                      enabled: !sending,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        labelText: 'Message to requester (optional)',
                        hintText: 'Availability, preferred schedule, questions',
                      ),
                    ),
                    if (sendError != null) ...[
                      const SizedBox(height: TabangSpace.sm),
                      Text(
                        sendError!,
                        style: const TextStyle(color: TabangColors.danger),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: sending
                      ? null
                      : () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: sending
                      ? null
                      : () => sendResponse(dialogContext, setDialogState),
                  child: sending
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Send response'),
                ),
              ],
            ),
          ),
        ),
      ).whenComplete(() {
        message.dispose();
        if (mounted) {
          setState(() => _respondingRequestIds.remove(request.id));
        }
      }),
    );
  }

  void _selectResponse(
    BuildContext context,
    BloodRequest request,
    RequestResponse response,
  ) {
    final donor = _repo.userById(response.donorId);
    final commitment = _repo.commitmentForDonor(
      response.donorId,
      excludingRequestId: request.id,
    );
    if (commitment != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text(
            '${donor?.mapHandle ?? 'This donor'} is already coordinating '
            'request ${commitment.requestId}. They stay visible here, but '
            'cannot be reserved for a second active request.',
          ),
        ),
      );
      return;
    }
    if (donor != null && !_repo.hasReciprocalChat(_user.id, donor.id)) {
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text(
            'Message ${donor.mapHandle} first. Both of you need to exchange at '
            'least one message before a donor can be selected.',
          ),
        ),
      );
      return;
    }

    final thread = _repo.selectResponse(
      responseId: response.id,
      selectedById: _user.id,
    );
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(
          thread == null
              ? 'Could not select this donor. They may no longer be eligible, '
                    'or the request may have closed.'
              : 'Donor selected. A private coordination thread is ready in '
                    'Messages.',
        ),
      ),
    );
  }

  void _showNewRequestDialog(BuildContext context) {
    unawaited(
      showBloodRequestDialog(
        context,
        _user,
      ).whenComplete(() => _loadLiveRequests()),
    );
  }
}
