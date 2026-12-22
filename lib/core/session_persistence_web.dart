import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:web/web.dart' as web;

/// Matches Supabase's default key for the TABANG hosted project.
/// Unlike localStorage, sessionStorage survives reloads but is cleared when
/// the browser tab/session is closed.
const _supabaseSessionKey = 'sb-wjmjicuoeazjpjjkrnmt-auth-token';
const _navigationPrefix = 'tabang.navigation.';

class _BrowserSessionLocalStorage extends LocalStorage {
  @override
  Future<void> initialize() async {}

  @override
  Future<String?> accessToken() async =>
      web.window.sessionStorage.getItem(_supabaseSessionKey);

  @override
  Future<bool> hasAccessToken() async =>
      web.window.sessionStorage.getItem(_supabaseSessionKey) != null;

  @override
  Future<void> persistSession(String persistSessionString) async {
    web.window.sessionStorage.setItem(
      _supabaseSessionKey,
      persistSessionString,
    );
  }

  @override
  Future<void> removePersistedSession() async {
    web.window.sessionStorage.removeItem(_supabaseSessionKey);
  }
}

/// Web sessions survive a refresh in the same tab, but a new tab starts at
/// Login instead of inheriting an old localStorage-authenticated session.
FlutterAuthClientOptions get tabangWebAuthOptions =>
    FlutterAuthClientOptions(localStorage: _BrowserSessionLocalStorage());

String _navigationKey(String key) => '$_navigationPrefix$key';

int? readAppSessionInt(String key) {
  final raw = web.window.sessionStorage.getItem(_navigationKey(key));
  return raw == null ? null : int.tryParse(raw);
}

void writeAppSessionInt(String key, int value) {
  web.window.sessionStorage.setItem(_navigationKey(key), value.toString());
}

/// A successful sign-out clears the saved shell location as well as auth.
void clearAppNavigationState() {
  final storage = web.window.sessionStorage;
  final keysToRemove = <String>[];
  for (var index = 0; index < storage.length; index++) {
    final key = storage.key(index);
    if (key != null && key.startsWith(_navigationPrefix)) {
      keysToRemove.add(key);
    }
  }
  for (final key in keysToRemove) {
    storage.removeItem(key);
  }
}
