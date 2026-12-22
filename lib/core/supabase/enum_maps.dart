/// Explicit, bidirectional mappings between the Dart enums in
/// `lib/core/models.dart` and the Postgres enum labels in
/// `docs/backend/supabase_schema.sql`.
///
/// Do NOT use `enum.name.toUpperCase()` or similar. The schema is not a
/// mechanical transform of the Dart names:
///   * `BloodType.oNeg`      -> 'O_NEG'    (not 'ONEG')
///   * `BloodComponent.packedRbc` -> 'PACKED_RBC' (not 'PACKEDRBC')
///   * `RequestStatus.pendingReview` -> 'pending_review' (not 'PENDINGREVIEW')
///   * `ActivityKind.donationWindow` -> 'donation_window'
///
/// A wrong literal is not caught by the Dart analyzer; it becomes a Postgres
/// `22P02: invalid input value for enum ...` at runtime. These tables are the
/// one place that transform lives, and `test/supabase/enum_maps_test.dart`
/// round-trips every value so a mismatch fails CI, not production.
library;

import '../models.dart';

class EnumMaps {
  const EnumMaps._();

  // ---------------------------------------------------------- blood_type
  static const Map<BloodType, String> bloodTypeToDb = {
    BloodType.oNeg: 'O_NEG',
    BloodType.oPos: 'O_POS',
    BloodType.aNeg: 'A_NEG',
    BloodType.aPos: 'A_POS',
    BloodType.bNeg: 'B_NEG',
    BloodType.bPos: 'B_POS',
    BloodType.abNeg: 'AB_NEG',
    BloodType.abPos: 'AB_POS',
  };

  static final Map<String, BloodType> bloodTypeFromDb = {
    for (final e in bloodTypeToDb.entries) e.value: e.key,
  };

  // ------------------------------------------------------ blood_component
  static const Map<BloodComponent, String> bloodComponentToDb = {
    BloodComponent.wholeBlood: 'WHOLE_BLOOD',
    BloodComponent.packedRbc: 'PACKED_RBC',
    BloodComponent.platelets: 'PLATELETS',
    BloodComponent.plasma: 'PLASMA',
  };

  static final Map<String, BloodComponent> bloodComponentFromDb = {
    for (final e in bloodComponentToDb.entries) e.value: e.key,
  };

  // ---------------------------------------------------------- unit_status
  static const Map<UnitStatus, String> unitStatusToDb = {
    UnitStatus.available: 'available',
    UnitStatus.reserved: 'reserved',
    UnitStatus.quarantined: 'quarantined',
    UnitStatus.dispatched: 'dispatched',
    UnitStatus.expired: 'expired',
  };

  static final Map<String, UnitStatus> unitStatusFromDb = {
    for (final e in unitStatusToDb.entries) e.value: e.key,
  };

  // ------------------------------------------------------- account_status
  static const Map<AccountStatus, String> accountStatusToDb = {
    AccountStatus.unverified: 'unverified',
    AccountStatus.verified: 'verified',
    AccountStatus.warned: 'warned',
    AccountStatus.suspended: 'suspended',
  };

  static final Map<String, AccountStatus> accountStatusFromDb = {
    for (final e in accountStatusToDb.entries) e.value: e.key,
  };

  // ------------------------------------------------------------ user_role
  static const Map<UserRole, String> userRoleToDb = {
    UserRole.user: 'user',
    UserRole.donor: 'donor',
    UserRole.recipient: 'recipient',
    UserRole.staff: 'staff',
    UserRole.admin: 'admin',
  };

  static final Map<String, UserRole> userRoleFromDb = {
    for (final e in userRoleToDb.entries) e.value: e.key,
  };

  // ------------------------------------------------------ request_urgency
  static const Map<RequestUrgency, String> requestUrgencyToDb = {
    RequestUrgency.routine: 'routine',
    RequestUrgency.urgent: 'urgent',
    RequestUrgency.critical: 'critical',
  };

  static final Map<String, RequestUrgency> requestUrgencyFromDb = {
    for (final e in requestUrgencyToDb.entries) e.value: e.key,
  };

  // ------------------------------------------------------- request_status
  static const Map<RequestStatus, String> requestStatusToDb = {
    RequestStatus.pendingReview: 'pending_review',
    RequestStatus.open: 'open',
    RequestStatus.matched: 'matched',
    RequestStatus.fulfilled: 'fulfilled',
    RequestStatus.rejected: 'rejected',
    RequestStatus.cancelled: 'cancelled',
  };

  static final Map<String, RequestStatus> requestStatusFromDb = {
    for (final e in requestStatusToDb.entries) e.value: e.key,
  };

  // ------------------------------------------------------- request_source
  static const Map<RequestSource, String> requestSourceToDb = {
    RequestSource.bloodBank: 'blood_bank',
    RequestSource.donorNetwork: 'donor_network',
  };

  static final Map<String, RequestSource> requestSourceFromDb = {
    for (final e in requestSourceToDb.entries) e.value: e.key,
  };

  // ------------------------------------------------------ response_status
  static const Map<ResponseStatus, String> responseStatusToDb = {
    ResponseStatus.pending: 'pending',
    ResponseStatus.selected: 'selected',
    ResponseStatus.declined: 'declined',
    ResponseStatus.withdrawn: 'withdrawn',
  };

  static final Map<String, ResponseStatus> responseStatusFromDb = {
    for (final e in responseStatusToDb.entries) e.value: e.key,
  };

  // -------------------------------------------------------- report_status
  static const Map<ReportStatus, String> reportStatusToDb = {
    ReportStatus.open: 'open',
    ReportStatus.resolved: 'resolved',
    ReportStatus.dismissed: 'dismissed',
  };

  static final Map<String, ReportStatus> reportStatusFromDb = {
    for (final e in reportStatusToDb.entries) e.value: e.key,
  };

  // ----------------------------------------------------- moderation_flag
  static const Map<ModerationFlag, String> moderationFlagToDb = {
    ModerationFlag.clean: 'clean',
    ModerationFlag.flagged: 'flagged',
    ModerationFlag.inappropriate: 'inappropriate',
    ModerationFlag.spam: 'spam',
  };

  static final Map<String, ModerationFlag> moderationFlagFromDb = {
    for (final e in moderationFlagToDb.entries) e.value: e.key,
  };

  // ------------------------------------------- donor_application_status
  static const Map<DonorApplicationStatus, String> donorApplicationStatusToDb =
      {
        DonorApplicationStatus.pending: 'pending',
        DonorApplicationStatus.documentsRequested: 'documents_requested',
        DonorApplicationStatus.verified: 'verified',
        DonorApplicationStatus.rejected: 'rejected',
      };

  static final Map<String, DonorApplicationStatus>
  donorApplicationStatusFromDb = {
    for (final e in donorApplicationStatusToDb.entries) e.value: e.key,
  };

  // -------------------------------------------------------- drive_approval
  static const Map<DriveApproval, String> driveApprovalToDb = {
    DriveApproval.pending: 'pending',
    DriveApproval.approved: 'approved',
    DriveApproval.rejected: 'rejected',
    DriveApproval.cancelled: 'cancelled',
  };

  static final Map<String, DriveApproval> driveApprovalFromDb = {
    for (final e in driveApprovalToDb.entries) e.value: e.key,
  };

  // ------------------------------------------------------ content_category
  static const Map<ContentCategory, String> contentCategoryToDb = {
    ContentCategory.explore: 'explore',
    ContentCategory.tips: 'tips',
    ContentCategory.eligibility: 'eligibility',
    ContentCategory.drives: 'drives',
    ContentCategory.stories: 'stories',
  };

  static final Map<String, ContentCategory> contentCategoryFromDb = {
    for (final e in contentCategoryToDb.entries) e.value: e.key,
  };

  // -------------------------------------------------------- activity_kind
  static const Map<ActivityKind, String> activityKindToDb = {
    ActivityKind.donation: 'donation',
    ActivityKind.donationWindow: 'donation_window',
    ActivityKind.profile: 'profile',
    ActivityKind.avatar: 'avatar',
    ActivityKind.verification: 'verification',
    ActivityKind.warning: 'warning',
    ActivityKind.suspension: 'suspension',
    ActivityKind.application: 'application',
    ActivityKind.report: 'report',
    ActivityKind.requestSubmitted: 'request_submitted',
    ActivityKind.requestVerified: 'request_verified',
    ActivityKind.requestRejected: 'request_rejected',
    ActivityKind.requestReopened: 'request_reopened',
    ActivityKind.driveUpdate: 'drive_update',
    ActivityKind.inventory: 'inventory',
    ActivityKind.readinessTargets: 'readiness_targets',
  };

  static final Map<String, ActivityKind> activityKindFromDb = {
    for (final e in activityKindToDb.entries) e.value: e.key,
  };

  // -------------------------------------------------------- document_kind
  //
  // The Dart side stores document kinds as the human-readable strings in
  // [RequestDocuments] (`"Doctor's request form"`, etc.). The DB side uses
  // snake_case enum labels. This map is the bridge.
  static const Map<String, String> documentKindToDb = {
    "Doctor's request form": 'doctors_form',
    'Blood transfusion slip': 'transfusion_slip',
    'Valid hospital patient ID': 'patient_id',
    'Blood typing / cross-match result': 'typing_result',
  };

  static final Map<String, String> documentKindFromDb = {
    for (final e in documentKindToDb.entries) e.value: e.key,
  };

  // ------------------------------------------ thread_kind (schema only)
  //
  // There is no Dart `ThreadKind` enum in models.dart. `ChatThread` carries
  // `isGroup` and `memberIds` instead. The mapper derives the DB thread kind
  // from those fields; these constants are the DB labels.
  static const String threadKindDirect = 'direct';
  static const String threadKindChapter = 'chapter';
  static const String threadKindGroup = 'group';
}
