import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:printing/printing.dart';

import 'package:material_ui/material_ui.dart';

import '../../core/app_repo.dart';
import '../../core/document_permissions.dart';
import '../../core/models.dart';
import '../../core/pdf_export.dart';
import '../../core/repository.dart';
import '../../theme.dart';
import '../../widgets/layout.dart';
import '../../widgets/barcode.dart';
import '../../widgets/common.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/illustrations.dart';
import '../../widgets/request_document_list.dart';
import '../../widgets/request_list_card.dart';
import '../../widgets/request_review_dialogs.dart';
import '../../widgets/user_record_dialog.dart';
import '../../widgets/tabang_dropdown.dart';
import '../../widgets/tabang_pdf_preview_page.dart';

/// Booked-slot states staff can filter by. Closed and fulfilled slots remain
/// visible so the complete appointment history is explicit.
enum _SlotFilter {
  all('All slots'),
  awaiting('Awaiting verification'),
  confirmed('Slot confirmed'),
  fulfilled('Fulfilled'),
  rejected('Rejected / cancelled');

  const _SlotFilter(this.label);
  final String label;
}

/// Inventory and request management for chapter staff.
///
/// Staff can change a unit's status, see expiry pressure, and work the request
/// queue. The previous build's inventory page was read-only and held a second,
/// divergent copy of the blood unit list.
class InventoryManagementPage extends StatefulWidget {
  const InventoryManagementPage({
    super.key,
    required this.currentUser,
    this.embedded = false,
    this.openRequestsToken = 0,
    this.focusRequestId,
    this.liveRequests,
    this.liveUnits,
    this.liveUsers,
    this.liveRemovedUnits,
    this.liveResponsesByRequestId = const {},
    this.onRequestChanged,
  });
  final AppUser currentUser;

  /// Embedded inside [OperationsWorkspacePage]: keeps the same tabs and
  /// actions but drops the large duplicate page header.
  final bool embedded;

  /// Bumped by the Operations workspace when something (the map request card)
  /// asks to land on the Requests tab. A counter rather than a bool so repeated
  /// requests still switch the tab even when it is already the target.
  final int openRequestsToken;

  /// The request to scroll to and highlight after [openRequestsToken] changes.
  final String? focusRequestId;

  final List<BloodRequest>? liveRequests;
  final List<BloodUnit>? liveUnits;
  final List<AppUser>? liveUsers;
  final List<RemovedUnitRecord>? liveRemovedUnits;
  final Map<String, List<RequestResponse>> liveResponsesByRequestId;
  final Future<void> Function()? onRequestChanged;

  @override
  State<InventoryManagementPage> createState() =>
      _InventoryManagementPageState();
}

class _InventoryManagementPageState extends State<InventoryManagementPage> {
  final TabangRepository _repo = TabangRepository.instance;

  BloodType? _typeFilter;
  UnitStatus? _statusFilter;
  int _tab = 0;

  /// Per-tab filters. Requests, booked slots and removed units each had none,
  /// so a busy queue could not be narrowed.
  BloodType? _requestTypeFilter;
  RequestStatus? _requestStatusFilter;
  RequestUrgency? _requestUrgencyFilter;
  BloodType? _slotTypeFilter;
  _SlotFilter _slotFilter = _SlotFilter.all;
  bool? _removedRestoredFilter;

  @override
  void initState() {
    super.initState();
    if (!AppRepository.isLive) _repo.addListener(_refresh);
  }

  @override
  void dispose() {
    _focusClearTimer?.cancel();
    if (!AppRepository.isLive) _repo.removeListener(_refresh);
    super.dispose();
  }

  @override
  void didUpdateWidget(InventoryManagementPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.openRequestsToken != oldWidget.openRequestsToken) {
      _tab = 1;
      // A jump target must be visible: clear the per-tab filters that could
      // hide it before scrolling.
      _requestTypeFilter = null;
      _requestStatusFilter = null;
      _requestUrgencyFilter = null;
      _focusRequestId = widget.focusRequestId;
      if (_focusRequestId == null) {
        _focusClearTimer?.cancel();
      } else {
        // Scroll the freshly-focused request into view after this frame lays
        // the list out.
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToFocus());
        _focusClearTimer?.cancel();
        _focusClearTimer = Timer(const Duration(milliseconds: 2800), () {
          if (!mounted || _focusRequestId == null) return;
          setState(() => _focusRequestId = null);
        });
      }
    }
  }

  /// The request currently highlighted as the jump target.
  String? _focusRequestId;

  /// Removes the transient crimson outline so it does not stay on the first
  /// request the map opened.
  Timer? _focusClearTimer;

  /// Key on the focused request's card, so [Scrollable.ensureVisible] can find
  /// it.
  final GlobalKey _focusKey = GlobalKey();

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

  AppUser? _userById(String? id) {
    if (id == null || id.isEmpty) return null;
    if (AppRepository.isLive) {
      for (final user in widget.liveUsers ?? const <AppUser>[]) {
        if (user.id == id) return user;
      }
      return null;
    }
    return _repo.userById(id);
  }

  List<RequestResponse> _responsesFor(String requestId) =>
      AppRepository.isLive
      ? (widget.liveResponsesByRequestId[requestId] ?? const [])
      : _repo.responsesFor(requestId);

  List<BloodUnit> get _units {
    final now = DateTime.now();
    // Use live units if available, fallback to in-memory
    final source = AppRepository.isLive
        ? (widget.liveUnits ?? const <BloodUnit>[])
        : _repo.units;

    final units = source.where((u) {
      if (_typeFilter != null && u.bloodType != _typeFilter) return false;
      if (_statusFilter != null && u.effectiveStatus(now) != _statusFilter) {
        return false;
      }
      return true;
    }).toList();

    units.sort((a, b) => b.collectedOn.compareTo(a.collectedOn));
    return units;
  }

  /// Faceted count for one unit filter: the candidate value replaces that
  /// facet, while the other active filter still applies.
  int _unitCount({BloodType? type, UnitStatus? status}) {
    final now = DateTime.now();
    final source = AppRepository.isLive
        ? (widget.liveUnits ?? const <BloodUnit>[])
        : _repo.units;
    return source.where((u) {
      if (type != null && u.bloodType != type) return false;
      if (status != null && u.effectiveStatus(now) != status) return false;
      return true;
    }).length;
  }

  /// Faceted count for the Requests tab filters.
  int _requestCount({
    BloodType? type,
    RequestStatus? status,
    RequestUrgency? urgency,
  }) {
    final source = AppRepository.isLive
        ? (widget.liveRequests ?? const <BloodRequest>[])
        : _repo.staffRequestQueue;
    return source.where((r) {
      if (type != null && r.bloodType != type) return false;
      if (status != null && r.status != status) return false;
      if (urgency != null && r.urgency != urgency) return false;
      return true;
    }).length;
  }

  /// Whether a booked slot belongs to one of the slot-state buckets.
  bool _matchesSlotFilter(BloodRequest request, _SlotFilter filter) {
    switch (filter) {
      case _SlotFilter.all:
        return true;
      case _SlotFilter.awaiting:
        return request.isAwaitingReview;
      case _SlotFilter.confirmed:
        return request.isBookedSlotConfirmed;
      case _SlotFilter.fulfilled:
        return request.status == RequestStatus.fulfilled;
      case _SlotFilter.rejected:
        return request.status == RequestStatus.rejected ||
            request.status == RequestStatus.cancelled;
    }
  }

  /// Faceted count for the Booked slots filters.
  int _slotCount({BloodType? type, required _SlotFilter state}) {
    final source = AppRepository.isLive
        ? (widget.liveRequests ?? const <BloodRequest>[])
              .where((request) => request.scheduledFor != null)
        : _repo.allScheduledRequests;
    return source.where((r) {
      if (type != null && r.bloodType != type) return false;
      return _matchesSlotFilter(r, state);
    }).length;
  }

  List<RemovedUnitRecord> get _removedRecords => AppRepository.isLive
      ? (widget.liveRemovedUnits ?? const <RemovedUnitRecord>[])
      : _repo.removedUnits;

  int _removedCount(bool? restored) {
    return _removedRecords
        .where((record) => restored == null || record.restored == restored)
        .length;
  }

  Future<void> _reloadLiveInventory() async {
    widget.onRequestChanged?.call();
  }

  Future<void> _changeUnitStatus(BloodUnit unit, UnitStatus status) async {
    try {
      if (AppRepository.isLive) {
        final ok = await AppRepository.supabase!.setBloodUnitStatus(
          unit.barcode,
          status,
        );
        if (!ok) throw StateError('The unit status was not changed.');
        await _reloadLiveInventory();
      } else {
        _repo.setUnitStatus(
          unit.barcode,
          status,
          actorId: widget.currentUser.id,
        );
      }
    } catch (error) {
      if (!mounted) return;
      final raw = error.toString();
      final message = raw.contains('unit_expired')
          ? 'Expired blood units are locked and cannot be edited or reclassified.'
          : raw.contains('release_reservation_first')
          ? 'Release this unit reservation before changing its status.'
          : raw.contains('staff_only')
          ? 'Your account does not have permission to change inventory.'
          : raw.contains('unit_not_found')
          ? 'This blood unit is no longer in stock. Refresh the inventory.'
          : 'Could not update unit: $raw';
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text(message)),
      );
    }
  }

  Future<bool> _releaseUnit(String barcode) async {
    if (AppRepository.isLive) {
      final ok = await AppRepository.supabase!.releaseUnit(
        barcode,
        actorId: widget.currentUser.id,
      );
      if (ok) await _reloadLiveInventory();
      return ok;
    }
    return _repo.releaseUnit(barcode, actorId: widget.currentUser.id);
  }

  Future<bool> _removeUnit(String barcode) async {
    if (AppRepository.isLive) {
      final ok = await AppRepository.supabase!.removeBloodUnit(barcode);
      if (ok) await _reloadLiveInventory();
      return ok;
    }
    return _repo.removeBloodUnit(barcode, actorId: widget.currentUser.id);
  }

  Future<bool> _restoreUnit(String barcode) async {
    if (AppRepository.isLive) {
      final ok = await AppRepository.supabase!.restoreRemovedBloodUnit(barcode);
      if (ok) await _reloadLiveInventory();
      return ok;
    }
    return _repo.restoreRemovedUnit(
      barcode,
      actorId: widget.currentUser.id,
    );
  }

  @override
  Widget build(BuildContext context) {
    final pad = context.pagePadding;
    return SingleChildScrollView(
      padding: widget.embedded
          ? EdgeInsets.fromLTRB(pad.left, 0, pad.right, pad.bottom)
          : pad,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!widget.embedded)
            PageHeader(
              title: 'Inventory & requests',
              subtitle: 'Manage blood units, monitor expiry, and work the request queue.',
              actions: [
                if (_tab == 0 && widget.currentUser.role.canManageInventory)
                  FilledButton.icon(
                    onPressed: () => _showAddUnitDialog(context),
                    icon: const Icon(Icons.add, size: 15),
                    label: const Text('Add unit'),
                  ),
              ],
            ),
          if (!widget.embedded) const SizedBox(height: TabangSpace.xl),

          // Tabs. Embedded in the Operations workspace the strip shares a row
          // with "Add unit", so the header is one line instead of a lone
          // right-aligned button sitting above the chips.
          if (widget.embedded)
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: _tabStrip(context)),
                if (_tab == 0 && widget.currentUser.role.canManageInventory) ...[
                  const SizedBox(width: TabangSpace.md),
                  FilledButton.icon(
                    onPressed: () => _showAddUnitDialog(context),
                    icon: const Icon(Icons.add, size: 15),
                    label: const Text('Add unit'),
                  ),
                ],
              ],
            )
          else
            _tabStrip(context),
          const SizedBox(height: TabangSpace.lg),

          switch (_tab) {
            0 => _buildUnitsTab(context),
            1 => _buildRequestsTab(context),
            2 => _buildBookedSlotsTab(context),
            _ => _buildRemovedUnitsTab(context),
          },
        ],
      ),
    );
  }

  /// The Blood units / Requests / Booked slots / Removed units strip. Rendered
  /// on its own line on a full page, and beside "Add unit" when embedded.
  Widget _tabStrip(BuildContext context) {
    final unitCount = AppRepository.isLive
        ? (widget.liveUnits?.length ?? 0)
        : _repo.units.length;
    final reqCount = AppRepository.isLive
        ? (widget.liveRequests?.length ?? 0)
        : _repo.requests.length;
    final liveSlots = (widget.liveRequests ?? const <BloodRequest>[])
        .where((request) => request.scheduledFor != null)
        .length;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _tabButton(context, 0, 'Blood units', unitCount),
          const SizedBox(width: TabangSpace.sm),
          _tabButton(context, 1, 'Requests', reqCount),
          // ... (leave the rest as-is)
          const SizedBox(width: TabangSpace.sm),
          _tabButton(
            context,
            2,
            'Booked slots',
            AppRepository.isLive ? liveSlots : _repo.allScheduledRequests.length,
          ),
          const SizedBox(width: TabangSpace.sm),
          _tabButton(
            context,
            3,
            'Removed units',
            _removedRecords.where((record) => !record.restored).length,
          ),
        ],
      ),
    );
  }

  Widget _tabButton(BuildContext context, int index, String label, int count) {
    final selected = _tab == index;
    return InkWell(
      borderRadius: BorderRadius.circular(TabangRadius.sm),
      onTap: () => setState(() => _tab = index),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: TabangSpace.lg,
          vertical: TabangSpace.sm,
        ),
        decoration: BoxDecoration(
          color: selected ? TabangColors.crimson : context.surface,
          borderRadius: BorderRadius.circular(TabangRadius.sm),
          border: Border.all(
            color: selected ? TabangColors.crimson : context.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: selected ? Colors.white : context.textColor,
              ),
            ),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: selected
                    ? Colors.white.withValues(alpha: 0.25)
                    : context.surfaceAlt,
                borderRadius: BorderRadius.circular(TabangRadius.pill),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: selected ? Colors.white : context.textMuted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusLegend(UnitStatus status, String description) {
    return Tooltip(
      message: description,
      child: StatusPill(status.label, tone: toneForUnit(status), dense: true),
    );
  }

  Widget _buildUnitsTab(BuildContext context) {
    final units = _units;
    final allUnits = AppRepository.isLive
        ? (widget.liveUnits ?? const <BloodUnit>[])
        : _repo.units;
    final now = DateTime.now();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TabangFilterBar(
          filters: [
            TabangDropdown<BloodType?>(
              initialValue: _typeFilter,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Blood type',
                isDense: true,
              ),
              style: TextStyle(fontSize: 12.5, color: context.textColor),
              items: [
                const DropdownMenuItem<BloodType?>(
                  value: null,
                  child: Text('All types'),
                ),
                ...BloodType.values.map(
                  (t) => DropdownMenuItem<BloodType?>(
                    value: t,
                    child: Text(t.label),
                  ),
                ),
              ],
              onChanged: (v) => setState(() => _typeFilter = v),
              countFor: (value) =>
                  _unitCount(type: value, status: _statusFilter),
            ),
            TabangDropdown<UnitStatus?>(
              initialValue: _statusFilter,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Status',
                isDense: true,
              ),
              style: TextStyle(fontSize: 12.5, color: context.textColor),
              items: [
                const DropdownMenuItem<UnitStatus?>(
                  value: null,
                  child: Text('All statuses'),
                ),
                ...UnitStatus.values.map(
                  (s) => DropdownMenuItem<UnitStatus?>(
                    value: s,
                    child: Text(s.label),
                  ),
                ),
              ],
              onChanged: (v) => setState(() => _statusFilter = v),
              countFor: (value) => _unitCount(type: _typeFilter, status: value),
            ),
          ],
        ),
        const SizedBox(height: TabangSpace.sm),
        // A compact legend with the same pills used on the cards, plus one
        // guide button for the full status meaning. The old run-on sentence
        // wrapped differently at every width and was hard to scan.
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Wrap(
                spacing: TabangSpace.sm,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _statusLegend(UnitStatus.available, 'Ready for allocation'),
                  _statusLegend(
                    UnitStatus.reserved,
                    'Held for a patient or verified request',
                  ),
                  _statusLegend(
                    UnitStatus.quarantined,
                    'Screening or safety hold',
                  ),
                  _statusLegend(
                    UnitStatus.expired,
                    'Past shelf life and never usable',
                  ),
                ],
              ),
            ),
            const SizedBox(width: TabangSpace.sm),
            const HelpTip(
              title: 'Unit statuses',
              message:
                  'Available - ready for allocation.\n\n'
                  'Reserved - held for a patient or a verified request; staff '
                  'still confirm the release.\n\n'
                  'Quarantined - kept out of allocation for screening or a '
                  'safety hold.\n\n'
                  'Expired - past the component shelf life and never usable, '
                  'even if the stored status was not changed.',
            ),
          ],
        ),
        const SizedBox(height: TabangSpace.md),
        if (units.isEmpty)
          const EmptyState(
            art: TabangArt.inventory,
            title: 'No units match these filters',
          )
        else
          for (final unit in units)
            Padding(
              padding: const EdgeInsets.only(bottom: TabangSpace.md),
              child: _buildUnitCard(context, unit, now),
            ),
      ],
    );
  }

  /// One inventory card: blood type chip, product and barcode up top, status
  /// and remaining shelf life, then the storage/collection facts and a slim
  /// shelf-life bar — the same card anatomy as the request and booked-slot
  /// queues, so the whole Inventory page reads as one surface.
  Widget _buildUnitCard(BuildContext context, BloodUnit unit, DateTime now) {
    final days = unit.daysUntilExpiry(now);
    final effective = unit.effectiveStatus(now);
    final expired = effective == UnitStatus.expired;
    final expiring = !expired && days >= 0 && days <= 5 && unit.isUsableAt(now);
    final holder = unit.reservedBy == null
        ? null
        : _userById(unit.reservedBy);
    final total = unit.expiresOn.difference(unit.collectedOn);
    final remaining = unit.expiresOn.difference(now);
    final remainingFraction = total.inMinutes <= 0
        ? 0.0
        : (remaining.inMinutes / total.inMinutes).clamp(0.0, 1.0).toDouble();

    final menu = expired
        ? const Tooltip(
            message: 'Expired units are locked and cannot be edited',
            child: Icon(
              Icons.event_busy_outlined,
              size: 18,
              color: TabangColors.danger,
            ),
          )
        : PopupMenuButton<UnitStatus>(
            tooltip: unit.reservedBy == null
                ? 'Change status'
                : 'Release the reservation before changing status',
            icon: Icon(Icons.more_horiz, size: 18, color: context.textMuted),
            onSelected: unit.reservedBy == null
                ? (status) => _changeUnitStatus(unit, status)
                : null,
            itemBuilder: (context) => UnitStatus.values
                .where(
                  (s) =>
                      s != effective &&
                      s != UnitStatus.reserved &&
                      s != UnitStatus.expired &&
                      !(s == UnitStatus.available && unit.isExpiredAt(now)) &&
                      !(s == UnitStatus.dispatched &&
                          (effective == UnitStatus.expired || unit.isExpiredAt(now))),
                )
                .map(
                  (s) => PopupMenuItem(
                    value: s,
                    child: Text(
                      'Mark ${s.label.toLowerCase()}',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                )
                .toList(),
          );

    return SurfaceCard(
      onTap: () => _showUnitDetails(context, unit, now),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              BloodTypeChip(unit.bloodType, size: 34),
              const SizedBox(width: TabangSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      unit.product,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: context.textColor,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'ID ${unit.barcode}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                        color: context.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: TabangSpace.sm),
              StatusPill(
                effective.label,
                tone: toneForUnit(effective),
                dense: true,
              ),
              menu,
            ],
          ),
          const SizedBox(height: TabangSpace.sm),
          Wrap(
            spacing: TabangSpace.md,
            runSpacing: 4,
            children: [
              _unitFact(context, Icons.warehouse_outlined, unit.storageBay),
              _unitFact(
                context,
                Icons.event_outlined,
                'Collected ${formatDate(unit.collectedOn)}',
              ),
              _unitFact(
                context,
                Icons.schedule,
                unit.timeLeft(now),
                color: expired || expiring ? TabangColors.danger : null,
              ),
            ],
          ),
          if (holder != null) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                const Icon(
                  Icons.lock_clock_outlined,
                  size: 14,
                  color: TabangColors.info,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    'Reserved for ${holder.alias} (${holder.role.label})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: context.textMuted),
                  ),
                ),
              ],
            ),
          ],
          if (unit.isExpiredAt(now)) ...[
            const SizedBox(height: 6),
            Text(
              'Expired stock cannot be dispatched or returned to Available. '
              'Keep it out of allocation and follow chapter quarantine procedures.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: context.textMuted,
              ),
            ),
          ],
          const SizedBox(height: TabangSpace.sm),
          ProportionBar(
            value: remainingFraction,
            max: 1,
            color: expired || expiring
                ? TabangColors.danger
                : TabangColors.success,
          ),
        ],
      ),
    );
  }

  Widget _unitFact(
    BuildContext context,
    IconData icon,
    String text, {
    Color? color,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: color ?? context.textMuted),
        const SizedBox(width: 4),
        Text(
          text,
          style: TextStyle(fontSize: 11.5, color: color ?? context.textMuted),
        ),
      ],
    );
  }

  void _showUnitDetails(BuildContext context, BloodUnit unit, DateTime now) {
    final expired = unit.isExpiredAt(now);
    final effective = unit.effectiveStatus(now);
    final holder = unit.reservedBy == null
        ? null
        : _userById(unit.reservedBy);

    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Row(
          children: [
            BloodTypeChip(unit.bloodType, size: 32),
            const SizedBox(width: TabangSpace.md),
            const Expanded(child: Text('Unit details')),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(TabangSpace.md),
                  decoration: BoxDecoration(
                    color: dialogContext.surfaceAlt,
                    borderRadius: BorderRadius.circular(TabangRadius.sm),
                  ),
                  child: UnitBarcode(unit.barcode),
                ),
                const SizedBox(height: TabangSpace.lg),
                _detail(dialogContext, 'Component', unit.product),
                _detail(dialogContext, 'Status', effective.label),
                _detail(dialogContext, 'Storage', unit.storageBay),
                _detail(
                  dialogContext,
                  'Collected',
                  formatDateWithAge(unit.collectedOn, now: now),
                ),
                _detail(dialogContext, 'Expires', formatDate(unit.expiresOn)),
                _detail(dialogContext, 'Remaining', unit.timeLeft(now)),
                _detail(
                  dialogContext,
                  'Reserved by',
                  holder == null
                      ? 'No one — available for allocation'
                      : '${holder.alias} (${holder.role.label})',
                ),
                if (unit.reservedAt != null)
                  _detail(
                    dialogContext,
                    'Hold placed',
                    formatDateTime(unit.reservedAt!),
                  ),
                if (unit.reservationNote != null &&
                    unit.reservationNote!.isNotEmpty)
                  _detail(dialogContext, 'Hold note', unit.reservationNote!),
              ],
            ),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => _openUnitPdf(context, unit),
            icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
            label: Text(
              missingRequiredTabangPdfFields(bloodUnitPdfFields(unit)).isEmpty
                  ? 'Print / Save PDF'
                  : 'Preview PDF',
            ),
          ),
          if (widget.currentUser.role.canManageInventory &&
              unit.reservedBy != null &&
              !expired)
            TextButton(
              onPressed: () async {
                try {
                  final ok = await _releaseUnit(unit.barcode);
                  if (!context.mounted || !dialogContext.mounted) return;
                  Navigator.pop(dialogContext);
                  ScaffoldMessenger.of(context).showSnackBar(
                    TabangSnackBar(
                      content: Text(
                        ok
                            ? '${unit.barcode} released back to available stock.'
                            : 'Could not release ${unit.barcode}.',
                      ),
                    ),
                  );
                } catch (error) {
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    TabangSnackBar(content: Text('Could not release unit: $error')),
                  );
                }
              },
              child: const Text('Release to stock'),
            ),
          if (widget.currentUser.role.canManageInventory &&
              unit.reservedBy == null &&
              !expired)
            TextButton(
              onPressed: () async {
                try {
                  final ok = await _removeUnit(unit.barcode);
                  if (!context.mounted || !dialogContext.mounted) return;
                  Navigator.pop(dialogContext);
                  ScaffoldMessenger.of(context).showSnackBar(
                    TabangSnackBar(
                      content: Text(
                        ok
                            ? '${unit.barcode} removed from the ledger.'
                            : 'Could not remove ${unit.barcode}.',
                      ),
                      action: ok
                          ? SnackBarAction(
                              label: 'Undo',
                              onPressed: () async {
                                try {
                                  final restored = await _restoreUnit(unit.barcode);
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    TabangSnackBar(
                                      content: Text(
                                        restored
                                            ? '${unit.barcode} restored to stock.'
                                            : 'Could not restore ${unit.barcode}.',
                                      ),
                                    ),
                                  );
                                } catch (error) {
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    TabangSnackBar(
                                      content: Text('Could not restore unit: $error'),
                                    ),
                                  );
                                }
                              },
                            )
                          : null,
                    ),
                  );
                } catch (error) {
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    TabangSnackBar(content: Text('Could not remove unit: $error')),
                  );
                }
              },
              style: TextButton.styleFrom(foregroundColor: TabangColors.danger),
              child: const Text('Remove unit'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _openUnitPdf(BuildContext context, BloodUnit unit) async {
    final missing = missingRequiredTabangPdfFields(bloodUnitPdfFields(unit));
    if (missing.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(
          content: Text('Preview only · Missing: ${missing.join(', ')}'),
        ),
      );
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => TabangPdfPreviewPage(
            title: 'Blood unit · ${unit.barcode} · preview only',
            buildBytes: () => buildBloodUnitPdfBytes(unit),
          ),
        ),
      );
      return;
    }
    try {
      await printBloodUnitPdf(unit);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not prepare blood-unit PDF: $error')),
      );
    }
  }

  Widget _detail(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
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

  Widget _buildRequestsTab(BuildContext context) {
    // Use live requests if available
    final all = AppRepository.isLive
        ? (widget.liveRequests ?? const <BloodRequest>[])
        : _repo.staffRequestQueue;
    final requests = all
        .where((r) {
          if (_requestTypeFilter != null && r.bloodType != _requestTypeFilter) {
            return false;
          }
          if (_requestStatusFilter != null &&
              r.status != _requestStatusFilter) {
            return false;
          }
          if (_requestUrgencyFilter != null &&
              r.urgency != _requestUrgencyFilter) {
            return false;
          }
          return true;
        })
        .toList(growable: false);

    final canAct = widget.currentUser.role.canFulfillRequests;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TabangFilterBar(
          filters: [
            _bloodTypeDropdown(
              label: 'Blood type',
              value: _requestTypeFilter,
              onChanged: (v) => setState(() => _requestTypeFilter = v),
              countFor: (value) => _requestCount(
                type: value,
                status: _requestStatusFilter,
                urgency: _requestUrgencyFilter,
              ),
            ),
            TabangDropdown<RequestUrgency?>(
              initialValue: _requestUrgencyFilter,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Urgency',
                isDense: true,
              ),
              style: TextStyle(fontSize: 12.5, color: context.textColor),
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
              onChanged: (v) => setState(() => _requestUrgencyFilter = v),
              countFor: (value) => _requestCount(
                type: _requestTypeFilter,
                status: _requestStatusFilter,
                urgency: value,
              ),
            ),
            TabangDropdown<RequestStatus?>(
              initialValue: _requestStatusFilter,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Status',
                isDense: true,
              ),
              style: TextStyle(fontSize: 12.5, color: context.textColor),
              items: [
                const DropdownMenuItem<RequestStatus?>(
                  value: null,
                  child: Text('All statuses'),
                ),
                ...RequestStatus.values.map(
                  (s) => DropdownMenuItem<RequestStatus?>(
                    value: s,
                    child: Text(s.label),
                  ),
                ),
              ],
              onChanged: (v) => setState(() => _requestStatusFilter = v),
              countFor: (value) => _requestCount(
                type: _requestTypeFilter,
                status: value,
                urgency: _requestUrgencyFilter,
              ),
            ),
          ],
          trailing: const HelpTip(
            title: 'Request queue',
            message:
                'This is the same queue, in the same order, as the Operations '
                'map panel. Awaiting verification, open and matched requests '
                'come first; closed records follow.\n\n'
                'Counts beside each option show how many requests remain under '
                'the other active filters.\n\n'
                'Open a card for the attachments, donor responses and full '
                'record. Staff can reject any active request, and mark it '
                'fulfilled after the donation is recorded.',
          ),
        ),
        const SizedBox(height: TabangSpace.md),
        Text(
          'Cards show the essentials. Open one for the attachments, donor '
          'responses and full record. Staff can reject any active request; '
          'mark it fulfilled after the donation is recorded.',
          style: TextStyle(fontSize: 12, height: 1.5, color: context.textMuted),
        ),
        const SizedBox(height: TabangSpace.md),
        if (requests.isEmpty)
          const EmptyState(
            art: TabangArt.requests,
            title: 'No requests match these filters',
          )
        else
          for (final request in requests)
            Padding(
              key: request.id == _focusRequestId ? _focusKey : null,
              padding: const EdgeInsets.only(bottom: TabangSpace.md),
              child: _buildRequestCard(
                context,
                request,
                canAct: canAct,
                highlighted: request.id == _focusRequestId,
              ),
            ),
      ],
    );
  }

  /// Blood-type filter shared by the request, slot and unit tabs.
  Widget _bloodTypeDropdown({
    required String label,
    required BloodType? value,
    required ValueChanged<BloodType?> onChanged,
    int? Function(BloodType? value)? countFor,
  }) {
    return TabangDropdown<BloodType?>(
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(labelText: label, isDense: true),
      style: TextStyle(fontSize: 12.5, color: context.textColor),
      items: [
        const DropdownMenuItem<BloodType?>(
          value: null,
          child: Text('All types'),
        ),
        ...BloodType.values.map(
          (t) => DropdownMenuItem<BloodType?>(value: t, child: Text(t.label)),
        ),
      ],
      onChanged: onChanged,
      countFor: countFor,
    );
  }

  /// One request card, shared with the community board, the staff map and the
  /// Overview so the queue reads like the rest of the app. The slot, request id
  /// and requester stay in the click-through record; the card keeps only the
  /// facts needed to scan.
  Widget _buildRequestCard(
    BuildContext context,
    BloodRequest request, {
    required bool canAct,
    bool highlighted = false,
  }) {
    final requester = _userById(request.requesterId);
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
      highlighted: highlighted,
      onTap: () => _showRequestDetails(context, request),
      onTapHint: 'Open request details',
      actions: [
        if (canAct && request.canBeRejected) ...[
          TextButton(
            onPressed: () => showRejectRequestDialog(
              context,
              request,
              actor: widget.currentUser,
              onSuccess: widget.onRequestChanged,
            ),
            style: textStyle,
            child: const Text('Reject'),
          ),
          if (request.isAwaitingReview)
            FilledButton(
              onPressed: () => showVerifyRequestDialog(
                context,
                request,
                actor: widget.currentUser,
                onSuccess: widget.onRequestChanged,
              ),
              style: filledStyle,
              child: const Text('Verify'),
            )
          else if (request.canBeFulfilled)
            FilledButton(
              onPressed: () => _fulfilRequest(context, request),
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
    );
  }

  /// The full record behind a request or booked-slot row.
  ///
  /// Rows stay a one-glance queue entry; opening one brings up everything the
  /// chapter knows about the request, including every attached file through the
  /// shared [RequestDocumentList] viewer and every donor response with its
  /// status. Staff verification runs from here through
  /// [showVerifyRequestDialog] and [showRejectRequestDialog], and staff can
  /// close the request out with the map's `Mark fulfilled` action — the same
  /// dialogs and action the Operations map uses, so the app keeps one flow.
  /// Both the Requests tab and the Booked-slots tab open this one dialog.
  void _showRequestDetails(BuildContext context, BloodRequest request) {
    final responses = _responsesFor(request.id);
    final requester = _userById(request.requesterId);
    final canAct = widget.currentUser.role.canFulfillRequests;

    final reviewedDocumentKeys = <String>{};
    var requestDocuments = List<RequestDocument>.of(request.documents);
    var requestInformationConfirmed = false;
    final isBookedSlotDetail = _tab == 2;

    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final documentKey = (RequestDocument document) =>
              '${document.kind}::${document.fileName}';
          final detailFields = isBookedSlotDetail
              ? bookedSlotDetailPdfFields(
                  request,
                  requester: requester,
                  documents: requestDocuments,
                )
              : bloodRequestDetailPdfFields(
                  request,
                  requester: requester,
                  documents: requestDocuments,
                );
          final missingFields = missingRequiredTabangPdfFields(detailFields);
          final missingDocuments = RequestDocuments.required.where((kind) =>
            !requestDocuments.any((document) =>
              document.kind == kind && document.hasPreview,
            ),
          ).toList(growable: false);
          final unreviewedDocuments = RequestDocuments.required.where((kind) {
            RequestDocument? document;
            for (final candidate in requestDocuments) {
              if (candidate.kind == kind && candidate.hasPreview) {
                document = candidate;
                break;
              }
            }
            return document == null ||
                !reviewedDocumentKeys.contains(documentKey(document));
          }).toList(growable: false);
          final readyForExport = missingFields.isEmpty &&
              missingDocuments.isEmpty &&
              unreviewedDocuments.isEmpty &&
              requestInformationConfirmed;
          return AlertDialog(
        title: Row(
          children: [
            BloodTypeChip(request.bloodType, size: 32),
            const SizedBox(width: TabangSpace.md),
            Expanded(child: Text('Request ${request.id}')),
          ],
        ),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    StatusPill(
                      request.urgency.label,
                      tone: toneForUrgency(request.urgency),
                      dense: true,
                    ),
                    StatusPill(
                      request.status.label,
                      tone: toneForRequest(request.status),
                      dense: true,
                    ),
                  ],
                ),
                const SizedBox(height: TabangSpace.md),
                _detail(dialogContext, 'Patient', request.patientAlias),
                _detail(
                  dialogContext,
                  'Need',
                  '${request.bloodType.label} · ${request.component.label} · '
                      '${request.unitsNeeded} unit'
                      '${request.unitsNeeded == 1 ? '' : 's'}',
                ),
                _detail(
                  dialogContext,
                  'Urgency',
                  '${request.urgency.label} · ${request.urgency.detail}',
                ),
                _detail(dialogContext, 'Hospital', request.hospital),
                _detail(dialogContext, 'Barangay', request.barangay),
                _detail(dialogContext, 'Source', request.source.label),
                _detail(
                  dialogContext,
                  'Requested',
                  formatDateTime(request.createdAt),
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (readyForExport) ...[
                      const Icon(Icons.verified_rounded, color: TabangColors.success, size: 17),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: _detail(
                        dialogContext,
                        'Requested by',
                        requester?.alias ?? 'Unknown requester',
                      ),
                    ),
                  ],
                ),
                if (request.scheduledFor != null)
                  _detail(
                    dialogContext,
                    'Booked slot',
                    formatDateTime(request.scheduledFor!),
                  ),
                if (request.assignedUnitIds.isNotEmpty)
                  _detail(
                    dialogContext,
                    'Held units',
                    request.assignedUnitIds.join(', '),
                  ),
                // Always render the shared document list, even when nothing was
                // uploaded: the widget's "No documents attached." line tells
                // staff the verification packet is empty, and seeded or
                // uploaded files open full size from here.
                const SizedBox(height: TabangSpace.sm),
                Text(
                  'Attached documents',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: dialogContext.textColor,
                  ),
                ),
                const SizedBox(height: 4),
                RequestDocumentList(
                  documents: requestDocuments,
                  currentUser: widget.currentUser,
                  onReplace: AppRepository.isLive &&
                          canPrintMemberDocuments(widget.currentUser.role)
                      ? (document) async {
                          final updated = await _replaceRequestDocument(
                            dialogContext,
                            request,
                            document.kind,
                          );
                          if (updated != null && dialogContext.mounted) {
                            setDialogState(() {
                              requestDocuments = [
                                ...requestDocuments.where(
                                  (item) => item.kind != updated.kind,
                                ),
                                updated,
                              ];
                              reviewedDocumentKeys.removeWhere(
                                (key) => key.startsWith('${updated.kind}::'),
                              );
                            });
                          }
                        }
                      : null,
                  dense: true,
                  isDocumentReviewed: (document) =>
                      reviewedDocumentKeys.contains(documentKey(document)),
                  onReviewChanged: (document, reviewed) {
                    setDialogState(() {
                      if (reviewed) {
                        reviewedDocumentKeys.add(documentKey(document));
                      } else {
                        reviewedDocumentKeys.remove(documentKey(document));
                      }
                    });
                  },
                ),
                for (final kind in RequestDocuments.required)
                  if (!requestDocuments.any(
                    (document) => document.kind == kind && document.hasPreview,
                  ))
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Missing: $kind',
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: TabangColors.danger,
                              ),
                            ),
                          ),
                          if (AppRepository.isLive &&
                              canPrintMemberDocuments(widget.currentUser.role))
                            TextButton.icon(
                              onPressed: () async {
                                final updated = await _replaceRequestDocument(
                                  dialogContext,
                                  request,
                                  kind,
                                );
                                if (updated != null && dialogContext.mounted) {
                                  setDialogState(() {
                                    requestDocuments = [
                                      ...requestDocuments.where(
                                        (item) => item.kind != updated.kind,
                                      ),
                                      updated,
                                    ];
                                    reviewedDocumentKeys.removeWhere(
                                      (key) => key.startsWith('${updated.kind}::'),
                                    );
                                  });
                                }
                              },
                              icon: const Icon(Icons.upload_file_outlined, size: 15),
                              label: const Text('Upload'),
                            ),
                        ],
                      ),
                    ),
                const SizedBox(height: TabangSpace.sm),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: requestInformationConfirmed,
                  onChanged: (value) => setDialogState(
                    () => requestInformationConfirmed = value ?? false,
                  ),
                  title: const Text('I reviewed and confirmed all request and requester information.'),
                  subtitle: const Text('Only check this after comparing the details with the submitted form.'),
                ),
                if (!readyForExport) ...[
                  Text(
                    'PDF is preview-only. Complete the following first:',
                    style: TextStyle(
                      color: dialogContext.textColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  for (final item in [
                    ...missingFields,
                    ...missingDocuments.map((kind) => 'Required document: $kind'),
                    ...unreviewedDocuments.map((kind) => 'Review and confirm: $kind'),
                    if (!requestInformationConfirmed) 'Confirm request and requester information review',
                  ])
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text('• $item', style: TextStyle(fontSize: 11.5, color: dialogContext.textMuted)),
                    ),
                ],
                const SizedBox(height: TabangSpace.sm),
                Text(
                  'Donor responses',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: dialogContext.textColor,
                  ),
                ),
                const SizedBox(height: 4),
                if (responses.isEmpty)
                  Text(
                    request.source == RequestSource.bloodBank
                        ? 'Blood-bank requests are processed by staff and do '
                              'not collect donor offers.'
                        : 'No donor has responded yet.',
                    style: TextStyle(
                      fontSize: 12,
                      color: dialogContext.textMuted,
                    ),
                  )
                else
                  for (final response in responses)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 5),
                      padding: const EdgeInsets.symmetric(
                        horizontal: TabangSpace.sm,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: dialogContext.surfaceAlt,
                        borderRadius: BorderRadius.circular(TabangRadius.xs),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: UserMention(
                                  userId: response.donorId,
                                  fallback: response.donorAlias,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: dialogContext.textColor,
                                  ),
                                ),
                              ),
                              StatusPill(
                                response.status.label,
                                tone: response.status == ResponseStatus.selected
                                    ? Tone.success
                                    : response.status == ResponseStatus.declined
                                    ? Tone.neutral
                                    : Tone.warning,
                                dense: true,
                              ),
                            ],
                          ),
                          if (response.message != null &&
                              response.message!.trim().isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: Text(
                                response.message!,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  height: 1.4,
                                  color: dialogContext.textMuted,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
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
                  _detail(dialogContext, 'Review note', request.reviewNote!),
                if (request.note != null && request.note!.trim().isNotEmpty)
                  _detail(dialogContext, 'Note', request.note!),
              ],
            ),
          ),
        ),
        actions: [
          if (canPrintMemberDocuments(widget.currentUser.role) &&
              request.status != RequestStatus.rejected &&
              request.status != RequestStatus.cancelled)
            TextButton.icon(
              onPressed: () {
                Navigator.pop(dialogContext);
                _editRequestInformation(context, request);
              },
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: const Text('Edit information'),
            ),
          OutlinedButton.icon(
            onPressed: () async {
              try {
                final bytes = await _buildRequestPdfPacket(
                  request,
                  requester,
                  documents: requestDocuments,
                  bookedSlot: isBookedSlotDetail,
                  missing: [
                    ...missingFields,
                    ...missingDocuments.map((kind) => 'Required document: $kind'),
                    ...unreviewedDocuments.map((kind) => 'Review and confirm: $kind'),
                    if (!requestInformationConfirmed) 'Request information review not confirmed',
                  ],
                );
                if (!dialogContext.mounted) return;
                if (readyForExport) {
                  await Printing.layoutPdf(
                    name: 'tabang-request-${request.id}.pdf',
                    onLayout: (_) async => bytes,
                  );
                } else {
                  await Navigator.of(dialogContext).push(
                    MaterialPageRoute<void>(
                      builder: (_) => TabangPdfPreviewPage(
                        title: 'Request ${request.id} · preview only',
                        buildBytes: () async => bytes,
                      ),
                    ),
                  );
                }
              } catch (error) {
                if (!dialogContext.mounted) return;
                ScaffoldMessenger.of(dialogContext).showSnackBar(
                  TabangSnackBar(content: Text('Could not build request PDF: $error')),
                );
              }
            },
            icon: Icon(readyForExport ? Icons.print_outlined : Icons.preview_outlined, size: 16),
            label: Text(readyForExport ? 'Print / Save PDF' : 'Preview PDF'),
          ),
          if (requester != null)
            TextButton(
              onPressed: () => showUserRecordDialog(dialogContext, requester),
              child: const Text('Requester details'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
          if (canAct && request.canBeRejected)
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                showRejectRequestDialog(
                  context,
                  request,
                  actor: widget.currentUser,
                  onSuccess: widget.onRequestChanged,
                );
              },
              child: const Text('Reject'),
            ),
          if (canAct && request.status == RequestStatus.rejected)
            OutlinedButton.icon(
              onPressed: () async {
                Navigator.pop(dialogContext);
                await _restoreRejectedRequest(context, request);
              },
              icon: const Icon(Icons.undo, size: 16),
              label: const Text('Unreject / restore slot'),
            ),
          if (canAct && request.isAwaitingReview)
            FilledButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                showVerifyRequestDialog(
                  context,
                  request,
                  actor: widget.currentUser,
                  onSuccess: widget.onRequestChanged,
                );
              },
              child: const Text('Verify and open'),
            ),
          if (canAct && request.canBeFulfilled)
            FilledButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _fulfilRequest(context, request);
              },
              child: const Text('Mark fulfilled'),
            ),
        ],
      );
        },
      ),
    );
  }

  Future<void> _editRequestInformation(
    BuildContext context,
    BloodRequest request,
  ) async {
    final patientAlias = TextEditingController(text: request.patientAlias);
    final hospital = TextEditingController(text: request.hospital);
    final barangay = TextEditingController(text: request.barangay);
    final note = TextEditingController(text: request.note ?? '');
    final units = TextEditingController(text: request.unitsNeeded.toString());
    var bloodType = request.bloodType;
    var component = request.component;
    var urgency = request.urgency;
    var scheduledFor = request.scheduledFor?.toLocal();
    var postToDonorNetwork = request.postToDonorNetwork;
    var saving = false;

    try {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: const Text('Edit blood request information'),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: patientAlias,
                      maxLength: 80,
                      decoration: const InputDecoration(
                        labelText: 'Patient reference / alias',
                      ),
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    DropdownButtonFormField<BloodType>(
                      value: bloodType,
                      decoration: const InputDecoration(labelText: 'Blood type'),
                      items: BloodType.values
                          .map((value) => DropdownMenuItem(
                                value: value,
                                child: Text(value.label),
                              ))
                          .toList(growable: false),
                      onChanged: saving
                          ? null
                          : (value) {
                              if (value != null) {
                                setDialogState(() => bloodType = value);
                              }
                            },
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    DropdownButtonFormField<BloodComponent>(
                      value: component,
                      decoration: const InputDecoration(labelText: 'Blood component'),
                      items: BloodComponent.values
                          .map((value) => DropdownMenuItem(
                                value: value,
                                child: Text(value.label),
                              ))
                          .toList(growable: false),
                      onChanged: saving
                          ? null
                          : (value) {
                              if (value != null) {
                                setDialogState(() => component = value);
                              }
                            },
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    TextField(
                      controller: units,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Units needed',
                      ),
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    TextField(
                      controller: hospital,
                      maxLength: 160,
                      decoration: const InputDecoration(labelText: 'Hospital'),
                    ),
                    TextField(
                      controller: barangay,
                      maxLength: 120,
                      decoration: const InputDecoration(labelText: 'Barangay'),
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    DropdownButtonFormField<RequestUrgency>(
                      value: urgency,
                      decoration: const InputDecoration(labelText: 'Urgency'),
                      items: RequestUrgency.values
                          .map((value) => DropdownMenuItem(
                                value: value,
                                child: Text(value.label),
                              ))
                          .toList(growable: false),
                      onChanged: saving
                          ? null
                          : (value) {
                              if (value != null) {
                                setDialogState(() => urgency = value);
                              }
                            },
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(
                        spacing: TabangSpace.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            onPressed: saving
                                ? null
                                : () async {
                                    final initial = scheduledFor ?? DateTime.now();
                                    final date = await showDatePicker(
                                      context: dialogContext,
                                      initialDate: initial,
                                      firstDate: DateTime(2000),
                                      lastDate: DateTime.now().add(
                                        const Duration(days: 3650),
                                      ),
                                    );
                                    if (date == null || !dialogContext.mounted) return;
                                    final time = await showTimePicker(
                                      context: dialogContext,
                                      initialTime: scheduledFor == null
                                          ? const TimeOfDay(hour: 8, minute: 0)
                                          : TimeOfDay.fromDateTime(scheduledFor!),
                                    );
                                    if (time == null || !dialogContext.mounted) return;
                                    setDialogState(() {
                                      scheduledFor = DateTime(
                                        date.year,
                                        date.month,
                                        date.day,
                                        time.hour,
                                        time.minute,
                                      );
                                    });
                                  },
                            icon: const Icon(Icons.event_outlined, size: 16),
                            label: Text(
                              scheduledFor == null
                                  ? 'Set booked time'
                                  : formatDateTime(scheduledFor!),
                            ),
                          ),
                          if (scheduledFor != null)
                            TextButton(
                              onPressed: saving
                                  ? null
                                  : () => setDialogState(() => scheduledFor = null),
                              child: const Text('Clear'),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    TextField(
                      controller: note,
                      maxLines: 3,
                      maxLength: 1000,
                      decoration: const InputDecoration(labelText: 'Request note'),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: postToDonorNetwork,
                      onChanged: saving
                          ? null
                          : (value) => setDialogState(
                                () => postToDonorNetwork = value,
                              ),
                      title: const Text('Post to donor network'),
                      subtitle: const Text(
                        'Only verified/open requests can be shown to eligible donors.',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(dialogContext),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: saving
                    ? null
                    : () async {
                        final parsedUnits = int.tryParse(units.text.trim());
                        if (patientAlias.text.trim().length < 2 ||
                            hospital.text.trim().length < 2 ||
                            barangay.text.trim().length < 2 ||
                            parsedUnits == null ||
                            parsedUnits < 1 ||
                            parsedUnits > 100) {
                          ScaffoldMessenger.of(dialogContext).showSnackBar(
                            const TabangSnackBar(
                              content: Text('Complete the required fields. Units must be 1–100.'),
                            ),
                          );
                          return;
                        }
                        setDialogState(() => saving = true);
                        try {
                          final backend = AppRepository.supabase;
                          if (backend == null) {
                            throw StateError('The live request service is unavailable.');
                          }
                          final updated = await backend.adminUpdateRequest(
                            request: request,
                            patientAlias: patientAlias.text,
                            bloodType: bloodType,
                            component: component,
                            unitsNeeded: parsedUnits,
                            hospital: hospital.text,
                            barangay: barangay.text,
                            urgency: urgency,
                            scheduledFor: scheduledFor,
                            note: note.text,
                            postToDonorNetwork: postToDonorNetwork,
                          );
                          if (!dialogContext.mounted) return;
                          if (!updated) {
                            ScaffoldMessenger.of(dialogContext).showSnackBar(
                              const TabangSnackBar(
                                content: Text('No request information was changed.'),
                              ),
                            );
                            Navigator.pop(dialogContext);
                            return;
                          }
                          Navigator.pop(dialogContext);
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const TabangSnackBar(
                              content: Text('Request updated. The requester was notified.'),
                            ),
                          );
                          await widget.onRequestChanged?.call();
                        } catch (error) {
                          if (!dialogContext.mounted) return;
                          setDialogState(() => saving = false);
                          ScaffoldMessenger.of(dialogContext).showSnackBar(
                            TabangSnackBar(
                              content: Text('Could not update request: $error'),
                            ),
                          );
                        }
                      },
                icon: const Icon(Icons.save_outlined, size: 16),
                label: const Text('Save changes'),
              ),
            ],
          ),
        ),
      );
    } finally {
      patientAlias.dispose();
      hospital.dispose();
      barangay.dispose();
      note.dispose();
      units.dispose();
    }
  }

  Future<RequestDocument?> _replaceRequestDocument(
    BuildContext context,
    BloodRequest request,
    String documentKind,
  ) async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'],
      );
      if (file == null || !context.mounted) return null;
      final bytes = await file.readAsBytes();
      if (!context.mounted) return null;
      if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
        throw ArgumentError('Choose a non-empty file no larger than 8 MB.');
      }
      final extension = file.name.split('.').last.toLowerCase();
      final mimeType = switch (extension) {
        'pdf' => 'application/pdf',
        'jpg' || 'jpeg' => 'image/jpeg',
        'png' => 'image/png',
        _ => '',
      };
      if (mimeType.isEmpty) throw ArgumentError('Choose a PDF, JPG, or PNG file.');

      final previewBytes = mimeType == 'application/pdf'
          ? bytes
          : await buildImageAttachmentPdfBytes(
              bytes: bytes,
              fileName: file.name,
            );
      if (!context.mounted) return null;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => TabangPdfPreviewPage(
            title: 'Preview request document · ${file.name}',
            buildBytes: () async => previewBytes,
          ),
        ),
      );
      if (!context.mounted) return null;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Use this request document?'),
          content: Text(
            'Replace the current "$documentKind" attachment with "${file.name}"?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Keep existing'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Confirm replacement'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return null;
      final backend = AppRepository.supabase;
      if (backend == null) throw StateError('The request document service is unavailable.');
      final updated = await backend.replaceRequestDocument(
        request: request,
        documentKind: documentKind,
        fileName: file.name,
        mimeType: mimeType,
        bytes: bytes,
      );
      if (!context.mounted) return null;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Updated "$documentKind". The requester was notified.')),
      );
      return updated;
    } catch (error) {
      if (!context.mounted) return null;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not update request document: $error')),
      );
      return null;
    }
  }

  Future<Uint8List> _buildRequestPdfPacket(
    BloodRequest request,
    AppUser? requester, {
    required List<RequestDocument> documents,
    required List<String> missing,
    required bool bookedSlot,
  }) async {
    final fields = [
      ...(bookedSlot
          ? bookedSlotDetailPdfFields(
              request,
              requester: requester,
              documents: documents,
            )
          : bloodRequestDetailPdfFields(
              request,
              requester: requester,
              documents: documents,
            )),
      TabangPdfField(
        'Review completeness',
        missing.isEmpty ? 'All requirements reviewed and confirmed' : 'Preview only · incomplete',
        requiredForExport: false,
      ),
      TabangPdfField(
        'Missing / unconfirmed requirements',
        missing.isEmpty ? 'None' : missing.join('; '),
        requiredForExport: false,
      ),
    ];
    final cover = await buildTabangFormPdfBytes(
      title: 'TABANG Blood Request Packet',
      subtitle: 'Request ${request.id} · requester details and attached documents follow',
      fields: fields,
    );
    final attachmentPdfs = <Uint8List>[];
    for (final document in documents) {
      Uint8List? bytes = document.bytes;
      if (bytes == null && document.storagePath != null) {
        final backend = AppRepository.supabase;
        if (backend == null) throw StateError('The document service is unavailable.');
        bytes = await backend.downloadRequestDocument(document.storagePath!);
      }
      if (bytes == null && document.previewAsset != null) {
        final asset = await rootBundle.load(document.previewAsset!);
        bytes = asset.buffer.asUint8List(asset.offsetInBytes, asset.lengthInBytes);
      }
      if (bytes == null || bytes.isEmpty) {
        if (RequestDocuments.required.contains(document.kind)) {
          throw StateError('The required attachment "${document.kind}" could not be loaded.');
        }
        continue;
      }
      final lower = document.fileName.toLowerCase();
      if (lower.endsWith('.pdf')) {
        attachmentPdfs.add(bytes);
      } else if (lower.endsWith('.jpg') || lower.endsWith('.jpeg') || lower.endsWith('.png')) {
        attachmentPdfs.add(await buildImageAttachmentPdfBytes(
          bytes: bytes,
          fileName: document.fileName,
        ));
      } else {
        throw UnsupportedError('Unsupported attachment format: ${document.fileName}');
      }
    }
    if (attachmentPdfs.isEmpty) return cover;
    return mergeTabangPdfPacket(coverPdf: cover, attachmentPdfs: attachmentPdfs);
  }

  /// Closes out a request once the donation is recorded — the same action the
  /// Operations map offers from its request card.
  Future<void> _fulfilRequest(
    BuildContext context,
    BloodRequest request,
  ) async {
    var ok = false;
    String? errorMessage;

    try {
      if (AppRepository.isLive) {
        ok = await AppRepository.supabase!.markRequestFulfilled(
          request.id,
          actorId: widget.currentUser.id,
        );
        if (ok) await widget.onRequestChanged?.call();
      } else {
        ok = _repo.markRequestFulfilled(
          request.id,
          actorId: widget.currentUser.id,
        );
      }
    } catch (error) {
      errorMessage = error.toString();
    }

    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(
          ok
              ? 'Request ${request.id} marked fulfilled.'
              : errorMessage != null
              ? 'Could not mark request ${request.id} fulfilled: $errorMessage'
              : request.staffFulfilmentNote ??
                    'Request ${request.id} cannot be fulfilled in its current '
                        'state.',
        ),

        action: ok && !AppRepository.isLive
            ? SnackBarAction(
                label: 'Undo',
                onPressed: () => _repo.reopenFulfilledRequest(
                  request.id,
                  actorId: widget.currentUser.id,
                ),
              )
            : null,
      ),
    );
  }

  /// The removed-units ledger: every deletion stays visible and reversible.
  Widget _buildRemovedUnitsTab(BuildContext context) {
    final all = _removedRecords;
    final records = all
        .where((record) {
          if (_removedRestoredFilter != null &&
              record.restored != _removedRestoredFilter) {
            return false;
          }
          return true;
        })
        .toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TabangFilterBar(
          filters: [
            TabangDropdown<bool?>(
              initialValue: _removedRestoredFilter,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Ledger state',
                isDense: true,
              ),
              style: TextStyle(fontSize: 12.5, color: context.textColor),
              items: const [
                DropdownMenuItem<bool?>(
                  value: null,
                  child: Text('All records'),
                ),
                DropdownMenuItem<bool?>(value: false, child: Text('Removed')),
                DropdownMenuItem<bool?>(value: true, child: Text('Restored')),
              ],
              onChanged: (v) => setState(() => _removedRestoredFilter = v),
              countFor: (value) => _removedCount(value),
            ),
          ],
        ),
        const SizedBox(height: TabangSpace.md),
        Text(
          'Every removal is recorded and can be undone. Restoring a bag puts '
          'it back on the shelf at its original expiry; both actions stay in '
          'the activity log.',
          style: TextStyle(fontSize: 12, height: 1.5, color: context.textMuted),
        ),
        const SizedBox(height: TabangSpace.md),
        if (all.isEmpty)
          const EmptyState(
            art: TabangArt.inventory,
            title: 'No removed units',
            message: 'Bags removed from the ledger appear here, with a restore action.',
          )
        else if (records.isEmpty)
          const EmptyState(
            art: TabangArt.inventory,
            title: 'No records match this filter',
          )
        else
          for (final record in records)
            Padding(
              padding: const EdgeInsets.only(bottom: TabangSpace.md),
              child: SurfaceCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        BloodTypeChip(record.unit.bloodType, size: 34),
                        const SizedBox(width: TabangSpace.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              UnitBarcode(record.unit.barcode),
                              const SizedBox(height: 4),
                              Text(
                                '${record.unit.component.label} · '
                                '${record.unit.storageBay} · expires '
                                '${formatDate(record.unit.expiresOn)}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: context.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        StatusPill(
                          record.restored ? 'Restored' : 'Removed',
                          tone: record.restored ? Tone.success : Tone.warning,
                          dense: true,
                        ),
                      ],
                    ),
                    const SizedBox(height: TabangSpace.sm),
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 4,
                      children: [
                        Icon(Icons.history, size: 15, color: context.textMuted),
                        Text(
                          'Removed ${formatDateTime(record.removedAt)} by',
                          style: TextStyle(
                            fontSize: 12,
                            color: context.textMuted,
                          ),
                        ),
                        Text(
                          _userById(record.removedById)?.stablePublicHandle ??
                              'chapter staff',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: context.textMuted,
                          ),
                        ),
                      ],
                    ),
                    if (!record.restored &&
                        widget.currentUser.role.canManageInventory) ...[
                      const SizedBox(height: TabangSpace.sm),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final messenger = ScaffoldMessenger.of(context);
                            try {
                              final ok = await _restoreUnit(record.unit.barcode);
                              if (!mounted) return;
                              messenger.showSnackBar(
                                TabangSnackBar(
                                  content: Text(
                                    ok
                                        ? '${record.unit.barcode} restored to stock.'
                                        : 'Could not restore ${record.unit.barcode}; '
                                              'its barcode may already be in use.',
                                  ),
                                ),
                              );
                            } catch (error) {
                              if (!mounted) return;
                              messenger.showSnackBar(
                                TabangSnackBar(
                                  content: Text('Could not restore unit: $error'),
                                ),
                              );
                            }
                          },
                          icon: const Icon(Icons.undo, size: 15),
                          label: const Text('Restore to stock'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
      ],
    );
  }

  /// Booked blood-bank slots now belong to requests.
  ///
  /// The old separate appointment queue duplicated the request record: both
  /// described one scheduled blood need. This view reads the same requests and
  /// confirms a slot when staff verify its request.
  Widget _buildBookedSlotsTab(BuildContext context) {
    final all = AppRepository.isLive
        ? (widget.liveRequests ?? const <BloodRequest>[])
              .where((request) => request.scheduledFor != null)
              .toList(growable: false)
        : _repo.allScheduledRequests;
    final requests = all
        .where((r) {
          if (_slotTypeFilter != null && r.bloodType != _slotTypeFilter) {
            return false;
          }
          return _matchesSlotFilter(r, _slotFilter);
        })
        .toList(growable: false);
    final pending = all.where((r) => r.isAwaitingReview).length;
    final fulfilled = all
        .where((r) => r.status == RequestStatus.fulfilled)
        .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TabangFilterBar(
          filters: [
            _bloodTypeDropdown(
              label: 'Blood type',
              value: _slotTypeFilter,
              onChanged: (v) => setState(() => _slotTypeFilter = v),
              countFor: (value) => _slotCount(type: value, state: _slotFilter),
            ),
            TabangDropdown<_SlotFilter>(
              initialValue: _slotFilter,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Slot state',
                isDense: true,
              ),
              style: TextStyle(fontSize: 12.5, color: context.textColor),
              items: [
                for (final filter in _SlotFilter.values)
                  DropdownMenuItem<_SlotFilter>(
                    value: filter,
                    child: Text(filter.label),
                  ),
              ],
              onChanged: (v) =>
                  setState(() => _slotFilter = v ?? _SlotFilter.all),
              countFor: (value) => _slotCount(
                type: _slotTypeFilter,
                state: value ?? _SlotFilter.all,
              ),
            ),
          ],
        ),
        const SizedBox(height: TabangSpace.md),
        Text(
          pending == 0
              ? 'No booked slots are awaiting verification. Only verified '
                    'and opened requests count as confirmed.'
              : '$pending booked slot${pending == 1 ? '' : 's'} still need '
                    'verification. Rejected and cancelled slots remain closed.',
          style: TextStyle(fontSize: 12, height: 1.5, color: context.textMuted),
        ),
        if (fulfilled > 0) ...[
          const SizedBox(height: 2),
          Text(
            '$fulfilled fulfilled slot${fulfilled == 1 ? '' : 's'} on record — '
            'filter by Fulfilled to review or reopen them.',
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: context.textMuted,
            ),
          ),
        ],
        const SizedBox(height: TabangSpace.md),
        if (all.isEmpty)
          const EmptyState(
            art: TabangArt.requests,
            title: 'No booked slots',
            message:
                'Requester slots appear here once someone submits a request.',
          )
        else if (requests.isEmpty)
          const EmptyState(
            art: TabangArt.requests,
            title: 'No slots match these filters',
          )
        else
          for (final request in requests)
            Padding(
              padding: const EdgeInsets.only(bottom: TabangSpace.md),
              child: _buildBookedSlotCard(context, request),
            ),
      ],
    );
  }

  Widget _buildBookedSlotCard(BuildContext context, BloodRequest request) {
    final requester = _userById(request.requesterId);
    final pending = request.isAwaitingReview;
    final fulfilled = request.status == RequestStatus.fulfilled;
    final rejected = request.status == RequestStatus.rejected;
    final cancelled = request.status == RequestStatus.cancelled;
    final canAct = widget.currentUser.role.canFulfillRequests;
    final (label, tone) = fulfilled
        ? ('Fulfilled', Tone.success)
        : pending
        ? ('Awaiting verification', Tone.warning)
        : request.isBookedSlotConfirmed
        ? ('Slot confirmed', Tone.success)
        : rejected
        ? ('Rejected', Tone.danger)
        : ('Cancelled', Tone.neutral);
    return SurfaceCard(
      onTap: () => _showRequestDetails(context, request),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              BloodTypeChip(request.bloodType, size: 34),
              const SizedBox(width: TabangSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      request.patientAlias,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: context.textColor,
                      ),
                    ),
                    Text(
                      '${request.component.label} · '
                      '${request.unitsNeeded} unit'
                      '${request.unitsNeeded == 1 ? '' : 's'} · '
                      '${request.hospital}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: context.textMuted),
                    ),
                  ],
                ),
              ),
              StatusPill(label, tone: tone, dense: true),
            ],
          ),
          const SizedBox(height: TabangSpace.sm),
          Row(
            children: [
              const Icon(
                Icons.event_available_outlined,
                size: 15,
                color: TabangColors.crimson,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  request.scheduledFor == null
                      ? 'No slot booked'
                      : formatDateTime(request.scheduledFor!),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: context.textColor,
                  ),
                ),
              ),
              Text(
                '${request.id} · ',
                style: TextStyle(fontSize: 11, color: context.textMuted),
              ),
              UserMention(
                userId: request.requesterId,
                fallback: requester?.alias,
                style: TextStyle(fontSize: 11, color: context.textMuted),
              ),
            ],
          ),
          if (canAct && rejected) ...[
            const SizedBox(height: TabangSpace.sm),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () => _restoreRejectedRequest(context, request),
                icon: const Icon(Icons.undo, size: 15),
                label: const Text('Unreject / restore slot'),
              ),
            ),
          ],
          if (canAct && !rejected && !cancelled) ...[
            const SizedBox(height: TabangSpace.sm),
            Align(
              alignment: Alignment.centerLeft,
              child: fulfilled
                  ? AppRepository.isLive
                      ? const SizedBox.shrink()
                      : OutlinedButton.icon(
                          onPressed: () => _reopenRequest(context, request),
                          icon: const Icon(Icons.undo, size: 15),
                          label: const Text('Reopen (undo fulfilled)'),
                        )
                  : pending
                  ? FilledButton(
                      onPressed: () => _showRequestDetails(context, request),
                      child: const Text('Review slot'),
                    )
                  : request.canBeFulfilled
                  ? OutlinedButton(
                      onPressed: () => _fulfilRequest(context, request),
                      child: const Text('Mark fulfilled'),
                    )
                  // Slot confirmed but the requester has not chosen a donor yet:
                  // a donor-network request can only be fulfilled once Matched.
                  // Without this the card looked broken — a status with no
                  // action at all.
                  : TextButton.icon(
                      onPressed: () => _showRequestDetails(context, request),
                      icon: const Icon(Icons.hourglass_empty, size: 15),
                      label: const Text('Awaiting donor'),
                    ),
            ),
          ],
        ],
      ),
    );
  }

  /// Restores a rejected request to the review queue. A rejected slot remains
  /// read-only until this explicit staff/admin action succeeds.
  Future<void> _restoreRejectedRequest(
    BuildContext context,
    BloodRequest request,
  ) async {
    if (request.status != RequestStatus.rejected ||
        !widget.currentUser.role.canFulfillRequests) {
      return;
    }

    final confirmed = await confirmAction(
      context,
      title: 'Restore rejected request?',
      message:
          'This returns the request to the chapter review queue, makes its information editable again, and notifies the requester.',
      confirmLabel: 'Restore request',
    );
    if (!confirmed || !context.mounted) return;

    var restored = false;
    try {
      if (AppRepository.isLive) {
        restored = await AppRepository.supabase!.undoRejectRequest(
          request.id,
          actorId: widget.currentUser.id,
        );
        if (restored) await widget.onRequestChanged?.call();
      } else {
        restored = _repo.undoRejectRequest(
          request.id,
          actorId: widget.currentUser.id,
        );
      }
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        TabangSnackBar(content: Text('Could not restore the rejected slot: $error')),
      );
      return;
    }

    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(
          restored
              ? 'Request ${request.id} restored to the review queue. Editing is available again.'
              : 'Request ${request.id} could not be restored.',
        ),
      ),
    );
  }

  /// Reverses a mistaken fulfilment from the Booked-slots list, mirroring the
  /// Undo on the fulfil snackbar.
  void _reopenRequest(BuildContext context, BloodRequest request) {
    final ok = _repo.reopenFulfilledRequest(
      request.id,
      actorId: widget.currentUser.id,
    );
    ScaffoldMessenger.of(context).showSnackBar(
      TabangSnackBar(
        content: Text(
          ok
              ? 'Request ${request.id} reopened — no longer fulfilled.'
              : 'Request ${request.id} could not be reopened.',
        ),

        action: ok
            ? SnackBarAction(
                label: 'Undo',
                onPressed: () => _repo.markRequestFulfilled(
                  request.id,
                  actorId: widget.currentUser.id,
                ),
              )
            : null,
      ),
    );
  }

  /// Receive a new bag. Expiry is derived from the component shelf life, so
  /// staff cannot enter an impossible date.
  void _showAddUnitDialog(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => _AddUnitDialog(
        onAdd: (bloodType, component, storageBay, collectedOn, barcode) async {
          if (AppRepository.isLive) {
            return AppRepository.supabase!.addBloodUnit(
              bloodType: bloodType,
              component: component,
              storageBay: storageBay,
              collectedOn: collectedOn,
              barcode: barcode,
            );
          }
          return _repo.addBloodUnit(
            actorId: widget.currentUser.id,
            bloodType: bloodType,
            component: component,
            storageBay: storageBay,
            collectedOn: collectedOn,
            barcode: barcode,
          );
        },
        onAdded: (unit) {
          if (unit == null || !context.mounted) return;
          unawaited(_reloadLiveInventory());
          ScaffoldMessenger.of(context).showSnackBar(
            TabangSnackBar(
              content: Text(
                '${unit.barcode} added — expires '
                '${formatDate(unit.expiresOn)}.',
              ),
              action: SnackBarAction(
                label: 'Undo',
                onPressed: () async {
                  try {
                    final removed = await _removeUnit(unit.barcode);
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      TabangSnackBar(
                        content: Text(
                          removed
                              ? '${unit.barcode} removed again.'
                              : 'Could not undo the addition.',
                        ),
                      ),
                    );
                  } catch (error) {
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      TabangSnackBar(content: Text('Could not undo addition: $error')),
                    );
                  }
                },
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Dialog that collects a new bag and calls [TabangRepository.addBloodUnit].
class _AddUnitDialog extends StatefulWidget {
  const _AddUnitDialog({required this.onAdd, required this.onAdded});

  
  final Future<BloodUnit?> Function(
    BloodType bloodType,
    BloodComponent component,
    String storageBay,
    DateTime collectedOn,
    String? barcode,
  ) onAdd;
  final ValueChanged<BloodUnit?> onAdded;

  @override
  State<_AddUnitDialog> createState() => _AddUnitDialogState();
}

class _AddUnitDialogState extends State<_AddUnitDialog> {
  final TextEditingController _bay = TextEditingController();
  final TextEditingController _barcode = TextEditingController();

  BloodType _type = BloodType.oPos;
  BloodComponent _component = BloodComponent.packedRbc;
  DateTime _collected = DateTime.now();
  bool _saving = false;
  String? _error;

  DateTime get _expires => _collected.add(
    Duration(days: TabangRepository.shelfLifeDays[_component] ?? 42),
  );

  @override
  void dispose() {
    _bay.dispose();
    _barcode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add blood unit'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TabangDropdown<BloodType>(
                initialValue: _type,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Blood type',
                  isDense: true,
                ),
                items: BloodType.values
                    .map(
                      (t) => DropdownMenuItem(value: t, child: Text(t.label)),
                    )
                    .toList(),
                onChanged: (v) => setState(() => _type = v ?? _type),
              ),
              const SizedBox(height: TabangSpace.md),
              TabangDropdown<BloodComponent>(
                initialValue: _component,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Component',
                  isDense: true,
                ),
                items: BloodComponent.values
                    .map(
                      (c) => DropdownMenuItem(value: c, child: Text(c.label)),
                    )
                    .toList(),
                onChanged: (v) => setState(() => _component = v ?? _component),
              ),
              const SizedBox(height: TabangSpace.md),
              TextField(
                controller: _bay,
                decoration: const InputDecoration(
                  labelText: 'Storage bay',
                  hintText: 'e.g. Fridge A · Shelf 2',
                  isDense: true,
                ),
              ),
              const SizedBox(height: TabangSpace.md),
              TextField(
                controller: _barcode,
                decoration: const InputDecoration(
                  labelText: 'Barcode (optional — generated when blank)',
                  isDense: true,
                ),
              ),
              const SizedBox(height: TabangSpace.md),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('Collected on'),
                subtitle: Text(formatDate(_collected)),
                trailing: TextButton(
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _collected,
                      firstDate: DateTime.now().subtract(
                        const Duration(days: 2),
                      ),
                      lastDate: DateTime.now(),
                    );
                    if (picked != null) setState(() => _collected = picked);
                  },
                  child: const Text('Change'),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: TabangSpace.sm),
                Text(
                  _error!,
                  style: const TextStyle(color: TabangColors.danger, fontSize: 12),
                ),
              ],
              Text(
                'Expires ${formatDate(_expires)} '
                '(${TabangRepository.shelfLifeDays[_component]} days shelf life)',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving
              ? null
              : () async {
                  setState(() {
                    _saving = true;
                    _error = null;
                  });
                  try {
                    final unit = await widget.onAdd(
                      _type,
                      _component,
                      _bay.text,
                      _collected,
                      _barcode.text,
                    );
                    if (!mounted) return;
                    if (unit == null) {
                      setState(() {
                        _saving = false;
                        _error = 'The unit could not be added. Check its barcode.';
                      });
                      return;
                    }
                    widget.onAdded(unit);
                    if (!context.mounted) return;
                    Navigator.pop(context);
                  } catch (error) {
                    if (!mounted) return;
                    setState(() {
                      _saving = false;
                      _error = 'Could not add unit: $error';
                    });
                  }
                },
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Add to stock'),
        ),
      ],
    );
  }
}
