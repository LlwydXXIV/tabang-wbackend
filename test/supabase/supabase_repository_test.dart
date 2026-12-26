import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show GoTrueClient, User;
import 'package:tabang/core/models.dart';
import 'package:tabang/core/supabase/supabase_repository.dart';

class FakeRpcExecutor implements RpcExecutor {
  final List<({String fn, Map<String, dynamic>? params})> calls = [];
  Object? response;
  Object? error;
  Object? Function(String fn, Map<String, dynamic>? params)? responseFor;
  @override
  Future<dynamic> call(String fn, {Map<String, dynamic>? params}) async {
    calls.add((fn: fn, params: params));
    if (error != null) throw error!;
    return responseFor?.call(fn, params) ?? response;
  }
}

class FakeRequestDocumentStorage implements RequestDocumentStorage {
  final List<({String path, List<int> bytes, String contentType})> uploads = [];
  final List<String> removed = [];
  Object? uploadError;

  @override
  Future<void> uploadBinary(
    String path,
    List<int> bytes, {
    required String contentType,
  }) async {
    if (uploadError != null) throw uploadError!;
    uploads.add((path: path, bytes: bytes, contentType: contentType));
  }

  @override
  Future<void> remove(List<String> paths) async => removed.addAll(paths);
}

class FakePostgrestReader implements PostgrestReader {
  final Map<String, List<Map<String, dynamic>>> tables = {};
  Future<void> Function(String table)? beforeSelect;
  final List<
    ({
      String table,
      Map<String, dynamic>? eq,
      Map<String, List<Object?>>? inFilter,
      String? orderBy,
      bool ascending,
      int? limit,
    })
  >
  calls = [];

  @override
  Future<List<Map<String, dynamic>>> select(
    String table, {
    Map<String, dynamic>? eq,
    Map<String, List<Object?>>? inFilter,
    String? orderBy,
    bool ascending = false,
    int? limit,
  }) async {
    calls.add((
      table: table,
      eq: eq,
      inFilter: inFilter,
      orderBy: orderBy,
      ascending: ascending,
      limit: limit,
    ));
    await beforeSelect?.call(table);
    var rows = tables[table] ?? const <Map<String, dynamic>>[];
    if (eq != null) {
      rows = rows.where((r) {
        for (final e in eq.entries) {
          if (r[e.key] != e.value) return false;
        }
        return true;
      }).toList();
    }
    if (inFilter != null) {
      rows = rows.where((row) {
        for (final entry in inFilter.entries) {
          if (!entry.value.contains(row[entry.key])) return false;
        }
        return true;
      }).toList();
    }
    if (limit != null && rows.length > limit) {
      rows = rows.take(limit).toList();
    }
    return rows;
  }
}

class _StubAuth extends Fake implements GoTrueClient {
  _StubAuth({this.activeUser});

  User? activeUser;

  @override
  User? get currentUser => activeUser;
}

User _authUser(String id) => User(
  id: id,
  appMetadata: const {},
  userMetadata: const {},
  aud: 'authenticated',
  createdAt: '2025-01-01T00:00:00Z',
);

Map<String, dynamic> _requestRow({
  required String id,
  required String requesterId,
}) => {
  'id': id,
  'requester_id': requesterId,
  'patient_alias': 'Maria Santos',
  'blood_type': 'O_NEG',
  'component': 'PACKED_RBC',
  'units_needed': 1,
  'hospital': 'Digos Provincial Hospital',
  'barangay': 'Zone 2',
  'urgency': 'critical',
  'created_at': '2025-11-01T00:00:00Z',
  'status': 'pending_review',
  'units_fulfilled': 0,
  'source': 'donor_network',
  'note': null,
  'scheduled_for': null,
  'post_to_donor_network': true,
  'review_note': null,
  'reviewed_by': null,
};

void main() {
  group('RequestDocument — storagePath field', () {
    test('accepts a storagePath and keeps it', () {
      const doc = RequestDocument(
        kind: RequestDocuments.doctorsForm,
        fileName: 'x.pdf',
        storagePath: 'uid/REQ-001/doctors_form/abc.pdf',
      );
      expect(doc.storagePath, 'uid/REQ-001/doctors_form/abc.pdf');
    });
  });

  group('SupabaseRepository — RPC wrappers', () {
    late FakeRpcExecutor rpc;
    late SupabaseRepository repo;
    setUp(() {
      rpc = FakeRpcExecutor();
      repo = SupabaseRepository(auth: _StubAuth(), rpc: rpc);
    });

    test('addBloodUnit maps the returned server-created row', () async {
      rpc.response = {
        'barcode': 'RBC-AB12CD34-O_POS',
        'blood_type': 'O_POS',
        'component': 'PACKED_RBC',
        'storage_bay': 'Fridge A · Shelf 2',
        'status': 'available',
        'collected_on': '2026-12-24',
        'expires_on': '2027-02-04T00:00:00Z',
        'reserved_by': null,
        'reservation_note': null,
        'reserved_at': null,
      };

      final unit = await repo.addBloodUnit(
        bloodType: BloodType.oPos,
        component: BloodComponent.packedRbc,
        storageBay: ' Fridge A · Shelf 2 ',
        collectedOn: DateTime(2026, 12, 24),
      );

      expect(unit.barcode, 'RBC-AB12CD34-O_POS');
      expect(unit.bloodType, BloodType.oPos);
      expect(unit.status, UnitStatus.available);
      expect(rpc.calls.single.fn, 'add_blood_unit');
      expect(rpc.calls.single.params, {
        'p_blood_type': 'O_POS',
        'p_component': 'PACKED_RBC',
        'p_storage_bay': 'Fridge A · Shelf 2',
        'p_collected_on': '2026-12-24',
        'p_barcode': null,
      });
    });

    test('inventory status, removal and restoration use protected RPCs', () async {
      rpc.response = true;

      expect(
        await repo.setBloodUnitStatus('RBC-001', UnitStatus.quarantined),
        isTrue,
      );
      expect(rpc.calls.last.fn, 'set_blood_unit_status');
      expect(rpc.calls.last.params, {
        'p_barcode': 'RBC-001',
        'p_status': 'quarantined',
      });

      expect(await repo.removeBloodUnit('RBC-001'), isTrue);
      expect(rpc.calls.last.fn, 'remove_blood_unit');
      expect(rpc.calls.last.params, {'p_barcode': 'RBC-001'});

      expect(
        await repo.restoreRemovedBloodUnit(
          'RBC-001',
          newBarcode: 'RBC-002',
        ),
        isTrue,
      );
      expect(rpc.calls.last.fn, 'restore_removed_blood_unit');
      expect(rpc.calls.last.params, {
        'p_barcode': 'RBC-001',
        'p_new_barcode': 'RBC-002',
      });
    });

    test('verifyRequest sends verify_request', () async {
      rpc.response = true;
      await repo.verifyRequest('REQ-001', actorId: 'USR-010');
      expect(rpc.calls.single.fn, 'verify_request');
    });

    test('submitProjectFeedback calls the private report RPC', () async {
      rpc.response = 'feedback-1';
      final id = await repo.submitProjectFeedback(
        category: 'System issue',
        message: 'The form fails to submit.',
      );
      expect(id, 'feedback-1');
      expect(rpc.calls.single.fn, 'submit_project_feedback');
      expect(rpc.calls.single.params, {
        'p_category': 'System issue',
        'p_message': 'The form fails to submit.',
      });
    });

    test('submitUserReport calls the protected report RPC', () async {
      rpc.response = 'report-1';
      final id = await repo.submitUserReport(
        reportedUserId: '22222222-2222-4222-8222-222222222222',
        reason: 'Harassment or bullying',
        details: 'A report detail.',
        threadId: '11111111-1111-4111-8111-111111111111',
      );

      expect(id, 'report-1');
      expect(rpc.calls.single.fn, 'submit_user_report');
      expect(rpc.calls.single.params, {
        'p_reported_user_id': '22222222-2222-4222-8222-222222222222',
        'p_reason': 'Harassment or bullying',
        'p_details': 'A report detail.',
        'p_thread_id': '11111111-1111-4111-8111-111111111111',
      });
    });

    test('updateProjectFeedback uses the admin status RPC', () async {
      rpc.response = true;
      final changed = await repo.updateProjectFeedback(
        feedbackId: 'feedback-1',
        status: ProjectFeedbackStatus.resolved,
        adminNote: 'Fixed in the latest release.',
      );
      expect(changed, isTrue);
      expect(rpc.calls.single.fn, 'update_project_feedback');
      expect(rpc.calls.single.params, {
        'p_feedback_id': 'feedback-1',
        'p_status': 'resolved',
        'p_admin_note': 'Fixed in the latest release.',
      });
    });

    test('decideDonorApplication uses the staff decision RPC', () async {
      rpc.response = true;
      final changed = await repo.decideDonorApplication(
        applicationId: 'application-1',
        status: DonorApplicationStatus.documentsRequested,
        note: 'Please bring the donor card.',
        requestedDocuments: const ['Valid government ID'],
      );

      expect(changed, isTrue);
      expect(rpc.calls.single.fn, 'decide_donor_application');
      expect(rpc.calls.single.params, {
        'p_application_id': 'application-1',
        'p_status': 'documents_requested',
        'p_note': 'Please bring the donor card.',
        'p_requested_documents': ['Valid government ID'],
      });
    });

    test('staff donor controls use guarded Supabase RPCs', () async {
      rpc.response = true;

      expect(
        await repo.setDonorComponentsLive(
          userId: 'donor-1',
          components: const [
            BloodComponent.packedRbc,
            BloodComponent.plasma,
          ],
        ),
        isTrue,
      );
      expect(rpc.calls.last.fn, 'set_donor_components');
      expect(rpc.calls.last.params, {
        'p_user_id': 'donor-1',
        'p_components': ['PACKED_RBC', 'PLASMA'],
      });

      expect(
        await repo.updateDonationWindowLive(
          userId: 'donor-1',
          lastDonationDate: DateTime(2026, 12, 20),
          component: BloodComponent.platelets,
        ),
        isTrue,
      );
      expect(rpc.calls.last.fn, 'update_donation_window');
      expect(rpc.calls.last.params, {
        'p_user_id': 'donor-1',
        'p_last_donation_date': '2026-12-20',
        'p_component': 'PLATELETS',
      });

      expect(
        await repo.recordDonationLive(
          userId: 'donor-1',
          component: BloodComponent.wholeBlood,
        ),
        isTrue,
      );
      expect(rpc.calls.last.fn, 'record_donation');
      expect(rpc.calls.last.params, {
        'p_donor_id': 'donor-1',
        'p_component': 'WHOLE_BLOOD',
        'p_notes': null,
      });
    });

    test('getOrCreateChatThread calls the secure thread RPC', () async {
      const threadId = '11111111-1111-4111-8111-111111111111';
      rpc.response = threadId;

      final result = await repo.getOrCreateChatThread(
        otherUserId: '22222222-2222-4222-8222-222222222222',
        firstMessage: 'Hello',
      );

      expect(result, threadId);
      expect(rpc.calls.single.fn, 'get_or_create_thread');
      expect(rpc.calls.single.params, {
        'p_other_user_id': '22222222-2222-4222-8222-222222222222',
        'p_first_message': 'Hello',
      });
    });

    test('sendChatMessage calls the secure send RPC', () async {
      const messageId = '33333333-3333-4333-8333-333333333333';
      rpc.response = messageId;

      final result = await repo.sendChatMessage(
        threadId: '11111111-1111-4111-8111-111111111111',
        text: 'Hello from TABANG',
        asChapter: true,
      );

      expect(result, messageId);
      expect(rpc.calls.single.fn, 'send_message');
      expect(rpc.calls.single.params, {
        'p_thread_id': '11111111-1111-4111-8111-111111111111',
        'p_text': 'Hello from TABANG',
        'p_as_chapter': true,
      });
    });

    test('driveInterestSummary reads aggregate interest state', () async {
      rpc.response = [
        {
          'drive_id': '11111111-1111-4111-8111-111111111111',
          'interested_count': 3,
          'is_interested': true,
        },
      ];

      final rows = await repo.driveInterestSummary();

      expect(rpc.calls.single.fn, 'drive_interest_summary');
      expect(rows.single['interested_count'], 3);
      expect(rows.single['is_interested'], isTrue);
    });

    test(
      'toggleDriveInterestLive calls the authenticated toggle RPC',
      () async {
        rpc.response = true;

        final joined = await repo.toggleDriveInterestLive(
          '11111111-1111-4111-8111-111111111111',
        );

        expect(joined, isTrue);
        expect(rpc.calls.single.fn, 'toggle_drive_interest');
        expect(rpc.calls.single.params, {
          'p_drive_id': '11111111-1111-4111-8111-111111111111',
        });
      },
    );

    test('compatibleAvailableUnitCount calls the stock-count RPC', () async {
      rpc.response = 4;

      final count = await repo.compatibleAvailableUnitCount(
        recipientType: BloodType.oNeg,
        component: BloodComponent.packedRbc,
      );

      expect(count, 4);
      expect(rpc.calls.single.fn, 'get_request_stock_count');
      expect(rpc.calls.single.params, {
        'p_blood_type': 'O_NEG',
        'p_component': 'PACKED_RBC',
      });
    });

    test(
      'submitBloodRequest uploads documents then calls submit_request',
      () async {
        const requesterId = '11111111-1111-4111-8111-111111111111';
        final storage = FakeRequestDocumentStorage();
        repo = SupabaseRepository(
          auth: _StubAuth(activeUser: _authUser(requesterId)),
          rpc: rpc,
          requestDocumentStorage: storage,
        );
        rpc.responseFor = (fn, params) => fn == 'submit_request'
            ? _requestRow(
                id: params!['p_request_id'] as String,
                requesterId: requesterId,
              )
            : null;

        final uploaded = await repo.submitBloodRequest(
          patientAlias: 'Patient',
          bloodType: BloodType.oNeg,
          component: BloodComponent.packedRbc,
          unitsNeeded: 1,
          hospital: 'Digos Provincial Hospital',
          barangay: 'Zone 2',
          urgency: RequestUrgency.urgent,
          documents: [
            RequestDocument(
              kind: RequestDocuments.doctorsForm,
              fileName: 'doctor.pdf',
              bytes: Uint8List.fromList([1, 2, 3]),
            ),
            RequestDocument(
              kind: RequestDocuments.transfusionSlip,
              fileName: 'slip.jpg',
              bytes: Uint8List.fromList([4, 5]),
            ),
            RequestDocument(
              kind: RequestDocuments.patientId,
              fileName: 'patient.png',
              bytes: Uint8List.fromList([6, 7]),
            ),
          ],
          scheduledFor: DateTime.now().add(const Duration(days: 3)),
          postToDonorNetwork: true,
        );

        expect(uploaded.requesterId, requesterId);
        expect(rpc.calls.single.fn, 'submit_request');
        expect(storage.uploads, hasLength(3));
        expect(rpc.calls.single.params!.containsKey('requester_id'), isFalse);
        expect(rpc.calls.single.params!.containsKey('p_requester_id'), isFalse);
        expect(rpc.calls.single.params!.containsKey('source'), isFalse);
        expect(rpc.calls.single.params!.containsKey('p_source'), isFalse);
        expect(rpc.calls.single.params!['p_documents'], hasLength(3));
      },
    );

    test('submission requires authentication and does not call RPC', () async {
      final storage = FakeRequestDocumentStorage();
      repo = SupabaseRepository(
        auth: _StubAuth(),
        rpc: rpc,
        requestDocumentStorage: storage,
      );

      await expectLater(
        repo.submitBloodRequest(
          patientAlias: 'Patient',
          bloodType: BloodType.oNeg,
          component: BloodComponent.packedRbc,
          unitsNeeded: 1,
          hospital: 'Digos Provincial Hospital',
          barangay: 'Zone 2',
          urgency: RequestUrgency.urgent,
          documents: const [],
          scheduledFor: DateTime.now().add(const Duration(days: 3)),
          postToDonorNetwork: true,
        ),
        throwsA(isA<StateError>()),
      );
      expect(rpc.calls, isEmpty);
      expect(storage.uploads, isEmpty);
    });

    test('cancelRequest calls server without a client actor ID', () async {
      repo = SupabaseRepository(
        auth: _StubAuth(
          activeUser: _authUser('11111111-1111-4111-8111-111111111111'),
        ),
        rpc: rpc,
      );
      rpc.response = true;
      final cancelled = await repo.cancelRequest('request-uuid');

      expect(cancelled, isTrue);
      expect(rpc.calls.single.fn, 'cancel_request');
      expect(rpc.calls.single.params, {'p_request_id': 'request-uuid'});
    });

    test(
      'cancelRequest propagates authorization and transition errors',
      () async {
        repo = SupabaseRepository(
          auth: _StubAuth(
            activeUser: _authUser('11111111-1111-4111-8111-111111111111'),
          ),
          rpc: rpc,
        );
        rpc.error = StateError('cannot_cancel_request');

        await expectLater(
          repo.cancelRequest('request-uuid'),
          throwsA(isA<StateError>()),
        );
      },
    );

    test(
      'respondToRequest derives donor identity and maps the server row',
      () async {
        const donorId = '22222222-2222-4222-8222-222222222222';
        repo = SupabaseRepository(
          auth: _StubAuth(activeUser: _authUser(donorId)),
          rpc: rpc,
        );
        rpc.response = {
          'id': '33333333-3333-4333-8333-333333333333',
          'request_id': '44444444-4444-4444-8444-444444444444',
          'donor_id': donorId,
          'donor_handle_snapshot': 'Donor #2222',
          'message': 'Available tomorrow',
          'status': 'pending',
          'created_at': '2026-11-27T00:00:00Z',
        };

        final response = await repo.respondToRequest(
          requestId: '44444444-4444-4444-8444-444444444444',
          message: ' Available tomorrow ',
        );

        expect(response.donorId, donorId);
        expect(response.status, ResponseStatus.pending);
        expect(rpc.calls.single.fn, 'respond_to_request');
        expect(rpc.calls.single.params, {
          'p_request_id': '44444444-4444-4444-8444-444444444444',
          'p_message': 'Available tomorrow',
        });
      },
    );

    test(
      'respondToRequest propagates duplicate or closed request errors',
      () async {
        const donorId = '22222222-2222-4222-8222-222222222222';
        repo = SupabaseRepository(
          auth: _StubAuth(activeUser: _authUser(donorId)),
          rpc: rpc,
        );
        rpc.error = StateError('duplicate_response');

        await expectLater(
          repo.respondToRequest(requestId: 'request-uuid'),
          throwsA(isA<StateError>()),
        );
        expect(rpc.calls.single.params!.containsKey('p_donor_id'), isFalse);
      },
    );

    test(
      'drive RPC responses map by database UUID and omit actor IDs',
      () async {
        const driveId = '11111111-1111-4111-8111-111111111111';
        rpc.response = {
          'id': driveId,
          'legacy_id': 'DRV-LEGACY',
          'title': 'Ruparan Drive',
          'venue': 'Covered Court',
          'barangay': 'Ruparan',
          'starts_at': '2026-12-01T01:00:00Z',
          'ends_at': '2026-12-01T07:00:00Z',
          'expected_donors': 50,
          'is_open_for_registration': true,
          'photo_path': null,
          'lat': 6.8,
          'lng': 125.35,
          'approval': 'pending',
          'proposed_by': 'staff-uuid',
          'reviewed_by': null,
          'review_note': null,
        };

        final drive = await repo.proposeBloodDrive(
          title: 'Ruparan Drive',
          venue: 'Covered Court',
          barangay: 'Ruparan',
          startsAt: DateTime.utc(2026, 12, 1, 1),
          endsAt: DateTime.utc(2026, 12, 1, 7),
          expectedDonors: 50,
          lat: 6.8,
          lng: 125.35,
          note: 'Bring tents',
        );

        expect(drive.id, driveId);
        expect(drive.approval, DriveApproval.pending);
        expect(drive.proposedById, 'staff-uuid');
        expect(rpc.calls.single.fn, 'propose_drive_with_description');
        expect(rpc.calls.single.params!.containsKey('actor_id'), isFalse);
        expect(
          rpc.calls.single.params!['p_starts_at'],
          '2026-12-01T01:00:00.000Z',
        );
      },
    );

    test(
      'drive decision and undo methods use their named RPC actions',
      () async {
        const driveId = '11111111-1111-4111-8111-111111111111';
        rpc.response = {
          'id': driveId,
          'legacy_id': null,
          'title': 'Ruparan Drive',
          'venue': 'Covered Court',
          'barangay': 'Ruparan',
          'starts_at': '2026-12-01T01:00:00Z',
          'ends_at': '2026-12-01T07:00:00Z',
          'expected_donors': 50,
          'is_open_for_registration': true,
          'approval': 'pending',
        };

        await repo.approveDrive(
          driveId,
          photoPath: 'blood-drive-thumbnails/$driveId/12345.jpg',
        );
        await repo.rejectDriveProposal(driveId, reason: 'Venue unavailable');
        await repo.cancelBloodDrive(driveId, reason: 'Weather warning');
        await repo.undoDriveApproval(driveId);
        await repo.undoDriveRejection(driveId);
        await repo.undoDriveCancellation(driveId);
        await repo.withdrawDriveProposal(driveId);

        expect(rpc.calls.map((call) => call.fn).toList(), [
          'approve_drive_with_thumbnail',
          'decide_drive',
          'decide_drive',
          'undo_drive',
          'undo_drive',
          'undo_drive',
          'undo_drive',
        ]);
        expect(
          rpc.calls[0].params?['p_photo_path'],
          'blood-drive-thumbnails/$driveId/12345.jpg',
        );
        expect(
          rpc.calls
              .map((call) => call.params?['p_decision'])
              .skip(1)
              .take(2)
              .toList(),
          ['reject', 'cancel'],
        );
        expect(
          rpc.calls.map((call) => call.params?['p_action']).skip(3).toList(),
          ['approval', 'rejection', 'cancellation', 'withdraw'],
        );
        expect(
          rpc.calls.every((call) => !call.params!.containsKey('actor_id')),
          isTrue,
        );
        expect(rpc.calls[1].params?['p_reason'], 'Venue unavailable');
        expect(rpc.calls[2].params?['p_reason'], 'Weather warning');
      },
    );

    test('drive RPC mapping rejects an empty response', () async {
      rpc.response = const [];
      await expectLater(
        repo.approveDrive('11111111-1111-4111-8111-111111111111'),
        throwsFormatException,
      );
    });

    test('drive RPC errors propagate to the screen handler', () async {
      rpc.error = StateError('network unavailable');
      await expectLater(
        repo.undoDriveApproval('11111111-1111-4111-8111-111111111111'),
        throwsStateError,
      );
    });

    test('rejectRequest sends reject_request', () async {
      rpc.response = true;
      await repo.rejectRequest('REQ-001', actorId: 'USR-010', reason: 'x');
      expect(rpc.calls.single.fn, 'reject_request');
    });

    test('markRequestFulfilled sends mark_request_fulfilled', () async {
      rpc.response = true;
      await repo.markRequestFulfilled('REQ-003', actorId: 'USR-010');
      expect(rpc.calls.single.fn, 'mark_request_fulfilled');
    });

    test('updateOwnProfile sends only whitelisted fields', () async {
      rpc.response = [
        {
          'id': 'USR-001',
          'first_name': 'Juan',
          'middle_name': null,
          'last_name': 'Dela Cruz',
          'alias': 'JuanDC',
          'email': 'juan.delacruz@tabang.app',
          'phone': '+63 912 345 6789',
          'barangay': 'Zone 1',
          'role': 'donor',
          'created_at': '2025-01-01T00:00:00Z',
          'status': 'verified',
          'warning_count': 0,
          'total_donations': 4,
          'is_available': true,
          'blood_card_verified': true,
          'share_barangay': true,
          'notify_requests': true,
          'notify_chat': true,
          'notify_news': true,
          'onboarding_completed': true,
        },
      ];
      final user = AppUser(
        id: 'USR-001',
        firstName: 'Juan',
        lastName: 'Dela Cruz',
        alias: 'JuanDC',
        email: 'juan.delacruz@tabang.app',
        phone: '+63 912 345 6789',
        barangay: 'Zone 1',
        role: UserRole.donor,
        registeredOn: DateTime(2025, 1, 1),
        bloodCardVerified: true,
      );
      await repo.updateOwnProfile(user);
      final p = rpc.calls.single.params!;
      expect(p.containsKey('role'), isFalse);
      expect(p.containsKey('status'), isFalse);
      expect(p.containsKey('email'), isFalse);
      expect(p['p_first_name'], 'Juan');
      expect(p['p_alias'], 'JuanDC');
      expect(p['p_barangay'], 'Zone 1');
      expect(p.containsKey('first_name'), isFalse);
    });
  });

  group('SupabaseRepository — projection reads (3b)', () {
    late FakePostgrestReader reader;
    late FakeRpcExecutor rpc;
    late SupabaseRepository repo;
    setUp(() {
      reader = FakePostgrestReader();
      rpc = FakeRpcExecutor();
      repo = SupabaseRepository(
        auth: _StubAuth(),
        rpc: rpc,
        reader: reader,
      );
    });

    test('chatDirectory uses the viewer-aware safe Supabase RPC', () async {
      rpc.response = [
        {
          'user_id': '11111111-1111-4111-8111-111111111111',
          'alias': 'user#ABCDEF123456',
          'role': 'donor',
          'barangay': 'Zone 1',
          'photo_path': '11111111-1111-4111-8111-111111111111/avatar.png',
        },
      ];

      final contacts = await repo.chatDirectory();

      expect(rpc.calls.single.fn, 'chat_directory_for_current_user');
      expect(reader.calls, isEmpty);
      expect(contacts, hasLength(1));
      expect(contacts.single.id, '11111111-1111-4111-8111-111111111111');
      expect(contacts.single.alias, 'user#ABCDEF123456');
      expect(contacts.single.role, UserRole.donor);
      expect(contacts.single.barangay, 'Zone 1');
      expect(contacts.single.photoAsset, contains('avatar.png'));
    });

    test('getAllUsers returns only non-deleted Supabase profiles', () async {
      reader.tables['profiles'] = [
        {
          'id': '11111111-1111-4111-8111-111111111111',
          'first_name': 'Juan',
          'last_name': 'Dela Cruz',
          'alias': 'Donor #001',
          'email': 'juan@example.test',
          'role': 'donor',
          'status': 'verified',
          'deleted_at': null,
        },
        {
          'id': '22222222-2222-4222-8222-222222222222',
          'first_name': 'Deleted',
          'last_name': 'Account',
          'alias': 'Old profile',
          'email': 'deleted@example.test',
          'role': 'donor',
          'status': 'verified',
          'deleted_at': '2026-01-01T00:00:00Z',
        },
      ];

      final users = await repo.getAllUsers();

      expect(reader.calls.single.table, 'profiles');
      expect(reader.calls.single.orderBy, 'first_name');
      expect(users, hasLength(1));
      expect(users.single.id, '11111111-1111-4111-8111-111111111111');
      expect(users.single.fullName, 'Juan Dela Cruz');
    });

    test('donorDirectory reads the eligible-only public projection', () async {
      reader.tables['donor_directory_public'] = [
        {'user_id': 'USR-001', 'blood_type': 'O_POS', 'barangay': 'Zone 1'},
      ];
      final list = await repo.donorDirectory();
      expect(list, hasLength(1));
      expect(list.first.id, 'USR-001');
      expect(list.first.email, isEmpty);
      expect(list.first.directoryIsEligible, isTrue);
      expect(list.first.donationHistoryAvailable, isFalse);
      expect(list.first.shareBarangay, isTrue);
      expect(reader.calls.single.table, 'donor_directory_public');
    });

    test(
      'staffDonorDirectory maps internal rows from the staff table',
      () async {
        reader.tables['donor_directory'] = [
          {
            'user_id': 'USR-001',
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
          },
        ];

        final list = await repo.staffDonorDirectory();

        expect(list.single.totalDonations, 4);
        expect(list.single.directoryEligibilityBlocker, 'underweight');
        expect(list.single.donationHistoryAvailable, isTrue);
        expect(reader.calls.single.table, 'donor_directory');
      },
    );

    test('bloodUnitsPublic reads blood_units_public', () async {
      reader.tables['blood_units_public'] = [
        {
          'barcode': 'RBC-1',
          'blood_type': 'O_NEG',
          'component': 'PACKED_RBC',
          'storage_bay': 'R-02',
          'status': 'available',
          'collected_on': '2025-10-01',
          'expires_on': '2025-11-12T00:00:00Z',
          'is_reserved': false,
          'effective_status': 'available',
          'updated_at': '2025-11-01T00:00:00Z',
        },
      ];
      final list = await repo.bloodUnitsPublic();
      expect(list.first.barcode, 'RBC-1');
    });

    test('requestDocuments preserves storagePath', () async {
      reader.tables['request_documents'] = [
        {
          'id': 'doc-1',
          'request_id': 'REQ-001',
          'kind': 'doctors_form',
          'file_name': 'x.pdf',
          'storage_path': 'uid/REQ-001/doctors_form/abc.pdf',
          'preview_asset': null,
          'mime_type': 'application/pdf',
          'size_bytes': 1024,
          'uploaded_by': 'USR-009',
          'created_at': '2025-11-01T00:00:00Z',
        },
      ];
      final docs = await repo.requestDocuments('REQ-001');
      expect(docs.first.storagePath, 'uid/REQ-001/doctors_form/abc.pdf');
    });

    test('myRequests returns [] when signed out', () async {
      final list = await repo.myRequests();
      expect(list, isEmpty);
      expect(reader.calls, isEmpty);
    });

    test(
      'getMyRequests uses the authenticated id and attaches its documents',
      () async {
        const juanId = '11111111-1111-4111-8111-111111111111';
        const mariaId = '22222222-2222-4222-8222-222222222222';
        final auth = _StubAuth(activeUser: _authUser(juanId));
        repo = SupabaseRepository(
          auth: auth,
          rpc: FakeRpcExecutor(),
          reader: reader,
        );
        reader.tables['requests'] = [
          _requestRow(
            id: '33333333-3333-4333-8333-333333333333',
            requesterId: juanId,
          ),
          _requestRow(
            id: '44444444-4444-4444-8444-444444444444',
            requesterId: mariaId,
          ),
        ];
        reader.tables['request_documents'] = [
          {
            'id': '55555555-5555-4555-8555-555555555555',
            'request_id': '33333333-3333-4333-8333-333333333333',
            'kind': 'doctors_form',
            'file_name': 'doctor.pdf',
            'storage_path': '$juanId/request/doctor.pdf',
            'preview_asset': null,
            'mime_type': 'application/pdf',
            'size_bytes': 1024,
            'uploaded_by': juanId,
            'created_at': '2025-11-01T00:00:00Z',
          },
        ];

        final requests = await repo.getMyRequests();

        expect(reader.calls.first.table, 'requests');
        expect(reader.calls.first.eq, {'requester_id': juanId});
        expect(requests.map((request) => request.requesterId), [juanId]);
        expect(requests.single.patientAlias, 'Maria Santos');
        expect(
          requests.single.documents.single.storagePath,
          '$juanId/request/doctor.pdf',
        );
      },
    );

    test('switching auth users replaces the requester-scoped result', () async {
      const juanId = '11111111-1111-4111-8111-111111111111';
      const mariaId = '22222222-2222-4222-8222-222222222222';
      final auth = _StubAuth(activeUser: _authUser(mariaId));
      repo = SupabaseRepository(
        auth: auth,
        rpc: FakeRpcExecutor(),
        reader: reader,
      );
      reader.tables['requests'] = [
        _requestRow(
          id: '33333333-3333-4333-8333-333333333333',
          requesterId: juanId,
        ),
        _requestRow(
          id: '44444444-4444-4444-8444-444444444444',
          requesterId: mariaId,
        ),
      ];

      final mariaRequests = await repo.getMyRequests();
      auth.activeUser = _authUser(juanId);
      final juanRequests = await repo.getMyRequests();

      expect(mariaRequests.map((request) => request.requesterId), [mariaId]);
      expect(juanRequests.map((request) => request.requesterId), [juanId]);
      expect(
        reader.calls
            .where((call) => call.table == 'requests')
            .map((call) => call.eq),
        [
          {'requester_id': mariaId},
          {'requester_id': juanId},
        ],
      );
    });

    test(
      'a request load for a previous auth id returns no private rows',
      () async {
        const juanId = '11111111-1111-4111-8111-111111111111';
        const mariaId = '22222222-2222-4222-8222-222222222222';
        final auth = _StubAuth(activeUser: _authUser(juanId));
        repo = SupabaseRepository(
          auth: auth,
          rpc: FakeRpcExecutor(),
          reader: reader,
        );
        auth.activeUser = _authUser(mariaId);

        final requests = await repo.getMyRequests(authenticatedUserId: juanId);

        expect(requests, isEmpty);
        expect(reader.calls, isEmpty);
      },
    );

    test(
      'an account switch during the private read drops the old result',
      () async {
        const juanId = '11111111-1111-4111-8111-111111111111';
        const mariaId = '22222222-2222-4222-8222-222222222222';
        final auth = _StubAuth(activeUser: _authUser(juanId));
        repo = SupabaseRepository(
          auth: auth,
          rpc: FakeRpcExecutor(),
          reader: reader,
        );
        reader.tables['requests'] = [
          _requestRow(
            id: '33333333-3333-4333-8333-333333333333',
            requesterId: juanId,
          ),
        ];
        final started = Completer<void>();
        final resumeRead = Completer<void>();
        reader.beforeSelect = (table) async {
          if (table == 'requests') {
            started.complete();
            await resumeRead.future;
          }
        };

        final pendingLoad = repo.getMyRequests(authenticatedUserId: juanId);
        await started.future;
        auth.activeUser = _authUser(mariaId);
        resumeRead.complete();

        expect(await pendingLoad, isEmpty);
        expect(reader.calls, hasLength(1));
        expect(reader.calls.single.table, 'requests');
      },
    );
  });

  group('SupabaseRepository — live staff dashboard reads', () {
    late FakePostgrestReader reader;
    late SupabaseRepository repo;
    setUp(() {
      reader = FakePostgrestReader();
      repo = SupabaseRepository(
        auth: _StubAuth(),
        rpc: FakeRpcExecutor(),
        reader: reader,
      );
    });

    test('donorApplicationsForStaff reads the staff application queue', () async {
      reader.tables['donor_applications'] = [
        {
          'id': 'application-1',
          'user_id': 'donor-1',
          'submitted_at': '2026-12-23T08:00:00Z',
          'status': 'pending',
          'has_existing_card': true,
          'card_number': 'PRC-100',
          'preferred_visit': '2026-12-28',
          'note': 'Available in the morning.',
          'requested_documents': [],
          'staff_note': null,
        },
      ];

      final staffRepo = SupabaseRepository(
        auth: _StubAuth(activeUser: _authUser('staff-1')),
        rpc: FakeRpcExecutor(),
        reader: reader,
      );
      final applications = await staffRepo.donorApplicationsForStaff();

      expect(applications, hasLength(1));
      expect(applications.single.id, 'application-1');
      expect(applications.single.status, DonorApplicationStatus.pending);
      expect(reader.calls.single.table, 'donor_applications');
      expect(reader.calls.single.orderBy, 'submitted_at');
    });

    test('accountWarningsFor returns active warnings only', () async {
      reader.tables['account_warnings'] = [
        {
          'id': 'warning-1',
          'user_id': 'donor-1',
          'level': 1,
          'message': 'Please follow the community rules.',
          'issued_by': 'staff-1',
          'issued_by_alias_snapshot': 'Staff',
          'issued_at': '2026-12-23T08:00:00Z',
          'acknowledged_at': null,
          'revoked_at': null,
        },
        {
          'id': 'warning-2',
          'user_id': 'donor-1',
          'level': 1,
          'message': 'An older warning.',
          'issued_by': 'staff-1',
          'issued_by_alias_snapshot': 'Staff',
          'issued_at': '2026-12-20T08:00:00Z',
          'acknowledged_at': null,
          'revoked_at': '2026-12-21T08:00:00Z',
        },
      ];

      final warnings = await repo.accountWarningsFor('donor-1');

      expect(warnings, hasLength(1));
      expect(warnings.single.id, 'warning-1');
      expect(reader.calls.single.table, 'account_warnings');
      expect(reader.calls.single.eq, {'user_id': 'donor-1'});
      expect(reader.calls.single.ascending, isFalse);
    });

    test('activityForUser requests the latest subject activity', () async {
      reader.tables['activity_events'] = [
        {
          'id': 'event-1',
          'legacy_id': null,
          'kind': 'warning',
          'actor_id': 'staff-1',
          'actor_alias_snapshot': 'Staff',
          'subject_id': 'donor-1',
          'subject_alias_snapshot': 'Donor',
          'summary': 'Issued warning 1 to Donor',
          'created_at': '2026-12-23T08:00:00Z',
        },
      ];

      final events = await repo.activityForUser('donor-1');

      expect(events, hasLength(1));
      expect(events.single.subjectId, 'donor-1');
      expect(events.single.summary, 'Issued warning 1 to Donor');
      expect(reader.calls.single.table, 'activity_events');
      expect(reader.calls.single.eq, {'subject_id': 'donor-1'});
      expect(reader.calls.single.orderBy, 'created_at');
      expect(reader.calls.single.limit, 6);
    });

    test('fetchReadinessTargets reads the configured live row', () async {
      reader.tables['readiness_targets'] = [
        {
          'id': 1,
          'unit_target': 32,
          'donor_target': 20,
          'request_pressure_cap': 16,
          'community_target': 60,
        },
      ];

      final targets = await repo.fetchReadinessTargets();

      expect(targets.unitTarget, 32);
      expect(targets.donorTarget, 20);
      expect(targets.requestPressureCap, 16);
      expect(targets.communityTarget, 60);
      expect(reader.calls.single.table, 'readiness_targets');
      expect(reader.calls.single.eq, {'id': 1});
      expect(reader.calls.single.limit, 1);
    });

    test('setReadinessTargetsLive calls the admin RPC', () async {
      final rpc = FakeRpcExecutor()..response = true;
      repo = SupabaseRepository(
        auth: _StubAuth(),
        rpc: rpc,
        reader: reader,
      );

      final saved = await repo.setReadinessTargetsLive(
        const ReadinessTargets(
          unitTarget: 35,
          donorTarget: 22,
          requestPressureCap: 14,
          communityTarget: 65,
        ),
      );

      expect(saved, isTrue);
      expect(rpc.calls.single.fn, 'set_readiness_targets');
      expect(rpc.calls.single.params, {
        'p_unit': 35,
        'p_donor': 22,
        'p_request_cap': 14,
        'p_community': 65,
      });
    });
  });

  group('SupabaseRepository — seed getters (3c)', () {
    late FakePostgrestReader reader;
    late FakeRpcExecutor rpc;
    late SupabaseRepository repo;
    setUp(() {
      reader = FakePostgrestReader();
      rpc = FakeRpcExecutor();
      repo = SupabaseRepository(auth: _StubAuth(), rpc: rpc, reader: reader);
    });

    test('drives reads the public projection', () async {
      reader.tables['blood_drives_public'] = [
        {
          'id': '11111111-1111-4111-8111-111111111111',
          'legacy_id': 'DRV-001',
          'title': 'Digos City Gym Blood Drive',
          'venue': 'Digos City Gymnasium',
          'barangay': 'Zone 3',
          'starts_at': '2025-11-05T08:00:00Z',
          'ends_at': '2025-11-05T15:00:00Z',
          'expected_donors': 120,
          'is_open_for_registration': true,
          'photo_path': null,
          'lat': 6.74378,
          'lng': 125.35629,
          'approval': 'approved',
        },
      ];
      final list = await repo.drives();
      expect(list, hasLength(1));
      expect(list.first.id, '11111111-1111-4111-8111-111111111111');
      expect(list.first.approval, DriveApproval.approved);
      expect(list.first.proposedById, isNull);
      expect(list.first.reviewedById, isNull);
      expect(list.first.reviewNote, isNull);
      expect(reader.calls.single.table, 'blood_drives_public');
    });

    test('allDrives reads full rows through the staff RPC', () async {
      rpc.response = [
        {
          'id': 'DRV-001',
          'legacy_id': 'DRV-001',
          'title': 'Pending drive',
          'venue': 'City Gym',
          'barangay': 'Zone 3',
          'starts_at': '2025-11-05T08:00:00Z',
          'ends_at': '2025-11-05T15:00:00Z',
          'expected_donors': 120,
          'is_open_for_registration': true,
          'photo_path': null,
          'lat': 6.74378,
          'lng': 125.35629,
          'approval': 'pending',
          'proposed_by': 'USR-010',
          'reviewed_by': null,
          'review_note': null,
        },
      ];

      final list = await repo.allDrives();

      expect(list.single.approval, DriveApproval.pending);
      expect(list.single.proposedById, 'USR-010');
      expect(rpc.calls.single.fn, 'staff_blood_drives');
      expect(rpc.calls.single.params, {'p_approval': null});
      expect(reader.calls, isEmpty);
    });

    test(
      'pending and cancelled drives pass approval to the staff RPC',
      () async {
        rpc.response = const [];

        await repo.pendingDrives();
        await repo.cancelledDrives();

        expect(rpc.calls.map((call) => call.params?['p_approval']).toList(), [
          'pending',
          'cancelled',
        ]);
      },
    );

    test('content filters by is_published', () async {
      reader.tables['content_items'] = [
        {
          'id': 'CNT-001',
          'legacy_id': 'CNT-001',
          'title': 'One Donation, Three Lives',
          'subtitle': 'x',
          'body': 'y',
          'tag': 'WHY DONATE',
          'category': 'explore',
          'image_path': 'assets/images/hero_donation.jpg',
          'is_published': true,
          'created_at': '2025-11-01T00:00:00Z',
          'updated_at': '2025-11-01T00:00:00Z',
        },
      ];
      final list = await repo.content();
      expect(list.first.id, 'CNT-001');
      expect(list.first.category, ContentCategory.explore);
    });

    test('activityLog maps activity_events', () async {
      reader.tables['activity_events'] = [
        {
          'id': 'ACT-001',
          'legacy_id': 'ACT-001',
          'kind': 'donation',
          'actor_id': 'USR-010',
          'actor_alias_snapshot': 'Staff Marco',
          'subject_id': 'USR-002',
          'subject_alias_snapshot': 'Tere',
          'summary': 'Recorded a packed RBC donation for Tere',
          'metadata': {},
          'created_at': '2025-11-01T00:00:00Z',
        },
      ];
      final list = await repo.activityLog();
      expect(list.first.kind, ActivityKind.donation);
      expect(list.first.actorAlias, 'Staff Marco');
    });

    test('summary reads chapter_metrics singleton', () async {
      reader.tables['chapter_metrics'] = [
        {
          'id': 1,
          'donations_today': 2,
          'donations_this_month': 12,
          'registered_users': 40,
          'active_donors': 15,
          'active_drives': 5,
          'top_barangay': 'Zone 1',
          'units_available': 8,
          'open_requests': 3,
          'readiness_score': 72.5,
          'updated_at': '2025-11-01T00:00:00Z',
        },
      ];
      final s = await repo.summary();
      expect(s, isNotNull);
      expect(s!.registeredUsers, 40);
      expect(s.activeDonors, 15);
    });

    test('bloodTypeStats maps the view', () async {
      reader.tables['blood_type_stats'] = [
        {'blood_type': 'O_NEG', 'donated': 6, 'requested': 3, 'balance': 3},
      ];
      final list = await repo.bloodTypeStats();
      expect(list.first.bloodType, BloodType.oNeg);
      expect(list.first.balance, 3);
    });

    test('barangayStats maps the view', () async {
      reader.tables['barangay_stats'] = [
        {'barangay': 'Zone 1', 'donation_count': 20, 'donor_count': 6},
      ];
      final list = await repo.barangayStats();
      expect(list.first.barangay, 'Zone 1');
      expect(list.first.donationCount, 20);
    });

    test('criticalShortageTypes maps blood_type codes', () async {
      reader.tables['critical_shortage_types'] = [
        {'blood_type': 'AB_NEG'},
      ];
      final list = await repo.criticalShortageTypes();
      expect(list, [BloodType.abNeg]);
    });

    test('threadsFor assembles one thread from three tables', () async {
      reader.tables['chat_thread_members'] = [
        {
          'thread_id': 'ROOM-101',
          'user_id': 'USR-009',
          'alias_snapshot': 'R',
          'last_read_at': '2025-11-01T00:00:00Z',
        },
        {
          'thread_id': 'ROOM-101',
          'user_id': 'USR-001',
          'alias_snapshot': 'J',
          'last_read_at': null,
        },
      ];
      reader.tables['chat_threads'] = [
        {
          'id': 'ROOM-101',
          'legacy_id': 'ROOM-101',
          'kind': 'direct',
          'group_name': null,
          'identity_revealed': false,
          'identity_reveal_requested_by': null,
          'is_muted': false,
          'pair_key': 'USR-001|USR-009',
          'created_at': '2025-11-01T00:00:00Z',
          'updated_at': '2025-11-01T00:00:00Z',
        },
      ];
      reader.tables['chat_messages'] = [
        {
          'id': 'MSG-001',
          'legacy_id': 'MSG-001',
          'thread_id': 'ROOM-101',
          'sender_id': 'USR-009',
          'sender_alias_snapshot': 'Recipient 209',
          'text': 'Hello',
          'sent_at': '2025-11-01T00:00:00Z',
          'flag': 'clean',
          'flag_reason': null,
          'sent_as_chapter': false,
          'deleted_at': null,
        },
      ];
      final list = await repo.threadsFor('USR-009');
      expect(list, hasLength(1));
      expect(list.first.id, 'ROOM-101');
      expect(list.first.messages.single.text, 'Hello');
      expect(reader.calls, hasLength(4));
      expect(
        reader.calls.map((call) => call.table),
        [
          'chat_thread_members',
          'chat_threads',
          'chat_thread_members',
          'chat_messages',
        ],
      );
      expect(reader.calls[1].inFilter, {
        'id': ['ROOM-101'],
      });
      expect(reader.calls[2].inFilter, {
        'thread_id': ['ROOM-101'],
      });
      expect(reader.calls[3].inFilter, {
        'thread_id': ['ROOM-101'],
      });
    });

    test('staffRoom ensures the room and syncs private support access', () async {
      rpc.response = 'staff-room-id';
      final t = await repo.staffRoom();
      expect(t, isNull);
      expect(
        rpc.calls.map((call) => call.fn),
        ['ensure_staff_room', 'sync_staff_support_memberships'],
      );
      expect(reader.calls.any((call) => call.table == 'chat_threads'), isTrue);
    });

    test('projectFeedback reads only the administrator report table', () async {
      reader.tables['project_feedback'] = [
        {
          'id': 'feedback-1',
          'reporter_id': 'reporter-1',
          'reporter_alias_snapshot': 'Donor #12',
          'category': 'System issue',
          'message': 'The request form does not submit.',
          'status': 'open',
          'admin_note': null,
          'created_at': '2026-12-24T09:30:00Z',
          'reviewed_at': null,
        },
      ];
      final items = await repo.projectFeedback();
      expect(items.single.id, 'feedback-1');
      expect(items.single.status, ProjectFeedbackStatus.open);
      expect(reader.calls.single.table, 'project_feedback');
    });

    test('moderationThreads batches its read queries', () async {
      reader.tables['chat_threads'] = [
        {
          'id': 'thread-1',
          'legacy_id': 'thread-1',
          'kind': 'direct',
          'group_name': null,
          'identity_revealed': false,
          'identity_reveal_requested_by': null,
          'is_muted': false,
        },
      ];
      reader.tables['chat_thread_members'] = [
        {
          'thread_id': 'thread-1',
          'user_id': 'user-1',
          'alias_snapshot': 'One',
          'last_read_at': null,
        },
        {
          'thread_id': 'thread-1',
          'user_id': 'user-2',
          'alias_snapshot': 'Two',
          'last_read_at': null,
        },
      ];
      reader.tables['chat_messages'] = [
        {
          'id': 'message-1',
          'thread_id': 'thread-1',
          'sender_id': 'user-1',
          'sender_alias_snapshot': 'One',
          'text': 'Visible message',
          'sent_at': '2026-12-24T09:30:00Z',
          'flag': 'clean',
          'flag_reason': null,
          'sent_as_chapter': false,
          'deleted_at': null,
        },
        {
          'id': 'message-2',
          'thread_id': 'thread-1',
          'sender_id': 'user-2',
          'sender_alias_snapshot': 'Two',
          'text': 'Deleted message',
          'sent_at': '2026-12-24T09:31:00Z',
          'flag': 'clean',
          'flag_reason': null,
          'sent_as_chapter': false,
          'deleted_at': '2026-12-24T09:32:00Z',
        },
      ];

      final threads = await repo.moderationThreads();

      expect(threads, hasLength(1));
      expect(threads.single.messages, hasLength(1));
      expect(threads.single.messages.single.text, 'Visible message');
      expect(reader.calls.map((call) => call.table).toSet(), {
        'chat_threads',
        'chat_thread_members',
        'chat_messages',
      });
    });
  });

  group('SupabaseRepository — unimplemented methods throw loudly', () {
    late SupabaseRepository repo;
    setUp(() {
      repo = SupabaseRepository(auth: _StubAuth(), rpc: FakeRpcExecutor());
    });

    test('sendMessage throws with the missing RPC name', () {
      expect(
        () => repo.sendMessage('ROOM-101', 'USR-009', 'hi'),
        throwsA(
          isA<UnimplementedError>().having(
            (e) => e.message,
            'message',
            contains('send_message'),
          ),
        ),
      );
    });
  });
}
