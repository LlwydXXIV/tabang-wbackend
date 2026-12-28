import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/supabase/public_table_change_hub.dart';

void main() {
  group('PublicTableChangeHub', () {
    test(
      'shares a table channel and removes disposed screen listeners',
      () async {
        final attachedTables = <String>[];
        final detachedTables = <String>[];
        final emitters = <String, void Function()>{};
        final hub = PublicTableChangeHub(
          attach: (table, onChange) {
            attachedTables.add(table);
            emitters[table] = onChange;
            return () async => detachedTables.add(table);
          },
        );
        final firstEvents = <String>[];
        final secondEvents = <String>[];

        final first = hub.listen({'request_public'}, firstEvents.add);
        final second = hub.listen({'request_public'}, secondEvents.add);

        expect(attachedTables, ['request_public']);
        emitters['request_public']!();
        expect(firstEvents, ['request_public']);
        expect(secondEvents, ['request_public']);

        first.cancel();
        first.cancel();
        emitters['request_public']!();
        expect(firstEvents, ['request_public']);
        expect(secondEvents, ['request_public', 'request_public']);

        second.cancel();
        await hub.dispose();
        expect(detachedTables, ['request_public']);
      },
    );

    test('accepts only the public projection tables', () {
      final hub = PublicTableChangeHub(
        attach: (table, onChange) => () async {},
      );

      expect(PublicTableChangeHub.supportedTables, {
        'request_public',
        'donor_directory_public',
        'blood_drives_public',
        'blood_units_public',
      });
      expect(() => hub.listen({'profiles'}, (_) {}), throwsArgumentError);
    });

    test('routes changes from each sanitized projection table', () async {
      final attachedTables = <String>[];
      final emitters = <String, void Function()>{};
      final hub = PublicTableChangeHub(
        attach: (table, onChange) {
          attachedTables.add(table);
          emitters[table] = onChange;
          return () async {};
        },
      );
      final events = <String>[];

      final subscription = hub.listen(
        PublicTableChangeHub.supportedTables,
        events.add,
      );

      expect(attachedTables.toSet(), PublicTableChangeHub.supportedTables);
      for (final table in PublicTableChangeHub.supportedTables) {
        emitters[table]!();
      }
      expect(events.toSet(), PublicTableChangeHub.supportedTables);

      subscription.cancel();
      await hub.dispose();
    });
  });
}
