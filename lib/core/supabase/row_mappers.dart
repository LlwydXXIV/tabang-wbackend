/// Row <-> model mapping between `lib/core/models.dart` and the Postgres
/// shapes in `docs/backend/supabase_schema.sql`.
///
/// Rules this file follows, on purpose:
///   * Enum strings go through [EnumMaps], never through `.name` transforms.
///   * Timestamps arrive as ISO-8601 UTC strings and are parsed to local
///     [DateTime] for display; writes are converted back to UTC.
///   * Nullable DB columns become nullable model fields; missing optional
///     columns are left null, never defaulted to a fake value.
///   * Fields the model does not have (row_version, created_by, storage_path,
///     etc.) are dropped on read and never invented on write. If the model
///     later grows a field, add it here — do not smuggle it through `metadata`.
///   * `RequestDocument.bytes` is never serialized. File content lives in the
///     private `request-documents` Storage bucket; the DB row stores only the
///     path and metadata.
library;

import '../models.dart';
import 'enum_maps.dart';

class RowMappers {
  const RowMappers._();

  // ------------------------------------------------------------- AppUser

  static ChatContact chatContactFromPublicDirectoryRow(
    Map<String, dynamic> row,
  ) {
    return ChatContact(
      id: row['user_id'] as String,
      alias: row['alias'] as String,
      role: EnumMaps.userRoleFromDb[row['role'] as String] ?? UserRole.user,
      barangay: row['barangay'] as String?,
      photoAsset: row['photo_path'] as String?,
    );
  }

  static AppUser appUserFromRow(Map<String, dynamic> row) {
    return AppUser(
      id: row['id'] as String,
      firstName: (row['first_name'] as String?) ?? '',
      middleName: row['middle_name'] as String?,
      lastName: (row['last_name'] as String?) ?? '',
      alias: row['alias'] as String,
      publicHandle: row['public_handle'] as String?,
      showRealName: (row['show_real_name'] as bool?) ?? false,
      email: row['email'] as String,
      phone: (row['phone'] as String?) ?? '',
      barangay: (row['barangay'] as String?) ?? 'Zone 1',
      role: EnumMaps.userRoleFromDb[row['role'] as String] ?? UserRole.user,
      photoAsset: row['photo_path'] as String?,
      registeredOn: _dt(row['created_at']) ?? DateTime.now(),
      bloodType: _bloodType(row['blood_type']),
      birthDate: _date(row['birth_date']),
      weightKg: (row['weight_kg'] as num?)?.toDouble(),
      status:
          EnumMaps.accountStatusFromDb[row['status'] as String] ??
          AccountStatus.unverified,
      warningCount: (row['warning_count'] as num?)?.toInt() ?? 0,
      suspensionReason: row['suspension_reason'] as String?,
      lastDonationDate: _date(row['last_donation_date']),
      lastDonationComponent: _bloodComponent(row['last_donation_component']),
      totalDonations: (row['total_donations'] as num?)?.toInt() ?? 0,
      isAvailable: (row['is_available'] as bool?) ?? true,
      lastActiveAt: _dt(row['last_active_at']),
      bloodCardVerified: (row['blood_card_verified'] as bool?) ?? false,
      shareBarangay: (row['share_barangay'] as bool?) ?? true,
      notifyRequests: (row['notify_requests'] as bool?) ?? true,
      notifyChat: (row['notify_chat'] as bool?) ?? true,
      notifyNews: (row['notify_news'] as bool?) ?? true,
      onboardingCompleted: (row['onboarding_completed'] as bool?) ?? false,
      allowedComponents: _componentList(row['allowed_components']),
    );
  }

  /// Insert payload for `public.profiles`. `id` must be the `auth.users.id`.
  ///
  /// `full_name` is a generated column and must not be sent.
  /// `role`/`status` are deliberately omitted: RLS and the profile-creation
  /// trigger own them, and a client insert that set `role = 'admin'` would be
  /// rejected or, worse, accepted if RLS drifted.
  static Map<String, dynamic> appUserToInsert(AppUser user) {
    return {
      'id': user.id,
      'first_name': user.firstName,
      'middle_name': user.middleName,
      'last_name': user.lastName,
      'alias': user.alias,
      'email': user.email,
      'phone': user.phone,
      'barangay': user.barangay,
      'blood_type': _bloodTypeToDb(user.bloodType),
      'birth_date': _dateToDb(user.birthDate),
      'weight_kg': user.weightKg,
      'blood_card_verified': user.bloodCardVerified,
      'share_barangay': user.shareBarangay,
      'notify_requests': user.notifyRequests,
      'notify_chat': user.notifyChat,
      'notify_news': user.notifyNews,
      'onboarding_completed': user.onboardingCompleted,
      'photo_path': user.photoAsset,
      'allowed_components': _componentListToDb(user.allowedComponents),
    };
  }

  /// Update payload for the fields `update_own_profile` whitelists. Anything
  /// not in this map must go through a dedicated RPC.
  static Map<String, dynamic> appUserToSelfUpdate(AppUser user) {
    return {
      'p_first_name': user.firstName,
      'p_middle_name': user.middleName,
      'p_last_name': user.lastName,
      'p_alias': user.alias,
      'p_phone': user.phone,
      'p_barangay': user.barangay,
      'p_blood_type': _bloodTypeToDb(user.bloodType),
      'p_weight_kg': user.weightKg,
      'p_share_barangay': user.shareBarangay,
      'p_notify_requests': user.notifyRequests,
      'p_notify_chat': user.notifyChat,
      'p_notify_news': user.notifyNews,
      'p_photo_path': user.photoAsset,
    };
  }

  // ------------------------------------------------------ DonorApplication

  static DonorApplication donorApplicationFromRow(Map<String, dynamic> row) {
    return DonorApplication(
      id: row['id'] as String,
      userId: row['user_id'] as String,
      submittedAt: _dt(row['submitted_at']) ?? DateTime.now(),
      status:
          EnumMaps.donorApplicationStatusFromDb[row['status'] as String? ??
              'pending'] ??
          DonorApplicationStatus.pending,
      hasExistingCard: (row['has_existing_card'] as bool?) ?? false,
      cardNumber: row['card_number'] as String?,
      preferredVisit: _date(row['preferred_visit']),
      note: row['note'] as String?,
      requestedDocuments:
          (row['requested_documents'] as List<dynamic>?)
              ?.whereType<String>()
              .toList(growable: false) ??
          const [],
      staffNote: row['staff_note'] as String?,
      cancelledAt: _dt(row['cancelled_at']),
    );
  }

  static DonorRegistrationDocument donorRegistrationDocumentFromRow(
    Map<String, dynamic> row,
  ) {
    return DonorRegistrationDocument(
      id: row['id'] as String,
      userId: row['user_id'] as String,
      kind: row['document_kind'] as String,
      fileName: row['file_name'] as String,
      storagePath: row['storage_path'] as String,
      mimeType: row['mime_type'] as String,
      sizeBytes: (row['size_bytes'] as num).toInt(),
      uploadedBy: row['uploaded_by'] as String,
      createdAt: _dt(row['created_at']) ?? DateTime.now(),
      updatedAt: _dt(row['updated_at']) ?? DateTime.now(),
    );
  }

  // ------------------------------------------------------------ BloodUnit

  static BloodUnit bloodUnitFromRow(Map<String, dynamic> row) {
    return BloodUnit(
      barcode: row['barcode'] as String,
      bloodType: _bloodType(row['blood_type'])!,
      component: _bloodComponent(row['component'])!,
      storageBay: (row['storage_bay'] as String?) ?? 'Unassigned',
      status:
          EnumMaps.unitStatusFromDb[row['status'] as String] ??
          UnitStatus.available,
      collectedOn: _date(row['collected_on']) ?? DateTime.now(),
      expiresOn: _dt(row['expires_on']) ?? DateTime.now(),
      reservedBy: row['reserved_by'] as String?,
      reservationNote: row['reservation_note'] as String?,
      reservedAt: _dt(row['reserved_at']),
    );
  }

  /// Row from `blood_units_public`, which is what community screens read.
  /// It has no `reserved_by` or `reservation_note`; the `is_reserved` flag
  /// stands in for "someone holds it" without naming who.
  static BloodUnit bloodUnitFromPublicRow(Map<String, dynamic> row) {
    return BloodUnit(
      barcode: row['barcode'] as String,
      bloodType: _bloodType(row['blood_type'])!,
      component: _bloodComponent(row['component'])!,
      storageBay: (row['storage_bay'] as String?) ?? 'Unassigned',
      status:
          EnumMaps.unitStatusFromDb[(row['effective_status'] ?? row['status'])
              as String] ??
          UnitStatus.available,
      collectedOn: _date(row['collected_on']) ?? DateTime.now(),
      expiresOn: _dt(row['expires_on']) ?? DateTime.now(),
      reservedBy: (row['is_reserved'] as bool? ?? false) ? '__held__' : null,
    );
  }

  // ---------------------------------------------------- RemovedUnitRecord

  static RemovedUnitRecord removedUnitRecordFromRow(
    Map<String, dynamic> row,
  ) {
    final snapshot = Map<String, dynamic>.from(
      row['unit_snapshot'] as Map,
    );
    return RemovedUnitRecord(
      unit: bloodUnitFromRow(snapshot),
      removedAt: _dt(row['removed_at']) ?? DateTime.now(),
      removedById: (row['removed_by'] as String?) ?? '',
      restored: row['restored_at'] != null,
    );
  }

  // --------------------------------------------------------- BloodRequest

  static BloodRequest bloodRequestFromRow(
    Map<String, dynamic> row, {
    List<RequestDocument> documents = const [],
  }) {
    return BloodRequest(
      id: row['id'] as String,
      requesterId: row['requester_id'] as String,
      patientAlias: row['patient_alias'] as String,
      bloodType: _bloodType(row['blood_type'])!,
      component: _bloodComponent(row['component'])!,
      unitsNeeded: (row['units_needed'] as num).toInt(),
      hospital: row['hospital'] as String,
      barangay: row['barangay'] as String,
      urgency:
          EnumMaps.requestUrgencyFromDb[row['urgency'] as String] ??
          RequestUrgency.routine,
      createdAt: _dt(row['created_at']) ?? DateTime.now(),
      status:
          EnumMaps.requestStatusFromDb[row['status'] as String] ??
          RequestStatus.pendingReview,
      unitsFulfilled: (row['units_fulfilled'] as num?)?.toInt() ?? 0,
      source:
          EnumMaps.requestSourceFromDb[row['source'] as String] ??
          RequestSource.donorNetwork,
      note: row['note'] as String?,
      scheduledFor: _dt(row['scheduled_for']),
      postToDonorNetwork: (row['post_to_donor_network'] as bool?) ?? true,
      reviewNote: row['review_note'] as String?,
      reviewedById: row['reviewed_by'] as String?,
      // Documents and assigned units are separate tables. Callers that need
      // them must fetch `request_documents` / `request_units` and attach.
      documents: documents,
      assignedUnitIds: const [],
    );
  }

  /// Row from `request_public`, which carries no requester id, no notes and no
  /// review data. `requesterId` is deliberately left empty — the community
  /// surface never needs it, and inventing one would be a privacy leak.
  static BloodRequest bloodRequestFromPublicRow(Map<String, dynamic> row) {
    return BloodRequest(
      id: row['id'] as String,
      requesterId: '',
      patientAlias: row['patient_alias'] as String,
      bloodType: _bloodType(row['blood_type'])!,
      component: _bloodComponent(row['component'])!,
      unitsNeeded: (row['units_needed'] as num).toInt(),
      hospital: row['hospital'] as String,
      barangay: row['barangay'] as String,
      urgency:
          EnumMaps.requestUrgencyFromDb[row['urgency'] as String] ??
          RequestUrgency.routine,
      createdAt: _dt(row['created_at']) ?? DateTime.now(),
      status:
          EnumMaps.requestStatusFromDb[row['status'] as String] ??
          RequestStatus.open,
      unitsFulfilled: (row['units_fulfilled'] as num?)?.toInt() ?? 0,
      source:
          EnumMaps.requestSourceFromDb[row['source'] as String] ??
          RequestSource.donorNetwork,
      scheduledFor: _dt(row['scheduled_for']),
      postToDonorNetwork: (row['post_to_donor_network'] as bool?) ?? true,
    );
  }

  /// Named arguments for `submit_request`. Requester identity and source are
  /// deliberately absent: Postgres derives the requester from auth.uid() and
  /// chooses the source from compatible inventory.
  static Map<String, dynamic> bloodRequestSubmitParams({
    required String requestId,
    required String patientAlias,
    required BloodType bloodType,
    required BloodComponent component,
    required int unitsNeeded,
    required String hospital,
    required String barangay,
    required RequestUrgency urgency,
    String? note,
    required DateTime scheduledFor,
    required bool postToDonorNetwork,
    required List<Map<String, dynamic>> documents,
  }) {
    return {
      'p_request_id': requestId,
      'p_patient_alias': patientAlias.trim(),
      'p_blood_type': EnumMaps.bloodTypeToDb[bloodType],
      'p_component': EnumMaps.bloodComponentToDb[component],
      'p_units_needed': unitsNeeded,
      'p_hospital': hospital,
      'p_barangay': barangay,
      'p_urgency': EnumMaps.requestUrgencyToDb[urgency],
      'p_note': note?.trim().isEmpty ?? true ? null : note!.trim(),
      'p_scheduled_for': scheduledFor.toUtc().toIso8601String(),
      'p_post_to_donor_network': postToDonorNetwork,
      'p_documents': documents,
    };
  }

  // ------------------------------------------------------- RequestDocument

  /// Row from `public.request_documents`.
  ///
  /// `bytes` is always null: the payload lives in Storage, addressed by
  /// `storage_path`. The model has no `storagePath` field yet, so the path is
  /// dropped here — a known gap, noted in the PR description, not silently
  /// smuggled into `previewAsset`.
  static RequestDocument requestDocumentFromRow(Map<String, dynamic> row) {
    return RequestDocument(
      id: row['id'] as String?,
      kind:
          EnumMaps.documentKindFromDb[row['kind'] as String] ??
          (row['kind'] as String),
      fileName: row['file_name'] as String,
      sizeBytes: (row['size_bytes'] as num?)?.toInt() ?? 0,
      previewAsset: row['preview_asset'] as String?,
      storagePath: row['storage_path'] as String?,
    );
  }

  // ------------------------------------------------------- RequestResponse

  static RequestResponse requestResponseFromRow(Map<String, dynamic> row) {
    return RequestResponse(
      id: row['id'] as String,
      requestId: row['request_id'] as String,
      donorId: row['donor_id'] as String,
      donorAlias: (row['donor_handle_snapshot'] as String?) ?? '',
      createdAt: _dt(row['created_at']) ?? DateTime.now(),
      message: row['message'] as String?,
      status:
          EnumMaps.responseStatusFromDb[row['status'] as String] ??
          ResponseStatus.pending,
    );
  }

  // ------------------------------------------------------- AccountWarning

  static AccountWarning accountWarningFromRow(Map<String, dynamic> row) {
    return AccountWarning(
      id: row['id'] as String,
      userId: row['user_id'] as String,
      level: (row['level'] as num).toInt(),
      message: row['message'] as String,
      issuedById: row['issued_by'] as String,
      issuedByAlias: (row['issued_by_alias_snapshot'] as String?) ?? '',
      issuedAt: _dt(row['issued_at']) ?? DateTime.now(),
      acknowledgedAt: _dt(row['acknowledged_at']),
    );
  }

  // -------------------------------------------------------- UserReport

  static UserReport userReportFromRow(Map<String, dynamic> row) {
    return UserReport(
      id: row['id'] as String,
      reporterId: row['reporter_id'] as String,
      reporterAlias: (row['reporter_alias_snapshot'] as String?) ?? 'TABANG member',
      reportedUserId: row['reported_user_id'] as String,
      reportedAlias: (row['reported_alias_snapshot'] as String?) ?? 'TABANG member',
      reason: row['reason'] as String,
      details: row['details'] as String?,
      createdAt: _dt(row['created_at']) ?? DateTime.now(),
      threadId: row['thread_id'] as String?,
      status: EnumMaps.reportStatusFromDb[row['status'] as String] ?? ReportStatus.open,
    );
  }

  // ----------------------------------------------------- AppNotification

  static AppNotification notificationFromRow(Map<String, dynamic> row) {
    return AppNotification(
      id: row['id'] as String,
      kind: row['kind'] as String,
      title: row['title'] as String,
      body: row['body'] as String,
      entityTable: row['entity_table'] as String?,
      entityId: row['entity_id'] as String?,
      createdAt: _dt(row['created_at']) ?? DateTime.now(),
      readAt: _dt(row['read_at']),
    );
  }

  // --------------------------------------------------- ProjectFeedback

  static ProjectFeedback projectFeedbackFromRow(Map<String, dynamic> row) {
    return ProjectFeedback(
      id: row['id'] as String,
      reporterId: row['reporter_id'] as String,
      reporterAlias: (row['reporter_alias_snapshot'] as String?) ?? 'TABANG member',
      reporterHandle: row['reporter_public_handle'] as String?,
      category: row['category'] as String,
      message: row['message'] as String,
      status: ProjectFeedbackStatus.values.firstWhere(
        (status) => status.name == row['status'],
        orElse: () => ProjectFeedbackStatus.open,
      ),
      adminNote: row['admin_note'] as String?,
      createdAt: _dt(row['created_at']) ?? DateTime.now(),
      reviewedAt: _dt(row['reviewed_at']),
    );
  }

  // --------------------------------------------------------- ChatMessage

  static ChatMessage chatMessageFromRow(Map<String, dynamic> row) {
    return ChatMessage(
      id: row['id'] as String,
      senderId: (row['sender_id'] as String?) ?? 'system',
      senderAlias: (row['sender_alias_snapshot'] as String?) ?? 'TABANG',
      text: row['text'] as String,
      sentAt: _dt(row['sent_at']) ?? DateTime.now(),
      flag:
          EnumMaps.moderationFlagFromDb[row['flag'] as String] ??
          ModerationFlag.clean,
      flagReason: row['flag_reason'] as String?,
      sentAsChapter: (row['sent_as_chapter'] as bool?) ?? false,
    );
  }

  // ---------------------------------------------------------- ChatThread

  /// A `ChatThread` needs a `chat_threads` row plus its `chat_thread_members`
  /// rows plus, optionally, its messages. This mapper assembles the thread
  /// from those pieces rather than pretending a single row carries them.
  ///
  /// [members] must be the rows from `chat_thread_members` for this thread.
  /// [messages] must be the rows from `chat_messages`, oldest first.
  static ChatThread chatThreadFromRows({
    required Map<String, dynamic> threadRow,
    required List<Map<String, dynamic>> members,
    required List<Map<String, dynamic>> messages,
  }) {
    final kind = threadRow['kind'] as String? ?? EnumMaps.threadKindDirect;
    final isGroup =
        kind == EnumMaps.threadKindGroup || kind == EnumMaps.threadKindChapter;

    final memberIds = members.map((m) => m['user_id'] as String).toList();
    final memberReadAt = <String, DateTime>{};
    for (final m in members) {
      final lastReadAt = _dt(m['last_read_at']);
      final joinedAt = _dt(m['joined_at']);
      final at =
          lastReadAt ??
          joinedAt?.subtract(const Duration(microseconds: 1));
      if (at != null) memberReadAt[m['user_id'] as String] = at;
    }

    // Direct threads: participantA is the first member, participantB the
    // second. Group threads keep the first two for the fields the model still
    // requires, but the real membership is `memberIds`.
    String participantAId = '';
    String participantBId = '';
    String participantAAlias = '';
    String participantBAlias = '';
    if (memberIds.isNotEmpty) {
      participantAId = memberIds[0];
      participantAAlias = (members[0]['alias_snapshot'] as String?) ?? '';
    }
    if (memberIds.length > 1) {
      participantBId = memberIds[1];
      participantBAlias = (members[1]['alias_snapshot'] as String?) ?? '';
    }

    return ChatThread(
      id: threadRow['id'] as String,
      participantAId: participantAId,
      participantAAlias: participantAAlias,
      participantBId: participantBId,
      participantBAlias: participantBAlias,
      messages: messages.map(chatMessageFromRow).toList(growable: false),
      identityRevealed: (threadRow['identity_revealed'] as bool?) ?? false,
      identityRevealRequestedBy:
          threadRow['identity_reveal_requested_by'] as String?,
      isMuted: (threadRow['is_muted'] as bool?) ?? false,
      participantAReadAt: participantAId.isEmpty
          ? null
          : memberReadAt[participantAId],
      participantBReadAt: participantBId.isEmpty
          ? null
          : memberReadAt[participantBId],
      groupName: threadRow['group_name'] as String?,
      memberIds: isGroup ? memberIds : const [],
      memberReadAt: isGroup ? memberReadAt : const {},
    );
  }

  /// The DB thread kind for a model thread. Direct threads have exactly two
  /// members and no group name; chapter threads involve the chapter account;
  /// everything else with a member list is a group.
  static String threadKindFor(ChatThread thread) {
    if (thread.isGroup) {
      if (thread.groupName == null) return EnumMaps.threadKindGroup;
      return EnumMaps.threadKindGroup;
    }
    if (thread.participantAId == 'USR-CHAPTER' ||
        thread.participantBId == 'USR-CHAPTER') {
      return EnumMaps.threadKindChapter;
    }
    return EnumMaps.threadKindDirect;
  }

  // ------------------------------------------------------------- helpers

  static BloodType? _bloodType(Object? raw) {
    if (raw == null) return null;
    return EnumMaps.bloodTypeFromDb[raw as String];
  }

  static String? _bloodTypeToDb(BloodType? type) =>
      type == null ? null : EnumMaps.bloodTypeToDb[type];

  static BloodComponent? _bloodComponent(Object? raw) {
    if (raw == null) return null;
    return EnumMaps.bloodComponentFromDb[raw as String];
  }

  static List<BloodComponent>? _componentList(Object? raw) {
    if (raw == null) return null;
    final list = raw as List<dynamic>;
    final out = <BloodComponent>[];
    for (final item in list) {
      final c = EnumMaps.bloodComponentFromDb[item as String];
      if (c != null) out.add(c);
    }
    return out;
  }

  static List<String>? _componentListToDb(List<BloodComponent>? list) =>
      list?.map((c) => EnumMaps.bloodComponentToDb[c]!).toList();

  static DateTime? _dt(Object? raw) {
    if (raw == null) return null;
    return DateTime.parse(raw as String).toLocal();
  }

  static DateTime? _date(Object? raw) {
    if (raw == null) return null;
    return DateTime.parse(raw as String);
  }

  static String? _dateToDb(DateTime? dt) {
    if (dt == null) return null;
    final d = dt.toUtc();
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  // Existing helpers stay: _bloodType, _bloodTypeToDb, _bloodComponent,
  // _componentList, _componentListToDb, _dt, _dtToDb,
  // _date, _dateToDb

  /// A `donor_directory_public` row projected into an [AppUser].
  ///
  /// Presence in this table means the server has already found the donor
  /// eligible. The projection intentionally contains no eligibility details,
  /// activity data, or donation history.
  static AppUser donorFromPublicDirectoryRow(Map<String, dynamic> row) {
    return AppUser(
      id: row['user_id'] as String,
      firstName: '',
      lastName: '',
      alias: '',
      publicDisplayName: row['display_name'] as String?,
      email: '',
      phone: '',
      barangay: (row['barangay'] as String?) ?? '',
      role: UserRole.donor,
      photoAsset: row['photo_path'] as String?,
      registeredOn: DateTime.now(),
      bloodType: _bloodType(row['blood_type']),
      isAvailable: true,
      shareBarangay: row['barangay'] != null,
      directoryIsEligible: true,
      donationHistoryAvailable: false,
    );
  }

  /// A staff-only `donor_directory` row, read under the table's `is_staff()`
  /// SELECT policy. Unlike the public projection, it carries the full
  /// eligibility and donation history needed by staff views.
  static AppUser donorFromInternalDirectoryRow(Map<String, dynamic> row) {
    return AppUser(
      id: row['user_id'] as String,
      firstName: '',
      lastName: '',
      alias: (row['public_handle'] as String?) ?? '',
      publicHandle: row['public_handle'] as String?,
      email: '',
      phone: '',
      barangay: (row['barangay'] as String?) ?? '',
      role: UserRole.donor,
      registeredOn: DateTime.now(),
      bloodType: _bloodType(row['blood_type']),
      status:
          EnumMaps.accountStatusFromDb[row['account_status'] as String] ??
          AccountStatus.unverified,
      shareBarangay: row['barangay'] != null,
      lastDonationDate: _date(row['last_donation_date']),
      lastDonationComponent: _bloodComponent(row['last_donation_component']),
      totalDonations: (row['total_donations'] as num?)?.toInt() ?? 0,
      isAvailable: (row['is_available'] as bool?) ?? false,
      lastActiveAt: _dt(row['last_active_at']),
      bloodCardVerified: (row['blood_card_verified'] as bool?) ?? false,
      directoryIsEligible: row['is_eligible'] as bool? ?? false,
      directoryEligibilityBlocker: row['eligibility_blocker'] as String?,
      directoryEligibleFrom: _date(row['eligible_from']),
      directoryDaysRemaining: (row['days_remaining'] as num?)?.toInt() ?? 0,
      donationHistoryAvailable: true,
    );
  }

  // ----------------------------------------------------------- BloodDrive

  static BloodDrive bloodDriveFromRow(Map<String, dynamic> row) {
    return BloodDrive(
      // The database UUID is the foreign key used by drive_interests and the
      // lifecycle RPCs. Keep legacy_id out of the write-facing model identity.
      id: (row['id'] as String?) ?? (row['legacy_id'] as String),
      title: row['title'] as String,
      venue: row['venue'] as String,
      barangay: row['barangay'] as String,
      startsAt: _dt(row['starts_at']) ?? DateTime.now(),
      endsAt: _dt(row['ends_at']) ?? DateTime.now(),
      expectedDonors: (row['expected_donors'] as num).toInt(),
      isOpenForRegistration: (row['is_open_for_registration'] as bool?) ?? true,
      photoAsset: row['photo_path'] as String?,
      lat: (row['lat'] as num?)?.toDouble(),
      lng: (row['lng'] as num?)?.toDouble(),
      approval:
          EnumMaps.driveApprovalFromDb[row['approval'] as String] ??
          DriveApproval.pending,
      proposedById: row['proposed_by'] as String?,
      reviewedById: row['reviewed_by'] as String?,
      reviewNote: row['review_note'] as String?,
      description: row['description'] as String?,
    );
  }

  // --------------------------------------------------------- ContentItem

  static ContentItem contentItemFromRow(Map<String, dynamic> row) {
    return ContentItem(
      id: (row['legacy_id'] as String?) ?? (row['id'] as String),
      title: row['title'] as String,
      subtitle: (row['subtitle'] as String?) ?? '',
      body: row['body'] as String,
      tag: (row['tag'] as String?) ?? '',
      category:
          EnumMaps.contentCategoryFromDb[row['category'] as String] ??
          ContentCategory.explore,
      imageAsset: row['image_path'] as String?,
    );
  }

  // -------------------------------------------------------- ActivityEvent

  static ActivityEvent activityEventFromRow(Map<String, dynamic> row) {
    return ActivityEvent(
      id: (row['legacy_id'] as String?) ?? (row['id'] as String),
      kind:
          EnumMaps.activityKindFromDb[row['kind'] as String] ??
          ActivityKind.profile,
      actorId: (row['actor_id'] as String?) ?? '',
      actorAlias: (row['actor_alias_snapshot'] as String?) ?? '',
      subjectId: row['subject_id'] as String?,
      subjectAlias: row['subject_alias_snapshot'] as String?,
      summary: row['summary'] as String,
      at: _dt(row['created_at']) ?? DateTime.now(),
    );
  }

  // ----------------------------------------------------- AnalyticsSummary

  static AnalyticsSummary analyticsSummaryFromRow(Map<String, dynamic> row) {
    return AnalyticsSummary(
      donationsToday: (row['donations_today'] as num?)?.toInt() ?? 0,
      donationsThisMonth: (row['donations_this_month'] as num?)?.toInt() ?? 0,
      registeredUsers: (row['registered_users'] as num?)?.toInt() ?? 0,
      activeDonors: (row['active_donors'] as num?)?.toInt() ?? 0,
      activeDrives: (row['active_drives'] as num?)?.toInt() ?? 0,
      topBarangay: (row['top_barangay'] as String?) ?? '—',
      unitsAvailable: (row['units_available'] as num?)?.toInt() ?? 0,
      openRequests: (row['open_requests'] as num?)?.toInt() ?? 0,
    );
  }

  // -------------------------------------------------------- BloodTypeStat

  static BloodTypeStat bloodTypeStatFromRow(Map<String, dynamic> row) {
    return BloodTypeStat(
      bloodType: _bloodType(row['blood_type'])!,
      donated: (row['donated'] as num?)?.toInt() ?? 0,
      requested: (row['requested'] as num?)?.toInt() ?? 0,
    );
  }

  // ---------------------------------------------------------- BarangayStat

  static BarangayStat barangayStatFromRow(Map<String, dynamic> row) {
    return BarangayStat(
      barangay: row['barangay'] as String,
      donationCount: (row['donation_count'] as num?)?.toInt() ?? 0,
      donorCount: (row['donor_count'] as num?)?.toInt() ?? 0,
    );
  }

  static BloodType? bloodTypeFromCode(String code) =>
      EnumMaps.bloodTypeFromDb[code];
} // ← this is the existing closing brace of RowMappers
