import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'supabase/supabase_repository.dart';

@immutable
class PendingChatMessage {
  const PendingChatMessage({
    required this.id,
    required this.threadId,
    required this.text,
    required this.createdAt,
    this.asChapter = false,
  });

  final String id;
  final String threadId;
  final String text;
  final DateTime createdAt;
  final bool asChapter;

  factory PendingChatMessage.fromJson(Map<String, dynamic> json) {
    return PendingChatMessage(
      id: json['id'] as String,
      threadId: json['threadId'] as String,
      text: json['text'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      asChapter: json['asChapter'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'threadId': threadId,
    'text': text,
    'createdAt': createdAt.toIso8601String(),
    'asChapter': asChapter,
  };
}

/// Checks actual Supabase reachability and maintains an encrypted retry outbox.
/// Only messages in existing threads and whitelisted self-profile edits are
/// queued. New threads, uploaded files, requests, and staff/inventory changes
/// require a live server transaction and are not guessed or replayed offline.
class OfflineSyncService extends ChangeNotifier {
  OfflineSyncService._();

  static final OfflineSyncService instance = OfflineSyncService._();

  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  final Random _random = Random.secure();
  final List<PendingChatMessage> _messages = [];
  final Map<String, dynamic> _profilePatch = {};

  SupabaseRepository? _repository;
  String? _userId;
  Timer? _timer;
  bool _isOnline = false;
  bool _hasCheckedConnection = false;
  bool _isChecking = false;
  bool _isFlushing = false;
  bool _storageReady = false;
  String? _storageError;
  String? _lastSyncError;
  String? _pausedMessageId;
  int _lifecycleRevision = 0;

  bool get isOnline => _isOnline;
  bool get hasCheckedConnection => _hasCheckedConnection;
  bool get isChecking => _isChecking;
  bool get storageReady => _storageReady;
  String? get storageError => _storageError;
  String? get lastSyncError => _lastSyncError;
  int get pendingCount => _messages.length + (_profilePatch.isEmpty ? 0 : 1);
  List<PendingChatMessage> get pendingMessages => List.unmodifiable(_messages);

  String? get _storageKey =>
      _userId == null ? null : 'tabang_offline_outbox_$_userId';

  /// Sets connection state without platform storage or network access.
  /// Use only in widget tests that exercise the status banner presentation.
  @visibleForTesting
  void setConnectionStateForTesting({required bool isOnline}) {
    _isOnline = isOnline;
    _hasCheckedConnection = true;
    notifyListeners();
  }

  Future<void> start({
    required String userId,
    required SupabaseRepository repository,
  }) async {
    if (_userId == userId &&
        identical(_repository, repository) &&
        _timer != null) {
      unawaited(checkNow());
      return;
    }

    final revision = ++_lifecycleRevision;
    _timer?.cancel();
    _repository = repository;
    _userId = userId;
    _isOnline = false;
    _hasCheckedConnection = false;
    _messages.clear();
    _profilePatch.clear();
    _storageReady = false;
    _storageError = null;
    _lastSyncError = null;

    await _loadOutbox();
    if (revision != _lifecycleRevision ||
        _userId != userId ||
        !identical(_repository, repository)) {
      return;
    }
    await checkNow();
    if (revision != _lifecycleRevision ||
        _userId != userId ||
        !identical(_repository, repository)) {
      return;
    }
    _timer = Timer.periodic(
      const Duration(seconds: 25),
      (_) => unawaited(checkNow()),
    );
    notifyListeners();
  }

  /// Sign-out stops monitoring but deliberately preserves the encrypted queue.
  Future<void> stop() async {
    ++_lifecycleRevision;
    _timer?.cancel();
    _timer = null;
    _repository = null;
    _userId = null;
    _messages.clear();
    _profilePatch.clear();
    _isOnline = false;
    _hasCheckedConnection = false;
    _storageReady = false;
    notifyListeners();
  }

  Future<void> _loadOutbox() async {
    final key = _storageKey;
    if (key == null) return;
    try {
      final raw = await _storage.read(key: key);
      // A sign-out or account switch may happen while secure storage is being
      // read. Never let the previous account's delayed read repopulate state.
      if (key != _storageKey) return;
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        final messages = decoded['messages'] as List<dynamic>? ?? const [];
        _messages
          ..clear()
          ..addAll(
            messages.map(
              (item) => PendingChatMessage.fromJson(
                Map<String, dynamic>.from(item as Map),
              ),
            ),
          );
        final patch = decoded['profilePatch'];
        if (patch is Map) {
          _profilePatch
            ..clear()
            ..addAll(Map<String, dynamic>.from(patch));
        }
      }
      _storageReady = true;
      _storageError = null;
    } catch (error) {
      if (key != _storageKey) return;
      _storageReady = false;
      _storageError = error.toString();
    }
    if (key == _storageKey) notifyListeners();
  }

  Future<void> _persistOutbox() async {
    final key = _storageKey;
    if (key == null || !_storageReady) {
      throw StateError(
        _storageError ??
            'Secure offline storage is not ready. Reconnect and retry.',
      );
    }
    await _storage.write(
      key: key,
      value: jsonEncode({
        'messages': _messages.map((message) => message.toJson()).toList(),
        'profilePatch': _profilePatch,
      }),
    );
  }

  Future<bool> checkNow({bool retryPending = false}) async {
    if (_isChecking) return _isOnline;
    if (retryPending) _pausedMessageId = null;
    final repository = _repository;
    final userId = _userId;
    if (repository == null || userId == null) return false;

    _isChecking = true;
    bool reachable;
    try {
      await repository
          .checkBackendConnection(userId)
          .timeout(const Duration(seconds: 8));
      reachable = true;
    } catch (_) {
      reachable = false;
    } finally {
      _isChecking = false;
    }

    final changed = !_hasCheckedConnection || reachable != _isOnline;
    _hasCheckedConnection = true;
    _isOnline = reachable;
    if (changed) notifyListeners();

    if (reachable) await _flushPending();
    return _isOnline;
  }

  Future<bool> _probe() async {
    final repository = _repository;
    final userId = _userId;
    if (repository == null || userId == null) return false;
    try {
      await repository
          .checkBackendConnection(userId)
          .timeout(const Duration(seconds: 8));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Returns true when queued, false when the server accepted the message now.
  /// The UUID is stored and reused on every retry for duplicate-safe delivery.
  Future<bool> sendChatMessage({
    required String threadId,
    required String text,
    bool asChapter = false,
  }) async {
    final cleanText = text.trim();
    if (cleanText.isEmpty || cleanText.length > 4000) {
      throw ArgumentError('Messages must contain 1–4000 characters.');
    }
    final repository = _repository;
    if (repository == null || _userId == null) {
      throw StateError('Sign in again before sending messages.');
    }
    if (!_storageReady) await _loadOutbox();
    if (!_storageReady) {
      throw StateError(
        'Secure offline storage is unavailable. Check your connection and retry.',
      );
    }

    final pending = PendingChatMessage(
      id: _newUuid(),
      threadId: threadId,
      text: cleanText,
      createdAt: DateTime.now(),
      asChapter: asChapter,
    );

    // Persist the idempotency UUID before any network attempt. A timeout after
    // server commit can now be replayed with the same key.
    _messages.add(pending);
    await _persistOutbox();
    notifyListeners();
    if (!_isOnline) return true;

    try {
      await repository.sendChatMessage(
        threadId: threadId,
        text: cleanText,
        asChapter: asChapter,
        clientMessageId: pending.id,
      );
      _messages.removeWhere((message) => message.id == pending.id);
      await _persistOutbox();
      notifyListeners();
      return false;
    } catch (error) {
      if (_isPermanentChatError(error)) {
        _messages.removeWhere((message) => message.id == pending.id);
        await _persistOutbox();
        rethrow;
      }
      if (!await _probe()) {
        _isOnline = false;
        _hasCheckedConnection = true;
      }
      _lastSyncError =
          'Message saved securely; delivery will be retried: $error';
      notifyListeners();
      return true;
    }
  }

  /// Returns true when the profile patch was queued rather than sent immediately.
  /// Multiple edits merge so reconnect applies only the latest field values.
  Future<bool> saveProfilePatch(Map<String, dynamic> patch) async {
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
      throw ArgumentError('Only supported self-profile fields can be queued.');
    }
    final repository = _repository;
    if (repository == null || _userId == null) {
      throw StateError('Sign in again before editing your profile.');
    }
    if (!_storageReady) await _loadOutbox();
    if (!_storageReady) {
      throw StateError(
        'Secure offline storage is unavailable. Check your connection and retry.',
      );
    }

    // Persist first so an interrupted request can be safely replayed.
    _profilePatch.addAll(patch);
    await _persistOutbox();
    notifyListeners();
    if (!_isOnline) return true;

    try {
      final pendingPatch = Map<String, dynamic>.from(_profilePatch);
      await repository.updateOwnProfilePatch(pendingPatch);
      _profilePatch.clear();
      await _persistOutbox();
      _lastSyncError = null;
      notifyListeners();
      return false;
    } catch (error) {
      if (!await _probe()) {
        _isOnline = false;
        _hasCheckedConnection = true;
      }
      _lastSyncError =
          'Profile changes saved securely; sync will retry: $error';
      notifyListeners();
      return true;
    }
  }

  Future<void> _flushPending() async {
    final repository = _repository;
    if (_isFlushing ||
        !_isOnline ||
        repository == null ||
        _userId == null ||
        !_storageReady ||
        pendingCount == 0) {
      return;
    }

    _isFlushing = true;
    try {
      if (_profilePatch.isNotEmpty) {
        final patch = Map<String, dynamic>.from(_profilePatch);
        try {
          await repository.updateOwnProfilePatch(patch);
          _profilePatch.clear();
          await _persistOutbox();
          _lastSyncError = null;
          notifyListeners();
        } catch (error) {
          if (!await _probe()) {
            _isOnline = false;
            notifyListeners();
          } else {
            _lastSyncError = 'A profile update needs your attention: $error';
            notifyListeners();
          }
          return;
        }
      }

      while (_messages.isNotEmpty &&
          _isOnline &&
          _messages.first.id != _pausedMessageId) {
        final message = _messages.first;
        try {
          await repository.sendChatMessage(
            threadId: message.threadId,
            text: message.text,
            asChapter: message.asChapter,
            clientMessageId: message.id,
          );
          _messages.removeAt(0);
          await _persistOutbox();
          _lastSyncError = null;
          notifyListeners();
        } catch (error) {
          if (!await _probe()) {
            _isOnline = false;
            notifyListeners();
          } else {
            _pausedMessageId = message.id;
            _lastSyncError =
                'A saved message needs attention before it can be sent: $error';
            notifyListeners();
          }
          return;
        }
      }
    } finally {
      _isFlushing = false;
    }
  }

  bool _isPermanentChatError(Object error) {
    final message = error.toString().toLowerCase();
    return const [
      'messaging_blocked',
      'thread_muted',
      'not_thread_member',
      'thread_not_found',
      'chapter_identity_not_permitted',
      'chapter_account_not_configured',
      'invalid_message',
    ].any(message.contains);
  }

  String _newUuid() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .toList();
    return '${hex.sublist(0, 4).join()}-${hex.sublist(4, 6).join()}-${hex.sublist(6, 8).join()}-${hex.sublist(8, 10).join()}-${hex.sublist(10, 16).join()}';
  }
}
