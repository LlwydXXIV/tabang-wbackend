import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'repository.dart';
import 'supabase/supabase_repository.dart';

/// The active data layer. Defaults to the in-memory demo; switches to
/// SupabaseRepository if the app is launched with SUPABASE_URL defined.
class AppRepository {
  const AppRepository._();

  static final TabangRepository inMemory = TabangRepository.instance;

  static SupabaseRepository? _supabase;

  static SupabaseRepository? get supabase => _supabase;

  static bool get isLive => _supabase != null;

  static Future<void> initializeSupabase(SupabaseClient client) async {
    await disposeSupabase();
    _supabase = SupabaseRepository.fromClient(client);
  }

    @visibleForTesting
  static Future<void> initializeSupabaseForTesting(
    SupabaseRepository repository,
  ) async {
    await disposeSupabase();
    _supabase = repository;
  }

  static Future<void> disposeSupabase() async {
    final repository = _supabase;
    _supabase = null;
    await repository?.dispose();
  }
}
