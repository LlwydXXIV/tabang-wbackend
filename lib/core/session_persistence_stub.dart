import 'package:supabase_flutter/supabase_flutter.dart';

/// Native platforms keep Supabase's normal persistent auth storage.
FlutterAuthClientOptions get tabangWebAuthOptions =>
    const FlutterAuthClientOptions();

/// Session navigation is intentionally web-only.
int? readAppSessionInt(String key) => null;

void writeAppSessionInt(String key, int value) {}

void clearAppNavigationState() {}
