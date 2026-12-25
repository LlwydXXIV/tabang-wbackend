import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tabang/core/app_repo.dart';
import 'package:tabang/core/models.dart';
import 'package:tabang/screens/admin/admin_messages_page.dart';
import 'package:tabang/screens/donor/community_messages_page.dart';

AppUser _member(UserRole role) => AppUser(
  id: 'test-member-id',
  firstName: 'Jordan',
  lastName: 'Santos',
  alias: 'jordan.santos',
  email: 'jordan@example.test',
  phone: '',
  barangay: 'Zone 1',
  role: role,
  registeredOn: DateTime(2026, 1, 1),
);

void main() {
  setUp(() async {
    await AppRepository.disposeSupabase();
  });

  testWidgets('community Messages exposes the account notification inbox', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommunityMessagesPage(user: _member(UserRole.recipient)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Chats'), findsOneWidget);
    expect(find.text('Notifications'), findsOneWidget);

    final notificationsTab = find.widgetWithText(ChoiceChip, 'Notifications');
    await tester.ensureVisible(notificationsTab);
    await tester.pumpAndSettle();
    await tester.tap(notificationsTab);
    await tester.pumpAndSettle();

    expect(
      find.text('Sign in to your TABANG account to view notifications.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('staff Messages exposes the same account notification inbox', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AdminMessagesPage(user: _member(UserRole.staff)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final notificationsTab = find.widgetWithText(ChoiceChip, 'Notifications');
    await tester.ensureVisible(notificationsTab);
    await tester.pumpAndSettle();
    await tester.tap(notificationsTab);
    await tester.pumpAndSettle();

    expect(
      find.text('Sign in to your TABANG account to view notifications.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
