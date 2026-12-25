import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/session_persistence.dart';

void main() {
  test('display preferences are isolated between signed-in accounts', () {
    writeUserPreferenceInt('user-a', 'compactNav', 1);
    writeUserPreferenceInt('user-a', 'railPinned', 0);
    writeUserPreferenceInt('user-a', 'themeMode', 2);

    writeUserPreferenceInt('user-b', 'compactNav', 0);
    writeUserPreferenceInt('user-b', 'railPinned', 1);
    writeUserPreferenceInt('user-b', 'themeMode', 1);

    expect(readUserPreferenceInt('user-a', 'compactNav'), 1);
    expect(readUserPreferenceInt('user-a', 'railPinned'), 0);
    expect(readUserPreferenceInt('user-a', 'themeMode'), 2);

    expect(readUserPreferenceInt('user-b', 'compactNav'), 0);
    expect(readUserPreferenceInt('user-b', 'railPinned'), 1);
    expect(readUserPreferenceInt('user-b', 'themeMode'), 1);
  });

  test('an account with no saved preferences uses the caller defaults', () {
    expect(readUserPreferenceInt('new-user', 'compactNav'), isNull);
    expect(readUserPreferenceInt('new-user', 'railPinned'), isNull);
    expect(readUserPreferenceInt('new-user', 'themeMode'), isNull);
  });
}
