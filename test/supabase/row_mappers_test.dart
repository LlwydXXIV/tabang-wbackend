import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/models.dart';
import 'package:tabang/core/supabase/row_mappers.dart';

void main() {
  group('RowMappers', () {
    test('appUserFromRow reads a full profiles row', () {
      final row = <String, dynamic>{
        'id': '11111111-1111-1111-1111-111111111111',
        'first_name': 'Juan',
        'middle_name': null,
        'last_name': 'Dela Cruz',
        'alias': 'JuanDC',
        'email': 'juan.delacruz@tabang.app',
        'phone': '+63 912 345 6789',
        'barangay': 'Zone 1',
        'role': 'donor',
        'photo_path': null,
        'created_at': '2025-01-01T00:00:00Z',
        'blood_type': 'O_POS',
        'birth_date': '2004-03-12',
        'weight_kg': 68,
        'status': 'verified',
        'warning_count': 0,
        'suspension_reason': null,
        'last_donation_date': '2025-06-01',
        'last_donation_component': 'PACKED_RBC',
        'total_donations': 4,
        'is_available': true,
        'last_active_at': '2025-11-01T00:00:00Z',
        'blood_card_verified': true,
        'share_barangay': true,
        'notify_requests': true,
        'notify_chat': true,
        'notify_news': true,
        'onboarding_completed': true,
        'allowed_components': ['PACKED_RBC', 'PLASMA'],
      };

      final u = RowMappers.appUserFromRow(row);

      expect(u.bloodType, BloodType.oPos);
      expect(u.status, AccountStatus.verified);
      expect(u.lastDonationComponent, BloodComponent.packedRbc);
      expect(u.allowedComponents, [
        BloodComponent.packedRbc,
        BloodComponent.plasma,
      ]);
    });

    test('appUserFromRow keeps middle_name null when absent', () {
      final row = <String, dynamic>{
        'id': 'x',
        'first_name': 'A',
        'middle_name': null,
        'last_name': 'B',
        'alias': 'a',
        'email': 'a@b.c',
        'phone': '',
        'barangay': 'Zone 1',
        'role': 'user',
        'created_at': '2025-01-01T00:00:00Z',
        'status': 'unverified',
        'warning_count': 0,
        'total_donations': 0,
        'is_available': true,
        'blood_card_verified': false,
        'share_barangay': true,
        'notify_requests': true,
        'notify_chat': true,
        'notify_news': true,
        'onboarding_completed': false,
      };
      final u = RowMappers.appUserFromRow(row);
      expect(u.middleName, isNull);
      expect(u.fullName, 'A B');
    });

    test('appUserToInsert never sends role, status or full_name', () {
      final user = AppUser(
        id: 'x',
        firstName: 'A',
        lastName: 'B',
        alias: 'a',
        email: 'a@b.c',
        phone: '',
        barangay: 'Zone 1',
        role: UserRole.admin,
        registeredOn: DateTime(2025),
        status: AccountStatus.verified,
        bloodCardVerified: true,
      );
      final payload = RowMappers.appUserToInsert(user);
      expect(payload.containsKey('role'), isFalse);
      expect(payload.containsKey('status'), isFalse);
      expect(payload.containsKey('full_name'), isFalse);
    });

    test('appUserToSelfUpdate sends supported RPC argument names', () {
      final user = AppUser(
        id: 'user-1',
        firstName: 'Ana',
        middleName: 'M',
        lastName: 'Santos',
        alias: 'AnaS',
        email: 'ana@example.test',
        phone: '09123456789',
        barangay: 'Zone 2',
        role: UserRole.donor,
        registeredOn: DateTime(2025),
        bloodType: BloodType.oPos,
        weightKg: 56,
        photoAsset: 'assets/images/avatars/avatar_001.png',
      );

      final payload = RowMappers.appUserToSelfUpdate(user);
      expect(payload['p_first_name'], 'Ana');
      expect(payload['p_alias'], 'AnaS');
      expect(payload['p_barangay'], 'Zone 2');
      expect(payload['p_blood_type'], 'O_POS');
      expect(payload['p_weight_kg'], 56);
      expect(
        payload['p_photo_path'],
        'assets/images/avatars/avatar_001.png',
      );
      expect(payload.containsKey('first_name'), isFalse);
    });

    test('public chat directory row includes the selected avatar path', () {
      final contact = RowMappers.chatContactFromPublicDirectoryRow({
        'user_id': 'user-123',
        'alias': 'Donor 123',
        'role': 'donor',
        'barangay': 'Zone 1',
        'photo_path': 'user-123/avatar.png',
      });

      expect(contact.alias, 'Donor 123');
      expect(contact.photoAsset, 'user-123/avatar.png');
    });

    test('public donor display_name carries an opted-in username', () {
      final donor = RowMappers.donorFromPublicDirectoryRow({
        'user_id': '11111111-1111-1111-1111-111111111111',
        'display_name': 'chosen.username',
        'blood_type': 'O_POS',
        'barangay': 'Zone 1',
        'photo_path': null,
      });

      expect(donor.mapHandle, 'chosen.username');
    });
    test('public donor row carries only eligible map data', () {
      final donor = RowMappers.donorFromPublicDirectoryRow({
        'user_id': '11111111-1111-1111-1111-111111111111',
        'blood_type': 'O_POS',
        'barangay': null,
        'photo_path': 'user-123/avatar.png',
      });

      expect(donor.photoAsset, 'user-123/avatar.png');
      expect(donor.directoryIsEligible, isTrue);
      expect(donor.mapHandle, 'user#111111111111');
      expect(donor.bloodType, BloodType.oPos);
      expect(donor.shareBarangay, isFalse);
      expect(donor.barangay, isEmpty);
      expect(donor.totalDonations, 0);
      expect(donor.donationHistoryAvailable, isFalse);
      expect(donor.lastDonationDate, isNull);
      expect(donor.directoryEligibilityBlocker, isNull);
      expect(donor.directoryEligibleFrom, isNull);
    });

    test('staff donor row keeps internal eligibility and history', () {
      final donor = RowMappers.donorFromInternalDirectoryRow({
        'user_id': '11111111-1111-1111-1111-111111111111',
        'public_handle': 'user#ABCDEF123456',
        'blood_type': 'O_POS',
        'barangay': 'Zone 1',
        'account_status': 'verified',
        'blood_card_verified': true,
        'is_available': true,
        'last_donation_date': '2025-06-01',
        'last_donation_component': 'PACKED_RBC',
        'total_donations': 4,
        'last_active_at': '2025-11-01T00:00:00Z',
        'is_eligible': false,
        'eligibility_blocker': 'underweight',
        'eligible_from': null,
        'days_remaining': 0,
      });

      expect(donor.directoryIsEligible, isFalse);
      expect(donor.directoryEligibilityBlocker, 'underweight');
      expect(donor.totalDonations, 4);
      expect(donor.lastDonationDate, DateTime(2025, 6, 1));
      expect(donor.donationHistoryAvailable, isTrue);
    });

    test('bloodUnitFromRow handles a reserved bag', () {
      final row = <String, dynamic>{
        'barcode': 'RBC-9014-AB-',
        'blood_type': 'AB_NEG',
        'component': 'PACKED_RBC',
        'storage_bay': 'Bay 03',
        'status': 'reserved',
        'collected_on': '2025-10-01',
        'expires_on': '2025-11-12T00:00:00Z',
        'reserved_by': 'USR-009',
        'reservation_note': 'Held',
        'reserved_at': '2025-11-01T00:00:00Z',
      };
      final u = RowMappers.bloodUnitFromRow(row);
      expect(u.bloodType, BloodType.abNeg);
      expect(u.component, BloodComponent.packedRbc);
      expect(u.status, UnitStatus.reserved);
      expect(u.reservedBy, 'USR-009');
    });

    test('requestDocumentFromRow keeps its row id and private storage path', () {
      final document = RowMappers.requestDocumentFromRow({
        'id': 'document-1',
        'kind': 'doctors_form',
        'file_name': 'doctor-request.pdf',
        'preview_asset': null,
        'storage_path':
            '11111111-1111-4111-8111-111111111111/'
            '22222222-2222-4222-8222-222222222222/doctor-request.pdf',
        'size_bytes': 2048,
      });

      expect(document.id, 'document-1');
      expect(document.kind, RequestDocuments.doctorsForm);
      expect(document.fileName, 'doctor-request.pdf');
      expect(document.storagePath, contains('/doctor-request.pdf'));
      expect(document.hasPreview, isTrue);
    });

    test('bloodRequestFromRow reads request columns', () {
      final row = <String, dynamic>{
        'id': 'REQ-001',
        'requester_id': '11111111-1111-4111-8111-111111111111',
        'patient_alias': 'Patient 209',
        'blood_type': 'O_NEG',
        'component': 'PACKED_RBC',
        'units_needed': 3,
        'hospital': 'Digos Provincial Hospital',
        'barangay': 'Zone 2',
        'urgency': 'critical',
        'created_at': '2025-11-01T00:00:00Z',
        'status': 'open',
        'units_fulfilled': 0,
        'source': 'donor_network',
        'note': 'x',
        'scheduled_for': null,
        'post_to_donor_network': true,
        'review_note': null,
        'reviewed_by': null,
      };
      final r = RowMappers.bloodRequestFromRow(row);
      expect(r.requesterId, '11111111-1111-4111-8111-111111111111');
      expect(r.requesterId, isNot(r.patientAlias));
      expect(r.bloodType, BloodType.oNeg);
      expect(r.component, BloodComponent.packedRbc);
      expect(r.urgency, RequestUrgency.critical);
      expect(r.status, RequestStatus.open);
      expect(r.source, RequestSource.donorNetwork);
    });

    test('bloodRequestFromPublicRow leaves requesterId empty', () {
      final row = <String, dynamic>{
        'id': 'REQ-001',
        'patient_alias': 'Patient 209',
        'blood_type': 'O_NEG',
        'component': 'PACKED_RBC',
        'units_needed': 3,
        'hospital': 'Digos Provincial Hospital',
        'barangay': 'Zone 2',
        'urgency': 'critical',
        'created_at': '2025-11-01T00:00:00Z',
        'status': 'open',
        'units_fulfilled': 0,
        'source': 'donor_network',
        'post_to_donor_network': true,
      };
      final r = RowMappers.bloodRequestFromPublicRow(row);
      expect(r.requesterId, isEmpty);
    });

    test('chatThreadFromRows assembles a direct thread', () {
      final threadRow = <String, dynamic>{
        'id': 'ROOM-101',
        'kind': 'direct',
        'group_name': null,
        'identity_revealed': false,
        'identity_reveal_requested_by': null,
        'is_muted': false,
      };
      final members = <Map<String, dynamic>>[
        {
          'user_id': 'a',
          'alias_snapshot': 'A',
          'last_read_at': '2025-11-01T00:00:00Z',
        },
        {'user_id': 'b', 'alias_snapshot': 'B', 'last_read_at': null},
      ];
      final messages = <Map<String, dynamic>>[
        {
          'id': 'MSG-1',
          'sender_id': 'a',
          'sender_alias_snapshot': 'A',
          'text': 'hi',
          'sent_at': '2025-11-01T00:00:00Z',
          'flag': 'clean',
          'flag_reason': null,
          'sent_as_chapter': false,
        },
      ];
      final t = RowMappers.chatThreadFromRows(
        threadRow: threadRow,
        members: members,
        messages: messages,
      );
      expect(t.isGroup, isFalse);
      expect(t.participantAId, 'a');
      expect(t.participantBId, 'b');
      expect(t.messages.single.text, 'hi');
      expect(t.unreadCountFor('b'), 1);
    });

    test('chatThreadFromRows assembles a group thread', () {
      final threadRow = <String, dynamic>{
        'id': 'STAFF-ROOM',
        'kind': 'group',
        'group_name': 'Staff room',
        'identity_revealed': false,
        'is_muted': false,
      };
      final members = <Map<String, dynamic>>[
        {'user_id': 's1', 'alias_snapshot': 'Marco', 'last_read_at': null},
        {'user_id': 's2', 'alias_snapshot': 'Admin', 'last_read_at': null},
        {'user_id': 's3', 'alias_snapshot': 'Other', 'last_read_at': null},
      ];
      final t = RowMappers.chatThreadFromRows(
        threadRow: threadRow,
        members: members,
        messages: const [],
      );
      expect(t.isGroup, isTrue);
      expect(t.groupName, 'Staff room');
      expect(t.memberIds.length, 3);
    });

    test('new group members do not inherit older messages as unread', () {
      final thread = RowMappers.chatThreadFromRows(
        threadRow: {
          'id': 'STAFF-ROOM',
          'kind': 'group',
          'group_name': 'Staff & Admin',
          'identity_revealed': false,
          'is_muted': false,
        },
        members: [
          {
            'user_id': 'staff-1',
            'alias_snapshot': 'Staff 1',
            'last_read_at': null,
            'joined_at': '2025-11-02T00:00:00Z',
          },
          {
            'user_id': 'staff-2',
            'alias_snapshot': 'Staff 2',
            'last_read_at': null,
            'joined_at': '2025-11-01T00:00:00Z',
          },
        ],
        messages: [
          {
            'id': 'MSG-OLD',
            'sender_id': 'staff-2',
            'sender_alias_snapshot': 'Staff 2',
            'text': 'Earlier room history',
            'sent_at': '2025-11-01T12:00:00Z',
            'flag': 'clean',
            'flag_reason': null,
            'sent_as_chapter': false,
          },
          {
            'id': 'MSG-AT-JOIN',
            'sender_id': 'staff-2',
            'sender_alias_snapshot': 'Staff 2',
            'text': 'First message at join time',
            'sent_at': '2025-11-02T00:00:00Z',
            'flag': 'clean',
            'flag_reason': null,
            'sent_as_chapter': false,
          },
          {
            'id': 'MSG-NEW',
            'sender_id': 'staff-2',
            'sender_alias_snapshot': 'Staff 2',
            'text': 'New room message',
            'sent_at': '2025-11-03T12:00:00Z',
            'flag': 'clean',
            'flag_reason': null,
            'sent_as_chapter': false,
          },
        ],
      );

      expect(thread.unreadCountFor('staff-1'), 2);
      expect(thread.unreadCountFor('staff-2'), 0);
    });

    test('donorApplicationFromRow maps the staff review form', () {
      final application = RowMappers.donorApplicationFromRow({
        'id': 'application-1',
        'user_id': 'donor-1',
        'submitted_at': '2026-12-23T08:00:00Z',
        'status': 'documents_requested',
        'has_existing_card': true,
        'card_number': 'PRC-100',
        'preferred_visit': '2026-12-28',
        'note': 'Available in the morning.',
        'requested_documents': ['Valid government ID'],
        'staff_note': 'Please bring the donor card.',
      });

      expect(application.status, DonorApplicationStatus.documentsRequested);
      expect(application.cardNumber, 'PRC-100');
      expect(application.requestedDocuments, ['Valid government ID']);
      expect(application.staffNote, 'Please bring the donor card.');
    });

    test('accountWarningFromRow maps the active warning history', () {
      final warning = RowMappers.accountWarningFromRow({
        'id': 'warning-1',
        'user_id': 'donor-1',
        'level': 2,
        'message': 'Please follow the community rules.',
        'issued_by': 'staff-1',
        'issued_by_alias_snapshot': 'Staff',
        'issued_at': '2026-12-23T08:00:00Z',
        'acknowledged_at': null,
      });

      expect(warning.level, 2);
      expect(warning.issuedByAlias, 'Staff');
      expect(warning.isUnacknowledged, isTrue);
    });

    test('activityEventFromRow maps a subject account action', () {
      final event = RowMappers.activityEventFromRow({
        'id': 'event-1',
        'legacy_id': null,
        'kind': 'warning',
        'actor_id': 'staff-1',
        'actor_alias_snapshot': 'Staff',
        'subject_id': 'donor-1',
        'subject_alias_snapshot': 'Donor',
        'summary': 'Issued warning 1 to Donor',
        'created_at': '2026-12-23T08:00:00Z',
      });

      expect(event.kind, ActivityKind.warning);
      expect(event.subjectId, 'donor-1');
      expect(event.summary, 'Issued warning 1 to Donor');
    });

    test('userReportFromRow maps a community moderation report', () {
      final report = RowMappers.userReportFromRow({
        'id': 'report-1',
        'reporter_id': 'reporter-1',
        'reported_user_id': 'reported-1',
        'reporter_alias_snapshot': 'Reporter',
        'reported_alias_snapshot': 'Reported',
        'reason': 'Harassment',
        'details': 'Repeated unwanted messages.',
        'thread_id': 'thread-1',
        'status': 'open',
        'created_at': '2026-12-24T09:30:00Z',
      });

      expect(report.reporterAlias, 'Reporter');
      expect(report.reportedUserId, 'reported-1');
      expect(report.status, ReportStatus.open);
      expect(report.details, 'Repeated unwanted messages.');
    });

    test('removedUnitRecordFromRow maps the private inventory ledger', () {
      final record = RowMappers.removedUnitRecordFromRow({
        'barcode': 'RBC-001',
        'unit_snapshot': {
          'barcode': 'RBC-001',
          'blood_type': 'O_POS',
          'component': 'PACKED_RBC',
          'storage_bay': 'Fridge A',
          'status': 'available',
          'collected_on': '2026-12-24',
          'expires_on': '2027-02-04T00:00:00Z',
          'reserved_by': null,
          'reservation_note': null,
          'reserved_at': null,
        },
        'removed_by': 'staff-1',
        'removed_at': '2026-12-24T09:30:00Z',
        'restored_at': null,
      });

      expect(record.unit.barcode, 'RBC-001');
      expect(record.removedById, 'staff-1');
      expect(record.restored, isFalse);
    });

    test('projectFeedbackFromRow maps the separate admin report queue', () {
      final feedback = RowMappers.projectFeedbackFromRow({
        'id': 'feedback-1',
        'reporter_id': 'reporter-1',
        'reporter_alias_snapshot': 'Donor #12',
        'category': 'System issue',
        'message': 'The request form does not submit.',
        'status': 'reviewing',
        'admin_note': 'Reproduced on web.',
        'created_at': '2026-12-24T09:30:00Z',
        'reviewed_at': '2026-12-24T10:00:00Z',
      });

      expect(feedback.reporterAlias, 'Donor #12');
      expect(feedback.status, ProjectFeedbackStatus.reviewing);
      expect(feedback.adminNote, 'Reproduced on web.');
      expect(feedback.message, contains('request form'));
    });
  });
}
