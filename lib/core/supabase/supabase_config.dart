/// Compile-time Supabase configuration.
library;

class SupabaseConfig {
  const SupabaseConfig._();

  // We pass the NAMES of the variables here, not the values.
  // The actual values are injected at runtime via --dart-define.
  static const String url = String.fromEnvironment('SUPABASE_URL');

  static const String publishableKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
  );

  /// True only when both values were supplied at build time. Every call site
  /// that would touch the network must check this first.
  static bool get isConfigured => url.isNotEmpty && publishableKey.isNotEmpty;

  /// Throws a loud, specific error if code tries to reach Supabase without
  /// configuration. Never silently falls through to an empty client.
  static void ensureConfigured() {
    if (!isConfigured) {
      throw StateError(
        'Supabase is not configured. Build with '
        '--dart-define=SUPABASE_URL=... and '
        '--dart-define=SUPABASE_ANON_KEY=...',
      );
    }
    if (publishableKey.startsWith('sb_secret_') ||
        publishableKey.contains('service_role')) {
      throw StateError(
        'The configured key looks like a service_role/secret key. '
        'Only the anon (public) key may be used in the client.',
      );
    }
  }
}
