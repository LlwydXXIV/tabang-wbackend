/// Shares one Realtime channel per public projection table across the app.
///
/// Screens register callbacks while mounted and cancel their registrations
/// when disposed. Channels belong to the repository and are removed when the
/// repository itself is disposed.
class PublicTableChangeHub {
  PublicTableChangeHub({required this._attach});

  static const Set<String> supportedTables = {
    'request_public',
    'donor_directory_public',
    'blood_drives_public',
    'blood_units_public',
  };

  final PublicTableRealtimeAttach _attach;
  final Map<String, _TableChannel> _channels = {};
  int _nextListenerId = 0;
  bool _disposed = false;

  /// Registers [onChange] for the requested public tables.
  ///
  /// Multiple screens can listen to the same table without creating duplicate
  /// Supabase channels. The returned handle removes only this listener.
  PublicTableChangeSubscription listen(
    Iterable<String> tables,
    PublicTableChangeCallback onChange,
  ) {
    if (_disposed) {
      throw StateError('PublicTableChangeHub has been disposed.');
    }

    final selectedTables = tables.toSet();
    if (selectedTables.isEmpty) {
      throw ArgumentError.value(tables, 'tables', 'Must not be empty.');
    }
    final unsupported = selectedTables.difference(supportedTables);
    if (unsupported.isNotEmpty) {
      throw ArgumentError.value(
        unsupported,
        'tables',
        'Only public projection tables may be observed.',
      );
    }

    final listenerId = _nextListenerId++;
    for (final table in selectedTables) {
      final channel = _channels.putIfAbsent(table, () => _TableChannel());
      channel.listeners[listenerId] = onChange;
      channel.detach ??= _attach(table, () {
        final listeners = channel.listeners.values.toList(growable: false);
        for (final listener in listeners) {
          listener(table);
        }
      });
    }

    return PublicTableChangeSubscription._(() {
      for (final table in selectedTables) {
        _channels[table]?.listeners.remove(listenerId);
      }
    });
  }

  /// Removes every channel owned by this hub.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;

    final detachCallbacks = _channels.values
        .map((channel) => channel.detach)
        .whereType<Future<void> Function()>()
        .toList(growable: false);
    _channels.clear();
    await Future.wait(detachCallbacks.map((detach) => detach()));
  }
}

typedef PublicTableChangeCallback = void Function(String table);

/// Attaches one table channel and returns its asynchronous teardown callback.
typedef PublicTableRealtimeAttach = Future<void> Function() Function(
  String table,
  void Function() onChange,
);

class PublicTableChangeSubscription {
  PublicTableChangeSubscription._(this._cancel);

  void Function()? _cancel;

  /// Stops this screen receiving events. Safe to call more than once.
  void cancel() {
    final cancel = _cancel;
    _cancel = null;
    cancel?.call();
  }
}

class _TableChannel {
  final Map<int, PublicTableChangeCallback> listeners = {};
  Future<void> Function()? detach;
}
