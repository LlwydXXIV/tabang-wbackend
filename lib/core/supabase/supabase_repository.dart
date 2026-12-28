/// Supabase-backed implementation of the TABANG data layer.
///
/// Mirrors the public API of `TabangRepository` but talks to Postgres via
/// Supabase. Lives alongside the in-memory repository so the 2.2.0 demo keeps
/// working unchanged: callers pick a repository once, and `SupabaseConfig`
/// decides whether a live backend is available.
///
/// Implemented RPCs are tracked in versioned migrations and mirrored by the
/// backend schema reference. Other methods throw [UnimplementedError] with the
/// missing RPC name so an unmigrated screen fails loudly.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart'
    show
        FileOptions,
        GoTrueClient,
        GoTrueClientSignInProvider,
        OAuthProvider,
        PostgresChangeEvent,
        PostgresChangeFilter,
        PostgresChangeFilterType,
        SupabaseClient;

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dart:math';

import '../models.dart';
import 'public_table_change_hub.dart';
import 'enum_maps.dart';
import 'row_mappers.dart';

/// Resolves the OAuth return location for the TABANG web deployments.
///
/// Supabase must allow the production URL and localhost:5000 in
/// Authentication → URL Configuration. Local development returns to
/// localhost:5000; Cloudflare Pages returns to the stable production domain.
String tabangGoogleOAuthRedirect({
  required bool isWeb,
  Uri? currentUri,
}) {
  if (!isWeb) return 'ph.edu.cjc.tabang://login-callback';

  final uri = currentUri ?? Uri.base;
  final host = uri.host.toLowerCase();

  if (host == 'localhost') {
    return 'http://localhost:5000/';
  }
  if (host == 'tabang-wbackend.pages.dev' ||
      host == '9ffeae78.tabang-wbackend.pages.dev') {
    return 'https://tabang-wbackend.pages.dev/';
  }

  // Support other preview URLs and future production domains without sending
  // them to a hard-coded development host.
  return '${uri.origin}/';
}

/// One-method seam over `client.rpc(...)`. The default implementation calls
/// PostgREST; tests pass a fake that records calls.
abstract class RpcExecutor {
  Future<dynamic> call(String fn, {Map<String, dynamic>? params});
}

class LiveRpcExecutor implements RpcExecutor {
  LiveRpcExecutor(this._client);
  final SupabaseClient _client;

  @override
  Future<dynamic> call(String fn, {Map<String, dynamic>? params}) {
    return _client.rpc(fn, params: params);
  }
}

/// One-method seam over `client.from(table).select(...)`. Lets the read
/// methods be tested without a live Supabase project.
abstract class PostgrestReader {
  Future<List<Map<String, dynamic>>> select(
    String table, {
    Map<String, dynamic>? eq,
    Map<String, List<Object?>>? inFilter,
    String? orderBy,
    bool ascending = false,
    int? limit,
  });
}

/// Private Storage operations used while submitting request documents.
/// Exposed as a seam so repository tests can exercise the RPC workflow without
/// uploading files to a Supabase project.
abstract class RequestDocumentStorage {
  Future<void> uploadBinary(
    String path,
    List<int> bytes, {
    required String contentType,
  });

  Future<void> remove(List<String> paths);
}

class _SupabaseRequestDocumentStorage implements RequestDocumentStorage {
  _SupabaseRequestDocumentStorage(this._client);
  final SupabaseClient _client;

  @override
  Future<void> uploadBinary(
    String path,
    List<int> bytes, {
    required String contentType,
  }) async {
    await _client.storage
        .from('request-documents')
        .uploadBinary(
          path,
          Uint8List.fromList(bytes),
          fileOptions: FileOptions(contentType: contentType, upsert: false),
        );
  }

  @override
  Future<void> remove(List<String> paths) async {
    await _client.storage.from('request-documents').remove(paths);
  }
}

/// Auth events surfaced to the app.
class AppAuthEvent {
  const AppAuthEvent({required this.event, this.userId});
  final String event;
  final String? userId;
}

class _LivePostgrestReader implements PostgrestReader {
  _LivePostgrestReader(this._client);
  final SupabaseClient _client;

  @override
  Future<List<Map<String, dynamic>>> select(
    String table, {
    Map<String, dynamic>? eq,
    Map<String, List<Object?>>? inFilter,
    String? orderBy,
    bool ascending = false,
    int? limit,
  }) async {
    dynamic q = _client.from(table).select();
    if (eq != null) {
      for (final entry in eq.entries) {
        q = q.eq(entry.key, entry.value);
      }
    }
    if (inFilter != null) {
      for (final entry in inFilter.entries) {
        if (entry.value.isNotEmpty) {
          q = q.inFilter(entry.key, entry.value);
        }
      }
    }
    if (orderBy != null) {
      q = q.order(orderBy, ascending: ascending);
    }
    if (limit != null) {
      q = q.limit(limit);
    }
    final rows = await q as List;
    return rows.map((r) => Map<String, dynamic>.from(r as Map)).toList();
  }
}

class SupabaseRepository {
  SupabaseRepository({
    required this.auth,
    required this.rpc,
    this.client,
    this.reader,
    this.requestDocumentStorage,
    this.publicChangeHub,
  });

  factory SupabaseRepository.fromClient(SupabaseClient client) {
    return SupabaseRepository(
      auth: client.auth,
      rpc: LiveRpcExecutor(client),
      client: client,
      publicChangeHub: PublicTableChangeHub(
        attach: (table, onChange) {
          final channel = client
              .channel('tabang:public:$table')
              .onPostgresChanges(
                event: PostgresChangeEvent.all,
                schema: 'public',
                table: table,
                callback: (_) => onChange(),
              )
              .subscribe();
          return () async {
            await client.removeChannel(channel);
          };
        },
      ),
    );
  }

  final GoTrueClient auth;
  final RpcExecutor rpc;
  final SupabaseClient? client;
  final FlutterSecureStorage _profileStorage = const FlutterSecureStorage();

  static const _profileSnapshotFields = <String>[
    'id',
    'first_name',
    'middle_name',
    'last_name',
    'alias',
    'public_handle',
    'show_real_name',
    'email',
    'phone',
    'barangay',
    'role',
    'photo_path',
    'created_at',
    'status',
    'warning_count',
    'suspension_reason',
    'last_donation_date',
    'last_donation_component',
    'total_donations',
    'is_available',
    'last_active_at',
    'blood_card_verified',
    'blood_type',
    'birth_date',
    'weight_kg',
    'share_barangay',
    'notify_requests',
    'notify_chat',
    'notify_news',
    'onboarding_completed',
    'allowed_components',
  ];

  String _profileSnapshotKey(String userId) =>
      'tabang_own_profile_snapshot_$userId';

  Future<void> _cacheProfileSnapshot(Map<String, dynamic> row) async {
    final uid = auth.currentUser?.id;
    if (uid == null || row['id'] != uid) return;
    final snapshot = <String, dynamic>{
      for (final key in _profileSnapshotFields)
        if (row.containsKey(key)) key: row[key],
    };
    try {
      await _profileStorage.write(
        key: _profileSnapshotKey(uid),
        value: jsonEncode(snapshot),
      );
    } catch (_) {
      // The live profile remains authoritative if secure storage is unavailable.
    }
  }

  /// Reads only the current account's encrypted local profile snapshot.
  /// It contains the fields needed to paint the last signed-in dashboard while
  /// the network request refreshes it in the background.
  Future<AppUser?> cachedCurrentUser() async {
    final uid = auth.currentUser?.id;
    if (uid == null) return null;
    try {
      final raw = await _profileStorage.read(key: _profileSnapshotKey(uid));
      if (raw == null || raw.isEmpty) return null;
      final row = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (row['id'] != uid) return null;
      return RowMappers.appUserFromRow(row);
    } catch (_) {
      return null;
    }
  }
  final PostgrestReader? reader;
  final RequestDocumentStorage? requestDocumentStorage;
  final PublicTableChangeHub? publicChangeHub;

  /// Whether this repository has a real Supabase client-backed Realtime hub.
  /// Test repositories can still use live reads without opening channels.
  bool get supportsRealtime => publicChangeHub != null;

  PublicTableChangeSubscription listenToPublicTables(
    Iterable<String> tables,
    PublicTableChangeCallback onChange,
  ) {
    final hub = publicChangeHub;
    if (hub == null) {
      throw StateError(
        'Realtime subscriptions require a repository created from a '
        'SupabaseClient.',
      );
    }
    return hub.listen(tables, onChange);
  }

  Future<void> Function() listenToStaffUserData(
    void Function() onChange,
  ) {
    final c = client;
    if (c == null) {
      throw StateError(
        'Staff user-data Realtime subscriptions require a SupabaseClient.',
      );
    }

    final profiles = c
        .channel('tabang:admin:profiles')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'profiles',
          callback: (_) => onChange(),
        )
        .subscribe();
    final applications = c
        .channel('tabang:admin:donor-applications')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'donor_applications',
          callback: (_) => onChange(),
        )
        .subscribe();

    return () async {
      await c.removeChannel(profiles);
      await c.removeChannel(applications);
    };
  }

  /// Watches only conversations already loaded for the signed-in user.
  /// One IN filter keeps unread counts and previews current across the list,
  /// without subscribing to unrelated community or internal conversations.
  Future<void> Function() listenToUserChatMemberships({
    required String userId,
    required String channelKey,
    required void Function() onChange,
  }) {
    final c = client;
    if (c == null) {
      throw StateError(
        'Chat membership Realtime subscriptions require a SupabaseClient.',
      );
    }

    final channel = c
        .channel('tabang:chat-membership:$channelKey')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chat_thread_members',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'user_id',
            value: userId,
          ),
          callback: (payload) {
            // Only membership inserts/deletes change the user's thread list.
            // Read-receipt updates must not reload every conversation.
            if (payload.eventType == PostgresChangeEvent.insert ||
                payload.eventType == PostgresChangeEvent.delete) {
              onChange();
            }
          },
        )
        .subscribe();

    return () async {
      await c.removeChannel(channel);
    };
  }

  Future<void> Function() listenToChatThreads({
    required Iterable<String> threadIds,
    required String channelKey,
    required void Function(String threadId) onChange,
  }) {
    final c = client;
    if (c == null) {
      throw StateError(
        'Chat Realtime subscriptions require a SupabaseClient.',
      );
    }

    final ids = threadIds.toSet().toList(growable: false)..sort();
    if (ids.isEmpty) return () async {};

    final channel = c
        .channel('tabang:chat-list:$channelKey')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chat_messages',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.inFilter,
            column: 'thread_id',
            value: ids,
          ),
          callback: (payload) {
            final record = payload.newRecord.isNotEmpty
                ? payload.newRecord
                : payload.oldRecord;
            final threadId = record['thread_id']?.toString();
            if (threadId != null && ids.contains(threadId)) {
              onChange(threadId);
            }
          },
        )
        .subscribe();

    return () async {
      await c.removeChannel(channel);
    };
  }

  PostgrestReader get _resolvedReader {
    final r = reader;
    if (r != null) return r;
    final c = client;
    if (c != null) return _LivePostgrestReader(c);
    throw StateError(
      'This repository has no PostgrestReader and no SupabaseClient. Pass one '
      'of them when you need read access.',
    );
  }

  RequestDocumentStorage get _resolvedRequestDocumentStorage {
    final storage = requestDocumentStorage;
    if (storage != null) return storage;
    final supabase = client;
    if (supabase != null) return _SupabaseRequestDocumentStorage(supabase);
    throw StateError(
      'Request document uploads require a SupabaseClient or a '
      'RequestDocumentStorage.',
    );
  }

  // -------------------------------------------------------------- auth

  Future<AppUser> signInWithPassword({
    required String email,
    required String password,
  }) async {
    final res = await auth.signInWithPassword(email: email, password: password);
    final uid = res.user?.id;
    if (uid == null) {
      throw StateError('signInWithPassword returned no user id');
    }
    final user = await fetchProfile();
    if (user == null) {
      throw StateError('No profiles row for auth user $uid');
    }
    return user;
  }

  Future<void> signInWithGoogle() async {
    final redirectTo = tabangGoogleOAuthRedirect(
      isWeb: kIsWeb,
      currentUri: kIsWeb ? Uri.base : null,
    );
    final launched = await auth.signInWithOAuth(
      OAuthProvider.google,
      redirectTo: redirectTo,
    );

    if (!launched) {
      throw StateError('Could not open Google sign-in.');
    }
  }

  Future<bool> signUpWithPassword({
    required String email,
    required String password,
    required String firstName,
    String? middleName,
    required String lastName,
    required String alias,
    required String phone,
    required String barangay,
  }) async {
    final response = await auth.signUp(
      email: email.trim(),
      password: password,
      data: {
        'first_name': firstName.trim(),
        'middle_name': middleName?.trim(),
        'last_name': lastName.trim(),
        'alias': alias.trim(),
        'phone': phone.trim(),
        'barangay': barangay,
      },
    );

    return response.session != null;
  }

  Future<void> signOut() => auth.signOut();

  Future<AppUser?> currentUser() async {
    final uid = auth.currentUser?.id;
    if (uid == null) return null;

    try {
      return await fetchProfile();
    } catch (error, stackTrace) {
      // A failed network refresh must not strand a returning user at login
      // when this device already has that account's encrypted profile.
      final cached = await cachedCurrentUser();
      if (cached != null) return cached;
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Stream<AppAuthEvent> get onAuthStateChange {
    return auth.onAuthStateChange.map((state) {
      final event = state.event.name;
      return AppAuthEvent(event: event, userId: state.session?.user.id);
    });
  }

  // ------------------------------------------------------------ profile

  Future<bool> isAliasAvailable(String alias) async {
    final result = await rpc(
      'is_alias_available',
      params: {'p_alias': alias.trim()},
    );

    return result == true;
  }

  Future<AppUser?> fetchProfile() async {
    final c = client;
    if (c == null) {
      throw StateError(
        'fetchProfile requires the full SupabaseClient; pass it to the '
        'constructor when you need PostgREST reads.',
      );
    }
    final uid = auth.currentUser?.id;
    if (uid == null) return null;
    final row = await c
        .from('profiles')
        .select()
        .eq('id', uid)
        .maybeSingle()
        .timeout(const Duration(seconds: 8));
    if (row == null) return null;

    await _cacheProfileSnapshot(row);
    return RowMappers.appUserFromRow(row);
  }

  Future<AppUser> updateOwnProfile(AppUser user) async {
    final result = await rpc(
      'update_own_profile',
      params: RowMappers.appUserToSelfUpdate(user),
    );
    final row = (result as List).single as Map<String, dynamic>;
    await _cacheProfileSnapshot(row);
    return RowMappers.appUserFromRow(row);
  }

  /// Changes only the signed-in user's public identity preference. The
  /// database derives the public display name and refreshes safe projections.
  Future<AppUser> setPublicIdentityVisibility(bool showRealName) async {
    final result = await rpc.call(
      'set_public_identity_visibility',
      params: {'p_show_real_name': showRealName},
    );
    final row = _singleRpcRow(result, 'set_public_identity_visibility');
    await _cacheProfileSnapshot(row);
    return RowMappers.appUserFromRow(row);
  }

  /// Uploads a cropped profile image to the signed-in user's own avatar folder.
  /// Public read is intentional: avatars appear beside the selected public
  /// identity label in permitted directory/chat projections; writes remain
  /// owner-only through Storage RLS.
  Future<String> uploadProfilePhoto({
    required Uint8List bytes,
    required String extension,
    required String contentType,
  }) async {
    final uid = auth.currentUser?.id;
    final storageClient = client;
    if (uid == null) throw StateError('Sign in before uploading a profile photo.');
    if (storageClient == null) {
      throw StateError('Profile photo uploads require a Supabase client.');
    }
    if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) {
      throw ArgumentError('Profile photos must be between 1 byte and 5 MB.');
    }
    if (!const {'jpg', 'jpeg', 'png', 'webp'}.contains(extension.toLowerCase())) {
      throw ArgumentError('Choose a JPG, PNG or WebP image.');
    }
    final path = '$uid/${DateTime.now().microsecondsSinceEpoch}.$extension';
    await storageClient.storage.from('avatars').uploadBinary(
      path,
      bytes,
      fileOptions: FileOptions(contentType: contentType, upsert: false),
    );
    return path;
  }

  Future<AppUser> updateOwnProfilePhoto(String photoPath) async {
    final uid = auth.currentUser?.id;
    if (uid == null) throw StateError('Sign in before changing your photo.');
    if (!(photoPath.startsWith('$uid/') ||
        photoPath.startsWith('assets/images/avatars/'))) {
      throw ArgumentError('Invalid profile photo path.');
    }
    final result = await rpc.call(
      'update_own_profile',
      params: {'p_photo_path': photoPath},
    );
    final row = _singleRpcRow(result, 'update_own_profile');
    await _cacheProfileSnapshot(row);
    return RowMappers.appUserFromRow(row);
  }

  /// Verify actual Supabase reachability through the signed-in user's RLS row.
  /// A Wi-Fi/mobile connection alone does not mean the backend is reachable.
  Future<void> checkBackendConnection(String userId) async {
    final c = client;
    if (c == null) {
      throw StateError('Backend reachability requires a SupabaseClient.');
    }
    if (auth.currentUser?.id != userId) {
      throw StateError('The signed-in account changed.');
    }
    await c
        .from('profiles')
        .select('id')
        .eq('id', userId)
        .single()
        .timeout(const Duration(seconds: 6));
  }

  /// Applies a patch containing only fields allowed by update_own_profile.
  Future<AppUser> updateOwnProfilePatch(Map<String, dynamic> patch) async {
    const allowed = <String>{
      'first_name',
      'middle_name',
      'last_name',
      'phone',
      'share_barangay',
      'notify_requests',
      'notify_chat',
      'notify_news',
    };
    if (patch.isEmpty || patch.keys.any((key) => !allowed.contains(key))) {
      throw ArgumentError('The profile patch contains unsupported fields.');
    }
    final params = <String, dynamic>{
      for (final entry in patch.entries) 'p_${entry.key}': entry.value,
    };
    final result = await rpc.call('update_own_profile', params: params);
    final row = _singleRpcRow(result, 'update_own_profile');
    await _cacheProfileSnapshot(row);
    return RowMappers.appUserFromRow(row);
  }

  Future<String> submitChapterFeedback({
    required String category,
    required String message,
  }) async {
    final result = await rpc.call(
      'submit_chapter_feedback',
      params: {'p_category': category, 'p_message': message},
    );
    if (result is String && result.isNotEmpty) return result;
    throw const FormatException(
      'Expected a conversation UUID from submit_chapter_feedback.',
    );
  }

  Future<String> submitProjectFeedback({
    required String category,
    required String message,
  }) async {
    final result = await rpc.call(
      'submit_project_feedback',
      params: {'p_category': category, 'p_message': message},
    );
    if (result is String && result.isNotEmpty) return result;
    throw const FormatException(
      'Expected a feedback UUID from submit_project_feedback.',
    );
  }

  Future<List<ProjectFeedback>> projectFeedback() async {
    final rows = await _resolvedReader.select(
      'project_feedback',
      orderBy: 'created_at',
    );
    return rows
        .map(RowMappers.projectFeedbackFromRow)
        .toList(growable: false);
  }

  /// Subscribes the admin inbox to project feedback changes. RLS on the
  /// project_feedback table restricts event delivery to administrators.
  Future<void> Function() listenToProjectFeedback(
    void Function() onChange,
  ) {
    final c = client;
    if (c == null) {
      throw StateError(
        'Project feedback Realtime requires a SupabaseClient.',
      );
    }

    final channel = c
        .channel('tabang:admin:project-feedback')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'project_feedback',
          callback: (_) => onChange(),
        )
        .subscribe();

    return () async {
      await c.removeChannel(channel);
    };
  }

  /// Watches the staff moderation inbox. Each table remains protected by its
  /// own RLS policy; staff receive only rows their account may already read.
  Future<void> Function() listenToModerationChanges(
    void Function() onChange,
  ) {
    final c = client;
    if (c == null) {
      throw StateError(
        'Moderation Realtime requires a SupabaseClient.',
      );
    }

    final channel = c
        .channel('tabang:admin:moderation')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chat_messages',
          callback: (_) => onChange(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chat_threads',
          callback: (_) => onChange(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'user_reports',
          callback: (_) => onChange(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'profiles',
          callback: (_) => onChange(),
        )
        .subscribe();

    return () async {
      await c.removeChannel(channel);
    };
  }

  Future<bool> updateProjectFeedback({
    required String feedbackId,
    required ProjectFeedbackStatus status,
    String? adminNote,
  }) async {
    final result = await rpc.call(
      'update_project_feedback',
      params: {
        'p_feedback_id': feedbackId,
        'p_status': status.name,
        'p_admin_note': adminNote,
      },
    );
    return result == true;
  }

  Map<String, dynamic> _singleRpcRow(Object? result, String functionName) {
    if (result is Map) return Map<String, dynamic>.from(result);
    if (result is List && result.isNotEmpty && result.first is Map) {
      return Map<String, dynamic>.from(result.first as Map);
    }
    throw FormatException('Expected one row from $functionName.');
  }

  /// Reads only the authenticated user's own donor application.
  Future<DonorApplication?> donorApplicationForUser(String userId) async {
    final uid = auth.currentUser?.id;
    if (uid == null || uid != userId) {
      throw StateError(
        'Only the signed-in user can read this donor application.',
      );
    }
    final rows = await _resolvedReader.select(
      'donor_applications',
      eq: {'user_id': uid},
      orderBy: 'submitted_at',
      ascending: false,
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return RowMappers.donorApplicationFromRow(rows.first);
  }

  /// Submits donor registration through a SECURITY DEFINER RPC. Role changes
  /// and donor-application writes are never performed directly by the client.
  Future<DonorApplication> submitDonorApplicationLive({
    required bool hasExistingCard,
    String? cardNumber,
    BloodType? bloodType,
    required DateTime birthDate,
    required double weightKg,
    DateTime? preferredVisit,
    String? note,
  }) async {
    if (auth.currentUser?.id == null) {
      throw StateError('Sign in before submitting donor registration.');
    }
    final result = await rpc.call(
      'submit_donor_application',
      params: {
        'p_has_existing_card': hasExistingCard,
        'p_card_number': hasExistingCard ? cardNumber?.trim() : null,
        'p_blood_type': bloodType == null
            ? null
            : EnumMaps.bloodTypeToDb[bloodType],
        'p_birth_date': birthDate.toIso8601String().split('T').first,
        'p_weight_kg': weightKg,
        'p_preferred_visit': preferredVisit?.toIso8601String().split('T').first,
        'p_note': note?.trim(),
      },
    );
    return RowMappers.donorApplicationFromRow(
      _singleRpcRow(result, 'submit_donor_application'),
    );
  }

  /// Staff queue of donor applications. RLS on donor_applications limits
  /// this read to the applicant and active staff; this method is staff-only.
  Future<List<DonorApplication>> donorApplicationsForStaff() async {
    if (auth.currentUser?.id == null) {
      throw StateError('Sign in before reviewing donor registrations.');
    }
    final rows = await _resolvedReader.select(
      'donor_applications',
      orderBy: 'submitted_at',
      ascending: false,
    );
    return rows
        .map(RowMappers.donorApplicationFromRow)
        .toList(growable: false);
  }

  Future<Map<String, dynamic>?> getDonorRegistrationDraft() async {
    final result = await rpc.call('get_donor_registration_draft');
    if (result is Map<String, dynamic>) return result;
    if (result is Map) return Map<String, dynamic>.from(result);
    return null;
  }

  Future<bool> saveDonorRegistrationDraft(
    Map<String, dynamic> formData,
  ) async {
    final result = await rpc.call(
      'save_donor_registration_draft',
      params: {'p_form_data': formData},
    );
    return result == true;
  }

  Future<bool> deleteDonorRegistrationDraft() async {
    final result = await rpc.call('delete_donor_registration_draft');
    return result == true;
  }

  Future<List<DonorRegistrationDocument>> donorRegistrationDocuments(
    String userId,
  ) async {
    if (userId.trim().isEmpty) return const [];
    final rows = await _resolvedReader.select(
      'donor_registration_documents',
      eq: {'user_id': userId},
      orderBy: 'created_at',
    );
    return rows
        .map(RowMappers.donorRegistrationDocumentFromRow)
        .toList(growable: false);
  }

  Future<DonorRegistrationDocument> uploadDonorRegistrationDocument({
    required String userId,
    required String documentKind,
    required String fileName,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    const allowedTypes = {
      'application/pdf',
      'image/jpeg',
      'image/png',
    };
    if (!allowedTypes.contains(mimeType)) {
      throw ArgumentError('Choose a PDF, JPG, or PNG document.');
    }
    if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
      throw ArgumentError('Documents must be between 1 byte and 8 MB.');
    }
    if (!const {'government_id', 'prc_donor_card'}.contains(documentKind)) {
      throw ArgumentError('Unsupported donor registration document type.');
    }

    final uid = auth.currentUser?.id;
    final supabaseClient = client;
    if (uid == null || supabaseClient == null) {
      throw StateError('Sign in to upload donor registration documents.');
    }

    final existing = await donorRegistrationDocuments(userId);
    final previous = existing.where((item) => item.kind == documentKind);
    final oldPath = previous.isEmpty ? null : previous.first.storagePath;
    final extension = switch (mimeType) {
      'application/pdf' => 'pdf',
      'image/jpeg' => 'jpg',
      'image/png' => 'png',
      _ => 'bin',
    };
    final safeName = fileName
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    final path = '$userId/$documentKind/'
        '${DateTime.now().microsecondsSinceEpoch}.$extension';
    final storage = supabaseClient.storage.from('donor-registration-documents');

    await storage.uploadBinary(
      path,
      bytes,
      fileOptions: FileOptions(contentType: mimeType, upsert: false),
    );

    try {
      final row = await supabaseClient
          .from('donor_registration_documents')
          .upsert({
            'user_id': userId,
            'document_kind': documentKind,
            'file_name': safeName.isEmpty ? 'donor-document.$extension' : safeName,
            'storage_path': path,
            'mime_type': mimeType,
            'size_bytes': bytes.length,
            'uploaded_by': uid,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          }, onConflict: 'user_id,document_kind')
          .select()
          .single();
      if (oldPath != null && oldPath != path) {
        try {
          await storage.remove([oldPath]);
        } catch (_) {
          // Keep the new authoritative record; orphan cleanup can be retried
          // safely without breaking the user's successful replacement.
        }
      }
      return RowMappers.donorRegistrationDocumentFromRow(row);
    } catch (_) {
      try {
        await storage.remove([path]);
      } catch (_) {
        // Preserve the original metadata/database error.
      }
      rethrow;
    }
  }

  Future<Uint8List> downloadDonorRegistrationDocument(
    String storagePath,
  ) async {
    final supabaseClient = client;
    if (supabaseClient == null) {
      throw StateError('Supabase client is unavailable.');
    }
    return supabaseClient.storage
        .from('donor-registration-documents')
        .download(storagePath);
  }

  Future<void> deleteDonorRegistrationDocument(
    DonorRegistrationDocument document,
  ) async {
    final supabaseClient = client;
    if (supabaseClient == null) {
      throw StateError('Supabase client is unavailable.');
    }
    await supabaseClient
        .from('donor_registration_documents')
        .delete()
        .eq('id', document.id);
    try {
      await supabaseClient.storage
          .from('donor-registration-documents')
          .remove([document.storagePath]);
    } catch (error) {
      // The metadata row is already gone, so the document is no longer visible
      // or downloadable in TABANG. A storage cleanup failure must not report
      // the completed removal as a failed action or leave the preview open.
      debugPrint(
        'Donor registration document metadata removed; storage cleanup failed: $error',
      );
    }
  }

  Future<DonorApplication> adminCreateDonorApplication({
    required String userId,
  }) async {
    final result = await rpc.call(
      'admin_create_donor_application',
      params: {'p_user_id': userId},
    );
    return RowMappers.donorApplicationFromRow(
      _singleRpcRow(result, 'admin_create_donor_application'),
    );
  }

  Future<bool> adminUpdateDonorApplication({
    required String applicationId,
    required bool hasExistingCard,
    required String? cardNumber,
    required DateTime? preferredVisit,
    required String? note,
    required String? staffNote,
  }) async {
    final result = await rpc.call(
      'admin_update_donor_application',
      params: {
        'p_application_id': applicationId,
        'p_has_existing_card': hasExistingCard,
        'p_card_number': cardNumber,
        'p_preferred_visit': preferredVisit?.toIso8601String().split('T').first,
        'p_note': note,
        'p_staff_note': staffNote,
      },
    );
    return result == true;
  }

  Future<bool> cancelDonorApplication(String applicationId) async {
    final result = await rpc.call(
      'cancel_donor_application',
      params: {'p_application_id': applicationId},
    );
    return result == true;
  }

  Future<bool> decideDonorApplication({
    required String applicationId,
    required DonorApplicationStatus status,
    String? note,
    List<String>? requestedDocuments,
  }) async {
    final result = await rpc.call(
      'decide_donor_application',
      params: {
        'p_application_id': applicationId,
        'p_status': EnumMaps.donorApplicationStatusToDb[status],
        'p_note': note,
        'p_requested_documents': requestedDocuments,
      },
    );
    return result == true;
  }

  Future<List<AccountWarning>> accountWarningsFor(String userId) async {
    final rows = await _resolvedReader.select(
      'account_warnings',
      eq: {'user_id': userId},
      orderBy: 'issued_at',
      ascending: false,
    );
    return rows
        .where((row) => row['revoked_at'] == null)
        .map(RowMappers.accountWarningFromRow)
        .toList(growable: false);
  }

  Future<List<Map<String, dynamic>>> suspensionContextForCurrentUser() async {
    if (auth.currentUser?.id == null) {
      throw StateError('Sign in to view your suspension details.');
    }
    final result = await rpc.call('my_suspension_context');
    if (result is! List) {
      throw const FormatException('Expected a list from my_suspension_context.');
    }
    return result.map((row) {
      if (row is! Map) {
        throw const FormatException('Invalid suspension context row.');
      }
      return Map<String, dynamic>.from(row);
    }).toList(growable: false);
  }

  Future<bool> requestSuspensionReview({String? message}) async {
    final result = await rpc.call(
      'request_suspension_review',
      params: {'p_message': message},
    );
    return result == true;
  }

  Future<int> unreadNotificationCount() async {
    final result = await rpc.call('unread_notification_count');
    if (result is num) return result.toInt();
    return int.tryParse(result.toString()) ?? 0;
  }

  Future<List<AppNotification>> notificationsForUser(
    String userId, {
    int? limit,
  }) async {
    final signedInId = auth.currentUser?.id;
    if (signedInId == null || signedInId != userId) {
      throw StateError('Notifications can only be read by their owner.');
    }

    final c = client;
    if (c == null) {
      final rows = await _resolvedReader.select(
        'notifications',
        eq: {'user_id': signedInId},
        orderBy: 'created_at',
        ascending: false,
        limit: limit,
      );
      return rows
          .map(RowMappers.notificationFromRow)
          .toList(growable: false);
    }

    final rows = <Map<String, dynamic>>[];
    if (limit != null) {
      final response = await c
          .from('notifications')
          .select()
          .eq('user_id', signedInId)
          .order('created_at', ascending: false)
          .limit(limit);
      rows.addAll(
        (response as List).map(
          (row) => Map<String, dynamic>.from(row as Map),
        ),
      );
    } else {
      const pageSize = 200;
      var offset = 0;
      while (true) {
        final response = await c
            .from('notifications')
            .select()
            .eq('user_id', signedInId)
            .order('created_at', ascending: false)
            .range(offset, offset + pageSize - 1);
        final page = (response as List)
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList(growable: false);
        rows.addAll(page);
        if (page.length < pageSize) break;
        offset += pageSize;
      }
    }
    return rows
        .map(RowMappers.notificationFromRow)
        .toList(growable: false);
  }

  Future<bool> markNotificationRead(String notificationId) async {
    final signedInId = auth.currentUser?.id;
    if (signedInId == null) {
      throw StateError('Sign in before updating notifications.');
    }
    final result = await rpc.call(
      'mark_notification_read',
      params: {'p_notification_id': notificationId},
    );
    return result == true;
  }

  Future<int> markNotificationsRead(Iterable<String> notificationIds) async {
    final signedInId = auth.currentUser?.id;
    if (signedInId == null) {
      throw StateError('Sign in before updating notifications.');
    }
    final ids = notificationIds.toList(growable: false);
    if (ids.isEmpty) return 0;
    final result = await rpc.call(
      'mark_notifications_read',
      params: {'p_notification_ids': ids},
    );
    return (result as num).toInt();
  }

  /// Watches only this account's notification rows; RLS independently enforces
  /// ownership on the database subscription and read query.
  Future<void> Function() listenToNotifications({
    required String userId,
    required String channelKey,
    required void Function() onChange,
  }) {
    final c = client;
    if (c == null) {
      throw StateError('Notification Realtime requires a SupabaseClient.');
    }
    if (auth.currentUser?.id != userId) {
      throw StateError('Notification subscriptions are owner-only.');
    }
    final channel = c
        .channel('tabang:notifications:$channelKey')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'notifications',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'user_id',
            value: userId,
          ),
          callback: (_) => onChange(),
        )
        .subscribe();
    return () async {
      await c.removeChannel(channel);
    };
  }

  Future<List<ActivityEvent>> activityForUser(String userId) async {
    final rows = await _resolvedReader.select(
      'activity_events',
      eq: {'subject_id': userId},
      orderBy: 'created_at',
      ascending: false,
      limit: 6,
    );
    return rows
        .map(RowMappers.activityEventFromRow)
        .toList(growable: false);
  }

  Future<bool> setDonorComponentsLive({
    required String userId,
    required List<BloodComponent> components,
  }) async {
    final result = await rpc.call(
      'set_donor_components',
      params: {
        'p_user_id': userId,
        'p_components': components
            .map((component) => EnumMaps.bloodComponentToDb[component])
            .toList(growable: false),
      },
    );
    return result == true;
  }

  Future<bool> updateDonationWindowLive({
    required String userId,
    required DateTime lastDonationDate,
    required BloodComponent component,
  }) async {
    final result = await rpc.call(
      'update_donation_window',
      params: {
        'p_user_id': userId,
        'p_last_donation_date':
            lastDonationDate.toIso8601String().split('T').first,
        'p_component': EnumMaps.bloodComponentToDb[component],
      },
    );
    return result == true;
  }

  Future<bool> recordDonationLive({
    required String userId,
    required BloodComponent component,
    String? notes,
  }) async {
    final result = await rpc.call(
      'record_donation',
      params: {
        'p_donor_id': userId,
        'p_component': EnumMaps.bloodComponentToDb[component],
        'p_notes': notes,
      },
    );
    return result == true;
  }

  /// Changes the signed-in donor's directory availability and refreshes the
  /// protected donor projection on the server.
  Future<AppUser> setDonorAvailabilityLive(bool isAvailable) async {
    final result = await rpc.call(
      'set_donor_availability',
      params: {'p_is_available': isAvailable},
    );
    return RowMappers.appUserFromRow(
      _singleRpcRow(result, 'set_donor_availability'),
    );
  }

  /// Resets the donor's inactivity timer without changing availability.
  Future<AppUser> markDonorActiveLive() async {
    final result = await rpc.call('touch_last_active');
    return RowMappers.appUserFromRow(
      _singleRpcRow(result, 'touch_last_active'),
    );
  }

  // ------------------------------------------------ RPC wrappers (existing schema)

  Future<bool> verifyRequest(
    String requestId, {
    required String actorId,
    List<String> unitIds = const [],
  }) async {
    final result = await rpc(
      'verify_request',
      params: {'p_request_id': requestId, 'p_unit_ids': unitIds},
    );
    return result == true;
  }

  Future<bool> rejectRequest(
    String requestId, {
    required String actorId,
    required String reason,
  }) async {
    final result = await rpc(
      'reject_request',
      params: {'p_request_id': requestId, 'p_reason': reason},
    );
    return result == true;
  }

  Future<bool> markRequestFulfilled(
    String requestId, {
    required String actorId,
  }) async {
    final result = await rpc(
      'mark_request_fulfilled',
      params: {'p_request_id': requestId},
    );
    return result == true;
  }

  Future<BloodUnit> reserveUnit({
    required String barcode,
    required String userId,
    String? note,
  }) async {
    final result = await rpc(
      'reserve_unit',
      params: {'p_barcode': barcode, 'p_note': note},
    );
    return RowMappers.bloodUnitFromRow(
      (result as List).single as Map<String, dynamic>,
    );
  }

  Future<bool> releaseUnit(String barcode, {required String actorId}) async {
    final result = await rpc('release_unit', params: {'p_barcode': barcode});
    return result == true;
  }

  Future<AccountWarning> warnUser(
    String userId, {
    String? reason,
    String? actorId,
  }) async {
    final result = await rpc(
      'warn_user',
      params: {'p_user_id': userId, 'p_reason': reason},
    );
    return RowMappers.accountWarningFromRow(
      (result as List).single as Map<String, dynamic>,
    );
  }

  Future<bool> setChatMessageFlag({
    required String messageId,
    required ModerationFlag flag,
    String? reason,
  }) async {
    final result = await rpc.call(
      'set_chat_message_flag',
      params: {
        'p_message_id': messageId,
        'p_flag': EnumMaps.moderationFlagToDb[flag],
        'p_reason': reason,
      },
    );
    return result == true;
  }

  Future<bool> setChatThreadMuted({
    required String threadId,
    required bool muted,
  }) async {
    final result = await rpc.call(
      'set_chat_thread_muted',
      params: {'p_thread_id': threadId, 'p_muted': muted},
    );
    return result == true;
  }

  Future<String> submitUserReport({
    required String reportedUserId,
    required String reason,
    String? details,
    String? threadId,
  }) async {
    final result = await rpc.call(
      'submit_user_report',
      params: {
        'p_reported_user_id': reportedUserId,
        'p_reason': reason,
        'p_details': details,
        'p_thread_id': threadId,
      },
    );
    if (result is String && result.isNotEmpty) return result;
    throw const FormatException(
      'Expected a report UUID from submit_user_report.',
    );
  }

  Future<bool> resolveUserReport({
    required String reportId,
    required ReportStatus status,
  }) async {
    final result = await rpc.call(
      'resolve_user_report',
      params: {
        'p_report_id': reportId,
        'p_status': EnumMaps.reportStatusToDb[status],
      },
    );
    return result == true;
  }

  Future<bool> setAccountStatus({
    required String userId,
    required AccountStatus status,
    String? reason,
  }) async {
    final result = await rpc.call(
      'set_account_status',
      params: {
        'p_user_id': userId,
        'p_status': EnumMaps.accountStatusToDb[status],
        'p_reason': reason,
      },
    );
    return result == true;
  }

  Future<bool> markThreadRead(String threadId, String userId) async {
    final result = await rpc(
      'mark_thread_read',
      params: {'p_thread_id': threadId},
    );
    return result == true;
  }

  /// Opens an existing direct conversation or creates one with [otherUserId].
  /// The database derives the initiating user from auth.uid(); callers cannot
  /// create a thread on behalf of another account.
  Future<String> getOrCreateChatThread({
    required String otherUserId,
    String? firstMessage,
  }) async {
    final result = await rpc.call(
      'get_or_create_thread',
      params: {'p_other_user_id': otherUserId, 'p_first_message': firstMessage},
    );
    if (result is String && result.isNotEmpty) return result;
    throw const FormatException(
      'Expected a thread UUID from get_or_create_thread.',
    );
  }

  /// Sends a message through the membership-checked database RPC.
  Future<String> sendChatMessage({
    required String threadId,
    required String text,
    bool asChapter = false,
    String? clientMessageId,
  }) async {
    final result = await rpc.call(
      'send_message',
      params: {
        'p_thread_id': threadId,
        'p_text': text,
        'p_as_chapter': asChapter,
        'p_client_message_id': ?clientMessageId,
      },
    );

    if (result is String && result.isNotEmpty) return result;

    throw const FormatException('Expected a message UUID from send_message.');
  }

  Future<bool> editOwnChatMessage({
    required String messageId,
    required String text,
  }) async {
    final result = await rpc.call(
      'edit_own_chat_message',
      params: {'p_message_id': messageId, 'p_text': text},
    );
    return result == true;
  }

  Future<bool> deleteOwnChatMessage(String messageId) async {
    final result = await rpc.call(
      'delete_own_chat_message',
      params: {'p_message_id': messageId},
    );
    return result == true;
  }

  Future<bool> hideDirectChatThread(String threadId) async {
    final result = await rpc.call(
      'hide_direct_chat_thread',
      params: {'p_thread_id': threadId},
    );
    return result == true;
  }

  Future<int> acknowledgeWarnings(String userId) async {
    final result = await rpc('acknowledge_warnings');
    return (result as num).toInt();
  }

  // ------------------------------------------------- projection reads (3b)

  Future<List<AppUser>> donorDirectory() async {
    final rows = await _resolvedReader.select('donor_directory_public');
    return rows
        .map(RowMappers.donorFromPublicDirectoryRow)
        .toList(growable: false);
  }

  /// Active facilities displayed in the Community map and directory.
  Future<List<Map<String, dynamic>>> facilities() async {
    return _resolvedReader.select(
      'facilities',
      eq: {'is_active': true},
      orderBy: 'name',
      ascending: true,
    );
  }

  /// Full donor eligibility and history, protected by the database's staff
  /// SELECT policy on `donor_directory`.
  Future<List<AppUser>> staffDonorDirectory() async {
    final rows = await _resolvedReader.select('donor_directory');
    return rows
        .map(RowMappers.donorFromInternalDirectoryRow)
        .toList(growable: false);
  }

  Future<List<BloodUnit>> bloodUnitsPublic() async {
    final rows = await _resolvedReader.select('blood_units_public');
    return rows.map(RowMappers.bloodUnitFromPublicRow).toList(growable: false);
  }

  Future<List<BloodUnit>> myReservedUnits(String userId) async {
    final rows = await _resolvedReader.select(
      'blood_units',
      eq: {'reserved_by': userId},
      orderBy: 'reserved_at',
      ascending: false,
    );

    return rows.map(RowMappers.bloodUnitFromRow).toList(growable: false);
  }

  Future<List<BloodRequest>> requestPublic() async {
    return getPublicRequests();
  }

  Future<List<BloodRequest>> myRequests() async {
    return getMyRequests();
  }

  /// Safe public directory of real Supabase profiles available for chat.
  /// The RLS-protected projection table omits private profile and health data.
  Future<List<ChatContact>> chatDirectory() async {
    final result = await rpc.call('chat_directory_for_current_user');
    if (result is! List) {
      throw const FormatException(
        'Expected a list from chat_directory_for_current_user.',
      );
    }
    return result
        .whereType<Map>()
        .map(
          (row) => RowMappers.chatContactFromPublicDirectoryRow(
            Map<String, dynamic>.from(row),
          ),
        )
        .toList(growable: false);
  }

  /// Full profile rows are restricted by profiles RLS and should be used only
  /// by staff-facing flows that require access to those protected fields.
  Future<List<AppUser>> getAllUsers() async {
    final rows = await _resolvedReader.select(
      'profiles',
      orderBy: 'first_name',
    );
    return rows
        .where((row) => row['deleted_at'] == null)
        .map(RowMappers.appUserFromRow)
        .toList(growable: false);
  }

  Future<List<BloodRequest>> getPublicRequests() async {
    final rows = await _resolvedReader.select(
      'request_public',
      orderBy: 'created_at',
    );
    return rows
        .map(RowMappers.bloodRequestFromPublicRow)
        .toList(growable: false);
  }

  Future<List<BloodRequest>> getMyRequests({
    String? authenticatedUserId,
  }) async {
    final uid = authenticatedUserId ?? auth.currentUser?.id;
    if (uid == null || uid.isEmpty || auth.currentUser?.id != uid) {
      return const [];
    }

    final rows = await _resolvedReader.select(
      'requests',
      eq: {'requester_id': uid},
      orderBy: 'created_at',
    );

    // The server query and RLS are authoritative. Keep this exact-ID check as
    // a guard against a misconfigured reader or an account change while the
    // request was in flight; never infer ownership from profile labels.
    if (auth.currentUser?.id != uid) return const [];
    final ownedRows = rows
        .where((row) => row['requester_id'] == uid)
        .toList(growable: false);

    final requests = await Future.wait(
      ownedRows.map((row) async {
        final requestId = row['id'] as String;
        final documents = await requestDocuments(requestId);
        return RowMappers.bloodRequestFromRow(row, documents: documents);
      }),
    );

    if (auth.currentUser?.id != uid) return const [];
    return requests;
  }

  Future<List<RequestDocument>> requestDocuments(String requestId) async {
    final rows = await _resolvedReader.select(
      'request_documents',
      eq: {'request_id': requestId},
    );
    return rows.map(RowMappers.requestDocumentFromRow).toList(growable: false);
  }

  Future<List<RequestResponse>> requestResponses(String requestId) async {
    final rows = await _resolvedReader.select(
      'request_responses',
      eq: {'request_id': requestId},
      orderBy: 'created_at',
    );
    return rows.map(RowMappers.requestResponseFromRow).toList(growable: false);
  }

  /// Returns only responses created by the current authenticated donor.
  Future<List<RequestResponse>> myRequestResponses({
    String? authenticatedUserId,
  }) async {
    final uid = authenticatedUserId ?? auth.currentUser?.id;
    if (uid == null || uid.isEmpty || auth.currentUser?.id != uid) {
      return const [];
    }

    final rows = await _resolvedReader.select(
      'request_responses',
      eq: {'donor_id': uid},
      orderBy: 'created_at',
    );
    if (auth.currentUser?.id != uid) return const [];

    return rows
        .where((row) => row['donor_id'] == uid)
        .map(RowMappers.requestResponseFromRow)
        .toList(growable: false);
  }

  Future<List<BloodRequest>> getAllRequests() async {
    final rows = await _resolvedReader.select(
      'requests',
      orderBy: 'created_at',
    );

    return Future.wait(
      rows.map((row) async {
        final requestId = row['id'] as String;
        final documents = await requestDocuments(requestId);

        return RowMappers.bloodRequestFromRow(row, documents: documents);
      }),
    );
  }

  Future<String> createRequestDocumentSignedUrl(String storagePath) async {
    final supabaseClient = client;

    if (supabaseClient == null) {
      throw StateError('Supabase client is unavailable.');
    }

    return supabaseClient.storage
        .from('request-documents')
        .createSignedUrl(storagePath, 300);
  }

  /// Downloads one private request attachment for an authorized print action.
  /// Supabase Storage still applies its bucket policies to this download.
  Future<Uint8List> downloadRequestDocument(String storagePath) async {
    final supabaseClient = client;
    if (supabaseClient == null) {
      throw StateError('Supabase client is unavailable.');
    }

    return supabaseClient.storage
        .from('request-documents')
        .download(storagePath);
  }

  Future<bool> adminUpdateRequest({
    required BloodRequest request,
    required String patientAlias,
    required BloodType bloodType,
    required BloodComponent component,
    required int unitsNeeded,
    required String hospital,
    required String barangay,
    required RequestUrgency urgency,
    required DateTime? scheduledFor,
    required String? note,
    required bool postToDonorNetwork,
  }) async {
    final result = await rpc.call(
      'admin_update_request',
      params: {
        'p_request_id': request.id,
        'p_patient_alias': patientAlias.trim(),
        'p_blood_type': EnumMaps.bloodTypeToDb[bloodType],
        'p_component': EnumMaps.bloodComponentToDb[component],
        'p_units_needed': unitsNeeded,
        'p_hospital': hospital.trim(),
        'p_barangay': barangay.trim(),
        'p_urgency': EnumMaps.requestUrgencyToDb[urgency],
        'p_scheduled_for': scheduledFor?.toUtc().toIso8601String(),
        'p_note': note?.trim().isEmpty == true ? null : note?.trim(),
        'p_post_to_donor_network': postToDonorNetwork,
      },
    );
    return result == true;
  }

  Future<RequestDocument> replaceRequestDocument({
    required BloodRequest request,
    required String documentKind,
    required String fileName,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
      throw ArgumentError('Choose a non-empty file no larger than 8 MB.');
    }
    if (!const {'application/pdf', 'image/jpeg', 'image/png'}.contains(mimeType)) {
      throw ArgumentError('Choose a PDF, JPG, or PNG document.');
    }
    final kind = EnumMaps.documentKindToDb[documentKind];
    if (kind == null) throw ArgumentError('Unsupported request document type.');

    final supabaseClient = client;
    final uid = auth.currentUser?.id;
    if (supabaseClient == null || uid == null) {
      throw StateError('Sign in to update request documents.');
    }
    final existing = await requestDocuments(request.id);
    final old = existing.where((document) => document.kind == documentKind);
    final oldPath = old.isEmpty ? null : old.first.storagePath;
    final extension = switch (mimeType) {
      'application/pdf' => 'pdf',
      'image/jpeg' => 'jpg',
      'image/png' => 'png',
      _ => 'bin',
    };
    final safeStem = documentKind
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]'), '_');
    final path = '${request.requesterId}/${request.id}/'
        '${safeStem}_${DateTime.now().microsecondsSinceEpoch}.$extension';
    final storage = supabaseClient.storage.from('request-documents');

    await storage.uploadBinary(
      path,
      bytes,
      fileOptions: FileOptions(contentType: mimeType, upsert: false),
    );
    try {
      await rpc.call(
        'staff_replace_request_document',
        params: {
          'p_request_id': request.id,
          'p_kind': kind,
          'p_file_name': fileName,
          'p_storage_path': path,
          'p_mime_type': mimeType,
          'p_size_bytes': bytes.length,
        },
      );
      final refreshed = await requestDocuments(request.id);
      final updated = refreshed.where((document) => document.kind == documentKind);
      if (updated.isEmpty) {
        throw StateError('The request document record was not returned.');
      }
      if (oldPath != null && oldPath != path) {
        try {
          await storage.remove([oldPath]);
        } catch (cleanupError) {
          debugPrint('Could not clean up replaced request document: $cleanupError');
        }
      }
      return updated.first;
    } catch (_) {
      try {
        await storage.remove([path]);
      } catch (cleanupError) {
        debugPrint('Could not clean up failed request document upload: $cleanupError');
      }
      rethrow;
    }
  }

  /// Replaces or adds one of the requester's own documents while the
  /// request is still awaiting chapter review.
  Future<RequestDocument> requesterReplaceRequestDocument({
    required BloodRequest request,
    required String documentKind,
    required String fileName,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
      throw ArgumentError('Choose a non-empty file no larger than 8 MB.');
    }
    if (!const {'application/pdf', 'image/jpeg', 'image/png'}.contains(mimeType)) {
      throw ArgumentError('Choose a PDF, JPG, or PNG document.');
    }
    final kind = EnumMaps.documentKindToDb[documentKind];
    if (kind == null) {
      throw ArgumentError('Unsupported request document type.');
    }

    final supabaseClient = client;
    final uid = auth.currentUser?.id;
    if (supabaseClient == null || uid == null || uid != request.requesterId) {
      throw StateError('Sign in as the requester to update these documents.');
    }

    final existing = await requestDocuments(request.id);
    final previous = existing.where((document) => document.kind == documentKind);
    final oldPath = previous.isEmpty ? null : previous.first.storagePath;
    final extension = switch (mimeType) {
      'application/pdf' => 'pdf',
      'image/jpeg' => 'jpg',
      'image/png' => 'png',
      _ => 'bin',
    };
    final safeStem = documentKind
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]'), '_');
    final path = '$uid/${request.id}/'
        '${safeStem}_${DateTime.now().microsecondsSinceEpoch}.$extension';
    final storage = supabaseClient.storage.from('request-documents');

    await storage.uploadBinary(
      path,
      bytes,
      fileOptions: FileOptions(contentType: mimeType, upsert: false),
    );

    try {
      final result = await rpc.call(
        'requester_replace_request_document',
        params: {
          'p_request_id': request.id,
          'p_kind': kind,
          'p_file_name': fileName,
          'p_storage_path': path,
          'p_mime_type': mimeType,
          'p_size_bytes': bytes.length,
        },
      );
      final updated = RowMappers.requestDocumentFromRow(
        _singleRpcRow(result, 'requester_replace_request_document'),
      );
      if (oldPath != null && oldPath != path) {
        try {
          await storage.remove([oldPath]);
        } catch (cleanupError) {
          debugPrint(
            'Could not clean up replaced requester document: $cleanupError',
          );
        }
      }
      return updated;
    } catch (_) {
      try {
        await storage.remove([path]);
      } catch (cleanupError) {
        debugPrint(
          'Could not clean up failed requester document upload: $cleanupError',
        );
      }
      rethrow;
    }
  }

  /// Removes an optional file from a pending request. The database detaches
  /// its metadata first; Storage RLS then permits only the owner to delete the
  /// now-unattached object.
  Future<bool> removeOwnRequestDocument(RequestDocument document) async {
    final supabaseClient = client;
    final uid = auth.currentUser?.id;
    final documentId = document.id;
    if (supabaseClient == null || uid == null) {
      throw StateError('Sign in to remove a request document.');
    }
    if (documentId == null || documentId.isEmpty) {
      throw StateError('This attachment has no uploaded document record.');
    }
    final result = await rpc.call(
      'requester_remove_request_document',
      params: {'p_document_id': documentId},
    );
    final path = result?.toString();
    if (path == null || path.trim().isEmpty) return false;

    try {
      await supabaseClient.storage.from('request-documents').remove([path]);
    } catch (cleanupError) {
      // The row is already detached. Do not report the removal as failed just
      // because an orphaned private object needs later cleanup.
      debugPrint(
        'Could not clean up removed requester document object: $cleanupError',
      );
    }
    return true;
  }

  Future<List<BloodUnit>> getAllUnits() async {
    final rows = await _resolvedReader.select(
      'blood_units',
      orderBy: 'barcode',
    );
    return rows.map(RowMappers.bloodUnitFromRow).toList(growable: false);
  }

  Future<BloodUnit> addBloodUnit({
    required BloodType bloodType,
    required BloodComponent component,
    required String storageBay,
    DateTime? collectedOn,
    String? barcode,
  }) async {
    final result = await rpc.call(
      'add_blood_unit',
      params: {
        'p_blood_type': EnumMaps.bloodTypeToDb[bloodType],
        'p_component': EnumMaps.bloodComponentToDb[component],
        'p_storage_bay': storageBay.trim(),
        'p_collected_on': (collectedOn ?? DateTime.now())
            .toIso8601String()
            .split('T')
            .first,
        'p_barcode': barcode,
      },
    );
    final row = _singleRow(result, operation: 'blood-unit creation');
    return RowMappers.bloodUnitFromRow(row);
  }

  Future<bool> setBloodUnitStatus(
    String barcode,
    UnitStatus status,
  ) async {
    final result = await rpc.call(
      'set_blood_unit_status',
      params: {
        'p_barcode': barcode,
        'p_status': EnumMaps.unitStatusToDb[status],
      },
    );
    return result == true;
  }

  Future<bool> removeBloodUnit(String barcode) async {
    final result = await rpc.call(
      'remove_blood_unit',
      params: {'p_barcode': barcode},
    );
    return result == true;
  }

  Future<bool> restoreRemovedBloodUnit(
    String barcode, {
    String? newBarcode,
  }) async {
    final result = await rpc.call(
      'restore_removed_blood_unit',
      params: {'p_barcode': barcode, 'p_new_barcode': newBarcode},
    );
    return result == true;
  }

  Future<List<RemovedUnitRecord>> removedBloodUnits() async {
    final result = await rpc.call('list_removed_blood_units');
    if (result is! List) {
      throw const FormatException(
        'Expected rows from list_removed_blood_units.',
      );
    }
    return result
        .map((row) => RowMappers.removedUnitRecordFromRow(
              Map<String, dynamic>.from(row as Map),
            ))
        .toList(growable: false);
  }

  Future<ReadinessTargets> fetchReadinessTargets() async {
    final rows = await _resolvedReader.select(
      'readiness_targets',
      eq: {'id': 1},
      limit: 1,
    );
    if (rows.isEmpty) {
      throw StateError('The chapter readiness targets are not configured.');
    }
    final row = rows.single;
    return ReadinessTargets(
      unitTarget: (row['unit_target'] as num).toInt(),
      donorTarget: (row['donor_target'] as num).toInt(),
      requestPressureCap: (row['request_pressure_cap'] as num).toInt(),
      communityTarget: (row['community_target'] as num).toInt(),
    );
  }

  Future<bool> setReadinessTargetsLive(ReadinessTargets targets) async {
    final result = await rpc.call(
      'set_readiness_targets',
      params: {
        'p_unit': targets.unitTarget,
        'p_donor': targets.donorTarget,
        'p_request_cap': targets.requestPressureCap,
        'p_community': targets.communityTarget,
      },
    );
    return result == true;
  }

  // --------------------------------------------------- seed getters (3c)

  Future<List<RequestResponse>> responses() async {
    final rows = await _resolvedReader.select('request_responses');
    return rows.map(RowMappers.requestResponseFromRow).toList(growable: false);
  }

  /// Opens or reuses a direct conversation for the authenticated account.
  /// The database derives the actor from auth.uid(); caller-supplied IDs are
  /// never trusted for authorization.
  Future<String> getOrCreateThread({
    required String otherUserId,
    String? firstMessage,
  }) async {
    final result = await rpc(
      'get_or_create_thread',
      params: {'p_other_user_id': otherUserId, 'p_first_message': firstMessage},
    );
    return result.toString();
  }

  Future<List<String>> chatThreadIdsFor(String userId) async {
    final memberships = await _resolvedReader.select(
      'chat_thread_members',
      eq: {'user_id': userId},
    );
    return memberships
        .map((row) => row['thread_id'] as String)
        .toSet()
        .toList(growable: false);
  }

  Future<int> unreadChatMessageCount() async {
    final result = await rpc.call('unread_chat_message_count');
    if (result is num) return result.toInt();
    return int.tryParse(result.toString()) ?? 0;
  }

  /// Small hover-preview payload for the Messages navigation badge. This
  /// reads only messages in the signed-in user's memberships and excludes
  /// messages already read by that user.
  Future<List<String>> recentUnreadChatMessagePreviews(
    String userId, {
    int limit = 3,
  }) async {
    if (userId.isEmpty || limit <= 0) return const [];
    final memberships = await _resolvedReader.select(
      'chat_thread_members',
      eq: {'user_id': userId},
    );
    if (memberships.isEmpty) return const [];

    final readAtByThread = <String, DateTime?>{
      for (final membership in memberships)
        membership['thread_id'] as String:
            membership['last_read_at'] == null
                ? null
                : DateTime.tryParse(
                    membership['last_read_at'].toString(),
                  ),
    };
    final threadIds = readAtByThread.keys.toList(growable: false);
    final rows = await _resolvedReader.select(
      'chat_messages',
      inFilter: {'thread_id': threadIds},
      orderBy: 'sent_at',
      ascending: false,
      limit: 40,
    );

    final previews = <String>[];
    for (final row in rows) {
      if (row['deleted_at'] != null || row['sender_id'] == userId) continue;
      final threadId = row['thread_id'] as String;
      final readAt = readAtByThread[threadId];
      final sentAt = DateTime.tryParse(row['sent_at'].toString());
      if (sentAt == null || (readAt != null && !sentAt.isAfter(readAt))) {
        continue;
      }
      final sender = (row['sender_alias_snapshot'] as String? ?? '').trim();
      final message = (row['text'] as String? ?? '').trim();
      if (message.isEmpty) continue;
      final snippet = message.length > 90
          ? '${message.substring(0, 87)}…'
          : message;
      previews.add('${sender.isEmpty ? 'New message' : sender}: $snippet');
      if (previews.length >= limit) break;
    }
    return List.unmodifiable(previews);
  }

  Future<List<ChatThread>> threadsFor(String userId) async {
    final memberships = await _resolvedReader.select(
      'chat_thread_members',
      eq: {'user_id': userId},
    );
    final threadIds = memberships
        .map((membership) => membership['thread_id'] as String)
        .toSet()
        .toList(growable: false);
    if (threadIds.isEmpty) return const [];

    // Fetch all thread data in three batched reads instead of issuing three
    // sequential requests per conversation. IDs come only from this user's
    // memberships, preserving the existing RLS boundary.
    final snapshots = await Future.wait([
      _resolvedReader.select(
        'chat_threads',
        inFilter: {'id': threadIds},
      ),
      _resolvedReader.select(
        'chat_thread_members',
        inFilter: {'thread_id': threadIds},
      ),
      _resolvedReader.select(
        'chat_messages',
        inFilter: {'thread_id': threadIds},
        orderBy: 'sent_at',
        ascending: true,
      ),
    ]);

    final membersByThread = <String, List<Map<String, dynamic>>>{};
    final messagesByThread = <String, List<Map<String, dynamic>>>{};
    for (final member in snapshots[1]) {
      final threadId = member['thread_id'] as String;
      (membersByThread[threadId] ??= <Map<String, dynamic>>[]).add(member);
    }
    for (final message in snapshots[2]) {
      if (message['deleted_at'] != null) continue;
      final threadId = message['thread_id'] as String;
      (messagesByThread[threadId] ??= <Map<String, dynamic>>[]).add(message);
    }

    return snapshots[0]
        .map((header) {
          final threadId = header['id'] as String;
          return RowMappers.chatThreadFromRows(
            threadRow: header,
            members: membersByThread[threadId] ?? const [],
            messages: messagesByThread[threadId] ?? const [],
          );
        })
        .toList(growable: false);
  }

  /// Loads one authorized conversation snapshot for Realtime updates.
  /// This prevents a new message in one thread from refetching every other
  /// conversation and all of their message history.
  Future<ChatThread?> threadFor(String threadId) async {
    final headerRows = await _resolvedReader.select(
      'chat_threads',
      eq: {'id': threadId},
    );
    if (headerRows.isEmpty) return null;

    final snapshots = await Future.wait([
      _resolvedReader.select(
        'chat_thread_members',
        eq: {'thread_id': threadId},
      ),
      _resolvedReader.select(
        'chat_messages',
        eq: {'thread_id': threadId},
        orderBy: 'sent_at',
        ascending: true,
      ),
    ]);
    final messages = snapshots[1]
        .where((message) => message['deleted_at'] == null)
        .toList(growable: false);

    return RowMappers.chatThreadFromRows(
      threadRow: headerRows.single,
      members: snapshots[0],
      messages: messages,
    );
  }

  Future<String> ensureStaffRoom() async {
    final result = await rpc.call('ensure_staff_room');
    if (result is String && result.isNotEmpty) return result;
    throw const FormatException(
      'Expected a staff-room UUID from ensure_staff_room.',
    );
  }

  Future<List<ChatThread>> moderationThreads() async {
    final headers = await _resolvedReader.select(
      'chat_threads',
      orderBy: 'updated_at',
    );
    if (headers.isEmpty) return const [];

    final memberRows = await _resolvedReader.select('chat_thread_members');
    final messageRows = await _resolvedReader.select(
      'chat_messages',
      orderBy: 'sent_at',
      ascending: true,
    );
    final membersByThread = <String, List<Map<String, dynamic>>>{};
    final messagesByThread = <String, List<Map<String, dynamic>>>{};

    for (final member in memberRows) {
      final threadId = member['thread_id'] as String;
      (membersByThread[threadId] ??= <Map<String, dynamic>>[]).add(member);
    }
    for (final message in messageRows) {
      if (message['deleted_at'] != null) continue;
      final threadId = message['thread_id'] as String;
      (messagesByThread[threadId] ??= <Map<String, dynamic>>[]).add(message);
    }

    return headers
        .map((header) {
          final id = header['id'] as String;
          return RowMappers.chatThreadFromRows(
            threadRow: header,
            members: membersByThread[id] ?? const [],
            messages: messagesByThread[id] ?? const [],
          );
        })
        .toList(growable: false);
  }

  Future<List<UserReport>> moderationReports() async {
    final rows = await _resolvedReader.select(
      'user_reports',
      orderBy: 'created_at',
    );
    return rows
        .map(RowMappers.userReportFromRow)
        .toList(growable: false);
  }

  Future<ChatThread?> staffRoom() async {
    await ensureStaffRoom();
    await rpc.call('sync_staff_support_memberships');
    final headerRows = await _resolvedReader.select(
      'chat_threads',
      eq: {'legacy_id': 'STAFF-ROOM'},
    );
    if (headerRows.isEmpty) return null;
    final id = headerRows.single['id'] as String;
    final memberRows = await _resolvedReader.select(
      'chat_thread_members',
      eq: {'thread_id': id},
    );
    final messageRows = await _resolvedReader.select(
      'chat_messages',
      eq: {'thread_id': id},
      orderBy: 'sent_at',
      ascending: true,
    );
    return RowMappers.chatThreadFromRows(
      threadRow: headerRows.single,
      members: memberRows,
      messages: messageRows
          .where((message) => message['deleted_at'] == null)
          .toList(growable: false),
    );
  }

  Future<List<BloodDrive>> drives() async {
    final rows = await _resolvedReader.select(
      'blood_drives_public',
      orderBy: 'starts_at',
      ascending: true,
    );
    return rows.map(RowMappers.bloodDriveFromRow).toList(growable: false);
  }

  /// Returns public drive-interest counts and the signed-in user's own state.
  /// Counts are exposed as an aggregate; individual donor identities remain
  /// protected by the drive_interests RLS policy.
  Future<List<Map<String, dynamic>>> driveInterestSummary() async {
    final result = await rpc.call('drive_interest_summary');
    if (result is! List) {
      throw const FormatException(
        'Expected a list from drive_interest_summary.',
      );
    }
    return result
        .map((row) {
          if (row is! Map) {
            throw const FormatException(
              'Invalid row from drive_interest_summary.',
            );
          }
          return Map<String, dynamic>.from(row);
        })
        .toList(growable: false);
  }

  /// Atomically joins or leaves a public blood drive through an authenticated
  /// RPC. Returns true when joined and false when the interest was removed.
  Future<bool> toggleDriveInterestLive(String driveId) async {
    final result = await rpc.call(
      'toggle_drive_interest',
      params: {'p_drive_id': driveId},
    );
    if (result is bool) return result;
    throw const FormatException(
      'Expected a boolean from toggle_drive_interest.',
    );
  }

  Future<List<BloodDrive>> allDrives() async {
    return _staffDrives(null);
  }

  Future<List<BloodDrive>> pendingDrives() async {
    return _staffDrives('pending');
  }

  Future<List<BloodDrive>> cancelledDrives() async {
    return _staffDrives('cancelled');
  }

  Future<List<BloodDrive>> _staffDrives(String? approval) async {
    final result = await rpc(
      'staff_blood_drives',
      params: {'p_approval': approval},
    );
    if (result is! List) {
      throw const FormatException('Expected rows from staff_blood_drives.');
    }
    return result
        .map(
          (row) => RowMappers.bloodDriveFromRow(
            Map<String, dynamic>.from(row as Map),
          ),
        )
        .toList(growable: false);
  }

  Future<List<ContentItem>> content() async {
    final rows = await _resolvedReader.select(
      'content_items',
      eq: {'is_published': true},
      orderBy: 'legacy_id',
      ascending: true,
    );
    return rows.map(RowMappers.contentItemFromRow).toList(growable: false);
  }

  Future<List<ActivityEvent>> activityLog() async {
    final rows = await _resolvedReader.select(
      'activity_events',
      orderBy: 'created_at',
    );
    return rows.map(RowMappers.activityEventFromRow).toList(growable: false);
  }

  Future<List<ActivityEvent>> recentActivity({int limit = 12}) async {
    final rows = await _resolvedReader.select(
      'activity_events',
      orderBy: 'created_at',
      limit: limit,
    );
    return rows.map(RowMappers.activityEventFromRow).toList(growable: false);
  }

  Future<AnalyticsSummary?> summary() async {
    final rows = await _resolvedReader.select('chapter_metrics', eq: {'id': 1});
    if (rows.isEmpty) return null;
    return RowMappers.analyticsSummaryFromRow(rows.single);
  }

  Future<List<BloodTypeStat>> bloodTypeStats() async {
    final rows = await _resolvedReader.select('blood_type_stats');
    return rows.map(RowMappers.bloodTypeStatFromRow).toList(growable: false);
  }

  Future<List<BarangayStat>> barangayStats() async {
    final rows = await _resolvedReader.select(
      'barangay_stats',
      orderBy: 'donation_count',
    );
    return rows.map(RowMappers.barangayStatFromRow).toList(growable: false);
  }

  Future<List<BloodUnit>> expiringSoon({int days = 7}) async {
    final rows = await _resolvedReader.select('expiring_soon');
    return rows.map(RowMappers.bloodUnitFromPublicRow).toList(growable: false);
  }

  Future<List<BloodType>> criticalShortageTypes() async {
    final rows = await _resolvedReader.select('critical_shortage_types');
    return rows
        .map((r) => RowMappers.bloodTypeFromCode(r['blood_type'] as String))
        .whereType<BloodType>()
        .toList(growable: false);
  }

  // ----------------------------- not yet in schema — throws loudly

  Never _missing(String rpcName) => throw UnimplementedError(
    'TODO: RPC "$rpcName" not yet in docs/backend/supabase_schema.sql — '
    'see docs/backend/TABANG_Backend_Guide.xlsx',
  );

  List<AppUser> get users => _missing('profiles (list)');
  List<BloodUnit> get units => _missing('blood_units (list)');
  List<BloodRequest> get requests => _missing('requests (list)');
  List<ChatThread> get threads => _missing('chat_threads (list)');
  List<UserReport> get reports => _missing('user_reports (list)');
  List<DonorApplication> get donorApplications =>
      _missing('donor_applications (list)');
  List<DonorApplication> get openDonorApplications =>
      _missing('donor_applications (open)');
  List<RemovedUnitRecord> get removedUnits =>
      _missing('inventory_removals (list)');
  ReadinessTargets get readinessTargets => _missing('readiness_targets');

  List<BloodRequest> get openRequests => _missing('requests (open)');
  List<BloodRequest> get donorNetworkRequests =>
      _missing('requests (donor_network)');
  List<BloodRequest> get communityRequests => _missing('request_public');
  List<BloodRequest> get staffRequestQueue => _missing('requests (staff)');
  List<BloodRequest> get scheduledRequests => _missing('requests (scheduled)');
  List<BloodRequest> get pendingScheduledRequests =>
      _missing('requests (pending slot)');
  List<BloodUnit> get availableUnits => _missing('blood_units_public');
  List<AppUser> get eligibleDonors => _missing('donor_directory');
  List<AppUser> get donors => _missing('profiles (donors)');
  AppUser? userById(String id) => _missing('profiles (by id)');
  AppUser? userByEmail(String email) => _missing('profiles (by email)');

  List<AppUser> eligibleDonorsFor({BloodComponent? component}) =>
      _missing('donor_directory');
  List<AppUser> findDonors({
    BloodType? bloodType,
    String? barangay,
    bool onlyEligible = true,
    BloodComponent? component,
    BloodType? compatibleWith,
  }) => _missing('donor_directory');
  Map<String, int> donorCountsByBarangay({
    BloodType? bloodType,
    BloodComponent? component,
  }) => _missing('donor_counts_by_barangay view');
  Map<String, int> openRequestsByBarangay() =>
      _missing('open_requests_by_barangay view');
  Map<String, int> pendingApplicationsByBarangay() =>
      _missing('pending_applications_by_barangay view');
  List<BloodRequest> openRequestsIn(String barangay) => _missing('requests');
  int unitsOfType(BloodType type) => _missing('blood_units_public');
  List<BloodUnit> compatibleUnitsFor({
    required BloodType recipientType,
    required BloodComponent component,
    DateTime? now,
  }) => _missing('blood_units_public');
  List<AppUser> compatibleDonorsForRequest(BloodRequest request) =>
      _missing('donor_directory');
  List<BloodRequest> prioritizedRequests(Iterable<BloodRequest> requests) =>
      _missing('request_public (sort)');
  List<RequestResponse> responsesFor(String requestId) =>
      _missing('request_responses (by request)');
  RequestResponse? responseForDonor(String requestId, String donorId) =>
      _missing('request_responses (by donor)');
  ChatThread? threadBetween(String a, String b) => _missing('chat_threads');
  List<BloodUnit> reservedUnitsFor(String userId) => _missing('blood_units');
  bool isBlocked(String blockerId, String blockedId) => _missing('user_blocks');
  bool isBlockedBetween(String a, String b) => _missing('user_blocks');
  bool canBlock(String blockerId, String blockedId) => _missing('user_blocks');

  void addListener(void Function() fn) => _missing('realtime subscriptions');
  void removeListener(void Function() fn) => _missing('realtime subscriptions');

  void signIn(AppUser user) => _missing('signInWithPassword');
  void signOutSync() => _missing('signOut (sync)');
  void markActive(String userId) => _missing('touch_last_active');
  AppUser register({
    required String firstName,
    String? middleName,
    required String lastName,
    required String alias,
    required String email,
    required String phone,
    required String barangay,
    required UserRole role,
    BloodType? bloodType,
    DateTime? birthDate,
    double? weightKg,
  }) => _missing('create_profile (trigger)');
  bool isAliasTaken(String alias, {String? exceptUserId}) =>
      _missing('profiles (alias)');
  void completeOnboarding(String userId) => _missing('update_own_profile');
  void updateUser(AppUser updated) => _missing('update_own_profile');
  bool upgradeToDonor({
    required String userId,
    required BloodType? bloodType,
    required DateTime birthDate,
    required double weightKg,
  }) => _missing('submit_donor_application');
  void setDonorAvailability(String userId, bool isAvailable) =>
      _missing('update_own_profile');
  bool setDonorComponents(
    String userId, {
    required List<BloodComponent> components,
    required String actorId,
  }) => _missing('set_donor_components');
  void recordDonation(
    String userId, {
    DateTime? at,
    BloodComponent? component,
  }) => _missing('record_donation');
  void updateDonationWindow(
    String userId, {
    required DateTime lastDonationDate,
    BloodComponent? component,
  }) => _missing('record_donation (correction)');
  void setUserStatus(String userId, AccountStatus status, {String? reason}) =>
      _missing('set_account_status');

  Future<bool> adminUpdateProfile(AppUser user) async {
    final result = await rpc(
      'admin_update_profile',
      params: {
        'p_user_id': user.id,
        'p_first_name': user.firstName,
        'p_middle_name': user.middleName,
        'p_last_name': user.lastName,
        'p_alias': user.alias,
        'p_phone': user.phone,
        'p_barangay': user.barangay,
        'p_blood_type': user.bloodType == null
            ? null
            : EnumMaps.bloodTypeToDb[user.bloodType],
        'p_birth_date': user.birthDate?.toIso8601String().split('T').first,
        'p_weight_kg': user.weightKg,
      },
    );

    return result == true;
  }

  Future<bool> verifyDonorCard(String userId) async {
    final result = await rpc(
      'verify_donor_card',
      params: {'p_user_id': userId},
    );
    if (result is! bool) {
      throw const FormatException('Expected boolean from verify_donor_card.');
    }
    return result;
  }

  Future<bool> unverifyDonorCard(String userId) async {
    final result = await rpc(
      'unverify_donor_card',
      params: {'p_user_id': userId},
    );
    if (result is! bool) {
      throw const FormatException('Expected boolean from unverify_donor_card.');
    }
    return result;
  }

  void verifyUser(String userId) => _missing('verify_donor_card');
  bool unverifyUser(String userId) => _missing('unverify_donor_card');
  DonorApplication? submitDonorApplication({
    required String userId,
    required bool hasExistingCard,
    String? cardNumber,
    BloodType? bloodType,
    DateTime? birthDate,
    double? weightKg,
    DateTime? preferredVisit,
    String? note,
  }) => _missing('submit_donor_application');
  void setDonorApplicationStatus(
    String userId,
    DonorApplicationStatus status, {
    String? note,
    List<String>? requestedDocuments,
  }) => _missing('decide_donor_application');
  bool isInterestedInDrive(String driveId, String userId) =>
      _missing('drive_interests');
  bool toggleDriveInterest(String driveId, String userId) =>
      _missing('drive_interests');
  int driveInterestCount(String driveId) => _missing('drive_interests');
  Future<BloodDrive> proposeBloodDrive({
    required String title,
    required String venue,
    required String barangay,
    required DateTime startsAt,
    required DateTime endsAt,
    required int expectedDonors,
    double? lat,
    double? lng,
    String? note,
    String? description,
  }) async {
    final result = await rpc.call(
      'propose_drive_with_description',
      params: {
        'p_title': title,
        'p_venue': venue,
        'p_barangay': barangay,
        'p_starts_at': startsAt.toUtc().toIso8601String(),
        'p_ends_at': endsAt.toUtc().toIso8601String(),
        'p_expected_donors': expectedDonors,
        'p_lat': lat,
        'p_lng': lng,
        'p_note': note,
        'p_description': description,
      },
    );
    return _bloodDriveFromRpcResult(result, 'propose_drive_with_description');
  }

  Future<BloodDrive> updateBloodDriveDescription({
    required String driveId,
    required String? description,
  }) async {
    final result = await rpc.call(
      'update_blood_drive_description',
      params: {
        'p_drive_id': driveId,
        'p_description': description,
      },
    );
    return _bloodDriveFromRpcResult(result, 'update_blood_drive_description');
  }

  Future<BloodDrive> withdrawDriveProposal(String driveId) =>
      _undoDriveRpc(driveId, 'withdraw');

  /// Uploads a staff/admin-selected event thumbnail to its drive folder.
  /// Storage policies and the attachment RPC independently verify that the
  /// caller is active chapter staff or a system administrator.
  Future<String> uploadBloodDriveThumbnail({
    required String driveId,
    required Uint8List bytes,
    required String extension,
  }) async {
    final supabaseClient = client;
    if (supabaseClient == null) {
      throw StateError('Supabase client is unavailable.');
    }
    if (auth.currentUser == null) {
      throw StateError('Sign in before uploading a drive thumbnail.');
    }
    if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) {
      throw ArgumentError(
        'The drive thumbnail must be between 1 byte and 5 MB.',
      );
    }

    final normalizedExtension = extension.toLowerCase().replaceFirst('.', '');
    final contentType = switch (normalizedExtension) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'webp' => 'image/webp',
      _ => throw ArgumentError('Choose a JPG, PNG, or WebP image.'),
    };
    final objectPath =
        '$driveId/${DateTime.now().microsecondsSinceEpoch}.$normalizedExtension';
    await supabaseClient.storage
        .from('blood-drive-thumbnails')
        .uploadBinary(
          objectPath,
          bytes,
          fileOptions: FileOptions(contentType: contentType, upsert: false),
        );
    // Prefix the bucket name in photo_path so TabangPhoto can resolve the
    // correct public bucket without changing the existing avatar convention.
    return 'blood-drive-thumbnails/$objectPath';
  }

  /// Persists a staff/admin-selected thumbnail on an existing drive.
  Future<BloodDrive> setBloodDriveThumbnail({
    required String driveId,
    required String photoPath,
  }) async {
    final result = await rpc.call(
      'set_blood_drive_thumbnail',
      params: {
        'p_drive_id': driveId,
        'p_photo_path': photoPath,
      },
    );
    return _bloodDriveFromRpcResult(result, 'set_blood_drive_thumbnail');
  }

  /// Public URL for a drive thumbnail stored in the public chapter bucket.
  String? bloodDriveThumbnailUrl(String? photoPath) {
    final path = photoPath?.trim();
    if (path == null || path.isEmpty) return null;
    if (path.startsWith('https://') || path.startsWith('http://')) return path;
    const prefix = 'blood-drive-thumbnails/';
    if (!path.startsWith(prefix)) return null;
    final supabaseClient = client;
    if (supabaseClient == null) return null;
    return supabaseClient.storage
        .from('blood-drive-thumbnails')
        .getPublicUrl(path.substring(prefix.length));
  }

  /// Removes an upload when the subsequent approval RPC fails or a thumbnail
  /// has been successfully replaced/cleared.
  Future<void> removeBloodDriveThumbnail(String photoPath) async {
    final supabaseClient = client;
    if (supabaseClient == null) {
      throw StateError('Supabase client is unavailable.');
    }
    const prefix = 'blood-drive-thumbnails/';
    if (!photoPath.startsWith(prefix)) {
      throw ArgumentError('Invalid blood-drive thumbnail path.');
    }
    await supabaseClient.storage
        .from('blood-drive-thumbnails')
        .remove([photoPath.substring(prefix.length)]);
  }

  Future<bool> clearBloodDriveThumbnail(String driveId) async {
    final result = await rpc.call(
      'clear_blood_drive_thumbnail',
      params: {'p_drive_id': driveId},
    );
    return result == true;
  }

  Future<BloodDrive> approveDrive(
    String driveId, {
    String? photoPath,
  }) async {
    final result = await rpc.call(
      'approve_drive_with_thumbnail',
      params: {
        'p_drive_id': driveId,
        'p_photo_path': photoPath,
      },
    );
    return _bloodDriveFromRpcResult(result, 'approve_drive_with_thumbnail');
  }

  Future<BloodDrive> undoDriveApproval(String driveId) =>
      _undoDriveRpc(driveId, 'approval');

  Future<BloodDrive> rejectDriveProposal(String driveId, {String? reason}) =>
      _decideDriveRpc(driveId, 'reject', reason: reason);

  Future<BloodDrive> undoDriveRejection(String driveId) =>
      _undoDriveRpc(driveId, 'rejection');

  Future<BloodDrive> cancelBloodDrive(String driveId, {String? reason}) =>
      _decideDriveRpc(driveId, 'cancel', reason: reason);

  Future<BloodDrive> undoDriveCancellation(String driveId) =>
      _undoDriveRpc(driveId, 'cancellation');

  Future<BloodDrive> _decideDriveRpc(
    String driveId,
    String decision, {
    String? reason,
  }) async {
    final result = await rpc.call(
      'decide_drive',
      params: {
        'p_drive_id': driveId,
        'p_decision': decision,
        'p_reason': reason,
      },
    );
    return _bloodDriveFromRpcResult(result, 'decide_drive');
  }

  Future<BloodDrive> _undoDriveRpc(String driveId, String action) async {
    final result = await rpc.call(
      'undo_drive',
      params: {'p_drive_id': driveId, 'p_action': action},
    );
    return _bloodDriveFromRpcResult(result, 'undo_drive');
  }

  BloodDrive _bloodDriveFromRpcResult(Object? result, String rpcName) {
    late final Map<String, dynamic> row;
    if (result is Map) {
      row = Map<String, dynamic>.from(result);
    } else if (result is List && result.length == 1 && result.single is Map) {
      row = Map<String, dynamic>.from(result.single as Map);
    } else {
      throw FormatException('Expected one blood drive row from $rpcName.');
    }
    return RowMappers.bloodDriveFromRow(row);
  }

  List<AccountWarning> warningsFor(String userId) =>
      _missing('account_warnings');
  List<AccountWarning> unacknowledgedWarningsFor(String userId) =>
      _missing('account_warnings (unacked)');
  void acknowledgeWarningsSync(String userId) =>
      _missing('acknowledge_warnings');
  bool revokeWarning(String userId, {String? warningId, String? actorId}) =>
      _missing('revoke_warning');
  bool isWithinBloodBankSchedule(DateTime slot, {DateTime? now}) =>
      _missing('chapter_settings (schedule)');
  List<DateTime> bloodBankSlots({int days = 21, DateTime? now}) =>
      _missing('chapter_settings (slots)');

  /// Returns the number of compatible, available units.
  Future<int> compatibleAvailableUnitCount({
    required BloodType recipientType,
    required BloodComponent component,
  }) async {
    final result = await rpc.call(
      'get_request_stock_count',
      params: {
        'p_blood_type': EnumMaps.bloodTypeToDb[recipientType],
        'p_component': EnumMaps.bloodComponentToDb[component],
      },
    );

    if (result is num) return result.toInt();
    if (result is String) {
      final count = int.tryParse(result);
      if (count != null) return count;
    }

    throw const FormatException('Invalid stock count returned by Supabase.');
  }

  /// Uploads request documents and creates the request through one RPC.
  /// The database determines the request source and requester identity.
  Future<BloodRequest> submitBloodRequest({
    required String patientAlias,
    required BloodType bloodType,
    required BloodComponent component,
    required int unitsNeeded,
    required String hospital,
    required String barangay,
    required RequestUrgency urgency,
    required List<RequestDocument> documents,
    required DateTime scheduledFor,
    required bool postToDonorNetwork,
    String? note,
  }) async {
    final uid = auth.currentUser?.id;
    if (uid == null) {
      throw StateError('You must be signed in to submit a request.');
    }

    final storage = _resolvedRequestDocumentStorage;

    if (unitsNeeded < 1 || unitsNeeded > 20) {
      throw ArgumentError('Units must be between 1 and 20.');
    }

    final requestId = _newRequestUuid();
    final uploadedPaths = <String>[];

    try {
      final documentPayload = <Map<String, dynamic>>[];

      for (final document in documents) {
        final bytes = document.bytes;
        if (bytes == null || bytes.isEmpty) {
          throw ArgumentError(
            'The attachment "${document.fileName}" has no file data.',
          );
        }

        if (bytes.length > 8 * 1024 * 1024) {
          throw ArgumentError('Attachments cannot exceed 8 MB.');
        }

        final kind = EnumMaps.documentKindToDb[document.kind];
        if (kind == null) {
          throw ArgumentError('Unknown document type: ${document.kind}');
        }

        final extension = document.fileName.split('.').last.toLowerCase();

        final mimeType = switch (extension) {
          'pdf' => 'application/pdf',
          'jpg' || 'jpeg' => 'image/jpeg',
          'png' => 'image/png',
          _ => throw ArgumentError('Unsupported file type: $extension'),
        };

        final storagePath = '$uid/$requestId/$kind.$extension';

        // Track the attempted path before upload returns so a network timeout
        // after Storage accepted the object can still clean it up.
        uploadedPaths.add(storagePath);
        await storage.uploadBinary(storagePath, bytes, contentType: mimeType);

        documentPayload.add({
          'kind': kind,
          'file_name': document.fileName,
          'storage_path': storagePath,
          'mime_type': mimeType,
          'size_bytes': bytes.length,
        });
      }

      final result = await rpc.call(
        'submit_request',
        params: RowMappers.bloodRequestSubmitParams(
          requestId: requestId,
          patientAlias: patientAlias,
          bloodType: bloodType,
          component: component,
          unitsNeeded: unitsNeeded,
          hospital: hospital,
          barangay: barangay,
          urgency: urgency,
          note: note,
          scheduledFor: scheduledFor,
          postToDonorNetwork: postToDonorNetwork,
          documents: documentPayload,
        ),
      );

      final row = _singleRow(result, operation: 'request submission');
      if (row['id'] != requestId || row['requester_id'] != uid) {
        throw const FormatException(
          'Supabase returned a request for a different requester or ID.',
        );
      }

      return RowMappers.bloodRequestFromRow(row);
    } catch (_) {
      // The additive Storage policy permits removal only from this user's
      // folder and only while no request_documents row references the object.
      if (uploadedPaths.isNotEmpty) {
        try {
          await storage.remove(uploadedPaths);
        } catch (_) {
          // Preserve the original submission error.
        }
      }

      rethrow;
    }
  }

  /// Updates an owned request before chapter review. The server keeps
  /// uploaded documents and derives the source from current compatible stock.
  Future<bool> updateRequesterBloodRequest({
    required String requestId,
    required String patientAlias,
    required BloodType bloodType,
    required BloodComponent component,
    required int unitsNeeded,
    required String hospital,
    required String barangay,
    required RequestUrgency urgency,
    required DateTime scheduledFor,
    required bool postToDonorNetwork,
    String? note,
  }) async {
    if (auth.currentUser?.id == null) {
      throw StateError('Sign in before editing your request.');
    }
    final result = await rpc.call(
      'requester_update_request',
      params: {
        'p_request_id': requestId,
        'p_patient_alias': patientAlias.trim(),
        'p_blood_type': EnumMaps.bloodTypeToDb[bloodType],
        'p_component': EnumMaps.bloodComponentToDb[component],
        'p_units_needed': unitsNeeded,
        'p_hospital': hospital,
        'p_barangay': barangay,
        'p_urgency': EnumMaps.requestUrgencyToDb[urgency],
        'p_scheduled_for': scheduledFor.toUtc().toIso8601String(),
        'p_note': note?.trim().isEmpty ?? true ? null : note!.trim(),
        'p_post_to_donor_network': postToDonorNetwork,
      },
    );
    return result == true;
  }

  String _newRequestUuid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));

    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;

    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();

    return '${hex.substring(0, 8)}-'
        '${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }

  /// Creates the authenticated donor's pending response. Neither the donor
  /// identity nor a caller-selected response status is sent to Postgres.
  Future<RequestResponse> respondToRequest({
    required String requestId,
    String? message,
  }) async {
    final uid = auth.currentUser?.id;
    if (uid == null || uid.isEmpty) {
      throw StateError('You must be signed in to respond to a request.');
    }

    final result = await rpc.call(
      'respond_to_request',
      params: {
        'p_request_id': requestId,
        'p_message': message?.trim().isEmpty ?? true ? null : message!.trim(),
      },
    );
    final row = _singleRow(result, operation: 'donor response');
    final response = RowMappers.requestResponseFromRow(row);
    if (response.requestId != requestId || response.donorId != uid) {
      throw const FormatException(
        'Supabase returned a response for a different request or donor.',
      );
    }
    return response;
  }

  /// Cancels a request as its owner or an authorized staff member. The server
  /// derives the actor from auth.uid() and performs the state transition.
  Future<bool> cancelRequest(String requestId) async {
    if (auth.currentUser?.id == null) {
      throw StateError('You must be signed in to cancel a request.');
    }
    final result = await rpc.call(
      'cancel_request',
      params: {'p_request_id': requestId},
    );
    return result == true;
  }

  Map<String, dynamic> _singleRow(Object? result, {required String operation}) {
    if (result is Map) return Map<String, dynamic>.from(result);
    if (result is List && result.length == 1 && result.single is Map) {
      return Map<String, dynamic>.from(result.single as Map);
    }
    throw FormatException('Supabase returned an invalid $operation response.');
  }

  Future<bool> undoRejectRequest(
    String requestId, {
    required String actorId,
  }) async {
    final result = await rpc.call(
      'undo_reject_request',
      params: {'p_request_id': requestId},
    );
    return result == true;
  }
  bool revertRequestVerification(String requestId, {required String actorId}) =>
      _missing('undo_request_review');
  RequestResponse? commitmentForDonor(
    String donorId, {
    String? excludingRequestId,
  }) => _missing('request_responses (commitment)');
  BloodRequest? activeCommitmentFor(String donorId) =>
      _missing('request_responses (commitment)');
  ChatThread? selectResponse({
    required String responseId,
    required String selectedById,
  }) => _missing('select_donor_response');
  bool reopenFulfilledRequest(String requestId, {required String actorId}) =>
      _missing('reopen_request');
  bool cancelReservation({required String barcode, required String userId}) =>
      _missing('release_unit');
  ChatThread? startConversation({
    required String initiatorId,
    required String otherId,
    String? firstMessage,
  }) => _missing('get_or_create_thread');
  ChatThread? ensureChapterThread(String userId, {String? welcome}) =>
      _missing('get_or_create_thread (chapter)');
  void postChapterNotice(String userId, String text) =>
      _missing('send_message (chapter)');
  ChatThread? sendStaffFeedback({
    required String userId,
    required String category,
    required String message,
  }) => _missing('send_message (feedback)');
  bool hasReciprocalChat(String a, String b) => _missing('chat_messages');
  void sendMessage(
    String threadId,
    String senderId,
    String text, {
    bool asChapter = false,
  }) => _missing('send_message');
  int unreadMessageCountFor(String userId) =>
      _missing('thread_unread_counts view');
  int unreadThreadCountFor(String userId) =>
      _missing('thread_unread_counts view');
  int tabActivityCount(String userId, String tab) =>
      _missing('activity_events + profile_tab_seen');
  void markTabSeen(String userId, String tab) => _missing('profile_tab_seen');
  void flagMessage(String threadId, String messageId, ModerationFlag flag) =>
      _missing('chat_messages (flag)');
  void setThreadMuted(String threadId, bool muted) =>
      _missing('chat_threads (mute)');
  bool requestIdentityReveal(String threadId, String requesterId) =>
      _missing('request_identity_reveal');
  bool acceptIdentityReveal(String threadId, String accepterId) =>
      _missing('accept_identity_reveal');
  bool declineIdentityReveal(String threadId, String declinerId) =>
      _missing('decline_identity_reveal');
  UserReport submitReport({
    required String reporterId,
    required String reportedUserId,
    required String reason,
    String? details,
    String? threadId,
  }) => _missing('submit_report');
  List<ActivityEvent> activityFor(String userId) =>
      _missing('activity_events (by subject)');
  void logProfileActivity({
    required String userId,
    required ActivityKind kind,
    required String summary,
  }) => _missing('update_own_profile (activity)');
  bool resolveReport(String reportId, ReportStatus status) =>
      _missing('resolve_report');
  bool blockUser(String blockerId, String blockedId) => _missing('block_user');
  bool unblockUser(String blockerId, String blockedId) =>
      _missing('unblock_user');
  bool setReadinessTargets(
    ReadinessTargets targets, {
    required String actorId,
  }) => _missing('set_readiness_targets');
  bool resetReadinessTargets({required String actorId}) =>
      _missing('set_readiness_targets (defaults)');
  void resetForTesting() => _missing('not applicable to Supabase');
  String displayNameFor(ChatThread thread, String? selfId) =>
      _missing('chat_thread_members');
  bool isChapterAccount(String? userId) => _missing('chapter_settings');
  bool isChapterThread(ChatThread thread) => _missing('chat_thread_members');
  bool get isChapterConfigured => _missing('chapter_settings');
  int get warningSuspensionThreshold => _missing('chapter_settings');
  String get chapterName => _missing('chapter_settings');
  String get chapterSubtitle => _missing('chapter_settings');
  String get chapterAccountId => _missing('chapter_settings');
  String get staffAccountId => _missing('chapter_settings');
  String get warningSuspensionReason => _missing('chapter_settings');
  String get staffRoomId => _missing('chapter_settings');

  // ------------------------------------------------------------ housekeeping

  Future<void> dispose() async {
    await publicChangeHub?.dispose();
  }
}
