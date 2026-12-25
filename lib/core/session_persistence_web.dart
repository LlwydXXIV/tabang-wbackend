import 'dart:js_interop';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:web/web.dart' as web;

/// Remove the previous SDK-managed session key when transitioning to
/// tab-local in-memory auth.
const _supabaseSessionKey = 'sb-wjmjicuoeazjpjjkrnmt-auth-token';
const _tabAuthRefreshTokenKey = 'tabang.auth-refresh-token.v1';
const _tabSessionMarker = 'tabang-authenticated-tab-v1';
const _navigationPrefix = 'tabang.navigation.';
const _accountPreferencePrefix = 'tabang.account-preferences.';

/// Disable Supabase's cross-tab BroadcastChannel. The refresh token is saved
/// separately in this tab's sessionStorage and restored by main.dart.
FlutterAuthClientOptions get tabangWebAuthOptions =>
    FlutterAuthClientOptions(persistSession: false);

String? readTabAuthRefreshToken() =>
    web.window.sessionStorage.getItem(_tabAuthRefreshTokenKey);

void writeTabAuthRefreshToken(String? refreshToken) {
  final storage = web.window.sessionStorage;
  if (refreshToken == null || refreshToken.isEmpty) {
    storage.removeItem(_tabAuthRefreshTokenKey);
  } else {
    storage.setItem(_tabAuthRefreshTokenKey, refreshToken);
  }
}

String _navigationKey(String key) => '$_navigationPrefix$key';

int? readAppSessionInt(String key) {
  final raw = web.window.sessionStorage.getItem(_navigationKey(key));
  return raw == null ? null : int.tryParse(raw);
}

void writeAppSessionInt(String key, int value) {
  web.window.sessionStorage.setItem(_navigationKey(key), value.toString());
}

/// Display preferences are scoped to the signed-in TABANG account. The same
/// browser tab can therefore be used by multiple accounts without sharing a
/// theme or sidebar layout.
String _accountPreferenceKey(String userId, String preference) =>
    '$_accountPreferencePrefix$userId.$preference';

int? readUserPreferenceInt(String userId, String preference) {
  if (userId.isEmpty || preference.isEmpty) return null;
  final raw = web.window.sessionStorage.getItem(
    _accountPreferenceKey(userId, preference),
  );
  return raw == null ? null : int.tryParse(raw);
}

void writeUserPreferenceInt(
  String userId,
  String preference,
  int value,
) {
  if (userId.isEmpty || preference.isEmpty) return;
  web.window.sessionStorage.setItem(
    _accountPreferenceKey(userId, preference),
    value.toString(),
  );
}

/// A new browser navigation starts at Login and Home. A true reload is
/// allowed to restore the existing session and selected tab.
void prepareAppSessionForLaunch(Uri uri) {
  final hasAuthCallback = uri.scheme == 'ph.edu.cjc.tabang' ||
      uri.queryParameters.containsKey('code') ||
      uri.fragment.contains('access_token=') ||
      uri.fragment.contains('refresh_token=');

  // A newly opened tab can inherit a copy of its opener's sessionStorage.
  // window.name is scoped to the browsing context and survives a reload, so
  // it distinguishes that new tab from a refresh of the existing TABANG tab.
  final isExistingTab = web.window.name == _tabSessionMarker;
  if (!isExistingTab) {
    web.window.name = _tabSessionMarker;
    // A duplicated tab may inherit sessionStorage, but must never inherit
    // another browser tab's authenticated session.
    web.window.sessionStorage
      ..removeItem(_supabaseSessionKey)
      ..removeItem(_tabAuthRefreshTokenKey);
    clearAppShellNavigationState();
    return;
  }

  if (hasAuthCallback || _isBrowserReload()) return;

  // A fresh navigation starts at Login; a reload retains this tab's token.
  web.window.sessionStorage
    ..removeItem(_supabaseSessionKey)
    ..removeItem(_tabAuthRefreshTokenKey);
  clearAppShellNavigationState();
}

bool _isBrowserReload() {
  final entries = web.window.performance.getEntriesByType('navigation').toDart;
  if (entries.isEmpty) return false;
  final entry = entries.first;
  if (!entry.isA<web.PerformanceNavigationTiming>()) return false;
  return (entry as web.PerformanceNavigationTiming).type == 'reload';
}

/// Fresh navigation clears shell tabs, but keeps the user's display settings.
void clearAppShellNavigationState() {
  final storage = web.window.sessionStorage;
  final keysToRemove = <String>[];
  for (var index = 0; index < storage.length; index++) {
    final key = storage.key(index);
    if (key != null &&
        (key.startsWith('${_navigationPrefix}donor.') ||
            key.startsWith('${_navigationPrefix}admin.'))) {
      keysToRemove.add(key);
    }
  }
  for (final key in keysToRemove) {
    storage.removeItem(key);
  }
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
