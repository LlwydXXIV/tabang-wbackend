import 'package:supabase_flutter/supabase_flutter.dart';

String? readTabAuthRefreshToken() => null;

void writeTabAuthRefreshToken(String? refreshToken) {}

/// Native platforms keep Supabase's normal persistent auth storage.
FlutterAuthClientOptions get tabangWebAuthOptions =>
    const FlutterAuthClientOptions();

/// Native platforms keep their normal persisted sign-in behavior.
void prepareAppSessionForLaunch(Uri uri) {}

/// Session navigation is intentionally web-only.
int? readAppSessionInt(String key) => null;

void writeAppSessionInt(String key, int value) {}

/// Keep native/test preference values separate by account. Native persistence
/// remains platform-specific; the map prevents cross-account leakage while the
/// app process is running and provides deterministic widget-test behavior.
final Map<String, int> _userPreferences = <String, int>{};

String _userPreferenceKey(String userId, String preference) =>
    '$userId.$preference';

int? readUserPreferenceInt(String userId, String preference) {
  if (userId.isEmpty || preference.isEmpty) return null;
  return _userPreferences[_userPreferenceKey(userId, preference)];
}

void writeUserPreferenceInt(
  String userId,
  String preference,
  int value,
) {
  if (userId.isEmpty || preference.isEmpty) return;
  _userPreferences[_userPreferenceKey(userId, preference)] = value;
}

void clearAppShellNavigationState() {}

void clearAppNavigationState() {}
