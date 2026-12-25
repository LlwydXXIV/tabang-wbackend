import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/manila_calendar.dart';

void main() {
  group('Manila calendar date', () {
    test('uses Manila midnight rather than UTC midnight', () {
      final beforeManilaMidnight = DateTime.utc(2026, 12, 25, 15, 59, 59);
      final atManilaMidnight = DateTime.utc(2026, 12, 25, 16);

      expect(manilaToday(beforeManilaMidnight), DateTime(2026, 12, 25));
      expect(manilaToday(atManilaMidnight), DateTime(2026, 12, 26));
    });

    test('accepts today and rejects only dates before the Manila date', () {
      final instant = DateTime.utc(2026, 12, 25, 16);

      expect(
        isBeforeManilaToday(DateTime(2026, 12, 25), now: instant),
        isTrue,
      );
      expect(
        isBeforeManilaToday(DateTime(2026, 12, 26), now: instant),
        isFalse,
      );
    });
  });
}
