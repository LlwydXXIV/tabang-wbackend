import 'package:supabase_flutter/supabase_flutter.dart';

import 'supabase_config.dart';

/// The single Supabase client for the app.
///
/// `init()` must be called once from `main()` before any screen runs, and only
/// when [SupabaseConfig.isConfigured] is true. In the 2.2.0 demo build it is
/// never called: the in-memory repository is the data layer.
class SupabaseClientFactory {
  const SupabaseClientFactory._();

  static bool _initialized = false;

  static Future<void> init() async {
    if (_initialized) return;
    SupabaseConfig.ensureConfigured();
    await Supabase.initialize(
      url: SupabaseConfig.url,
      // supabase_flutter >=2.16 renamed `anonKey` to `publishableKey`. It is
      // still the public client key — never the service_role key.
      publishableKey: SupabaseConfig.publishableKey,
      realtimeClientOptions: const RealtimeClientOptions(
        logLevel: RealtimeLogLevel.error,
      ),
    );
    _initialized = true;
  }

  /// Returns the active client. Throws if [init] was skipped, so a missing
  /// configuration is a loud programming error, not a silent no-op.
  static SupabaseClient get client {
    if (!_initialized) {
      throw StateError('SupabaseClientFactory.init() was not called.');
    }
    return Supabase.instance.client;
  }
}
