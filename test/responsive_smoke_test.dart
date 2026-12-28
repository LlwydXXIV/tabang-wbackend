import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/models.dart';
import 'package:tabang/core/repository.dart';
import 'package:tabang/screens/admin/admin_overview.dart';
import 'package:tabang/screens/admin/admin_shell.dart';
import 'package:tabang/screens/admin/inventory_management.dart';
import 'package:tabang/screens/auth/login_screen.dart';
import 'package:tabang/screens/shared/about_help_page.dart';
import 'package:tabang/screens/auth/register_screen.dart';
import 'package:tabang/screens/donor/blood_bank_page.dart';
import 'package:tabang/screens/donor/discover_page.dart';
import 'package:tabang/screens/donor/donor_shell.dart';
import 'package:tabang/screens/donor/find_donor_page.dart';
import 'package:tabang/screens/shared/settings_page.dart';
import 'package:tabang/screens/shared/profile_page.dart';
import 'package:tabang/theme.dart';
import 'package:tabang/widgets/offline_status_banner.dart';
import 'package:tabang/widgets/common.dart';

import 'package:supabase_flutter/supabase_flutter.dart' show GoTrueClient;
import 'package:tabang/core/app_repo.dart';
import 'package:tabang/core/offline_sync_service.dart';
import 'package:tabang/core/supabase/supabase_repository.dart';

/// Narrow-screen smoke tests for the three densest surfaces.
///
/// These do not try to reproduce a full device; they pin the logical viewport
/// to a small phone and fail on the RenderFlex overflow that a desktop-first
/// layout would otherwise hide until release.

class _ResponsiveSmokeAuth extends Fake implements GoTrueClient {}

class _ResponsiveSmokeRpc implements RpcExecutor {
  @override
  Future<dynamic> call(
    String fn, {
    Map<String, dynamic>? params,
  }) async {
    if (fn == 'get_request_stock_count') return 4;

    throw UnimplementedError(
      'Unexpected RPC during responsive smoke test: $fn',
    );
  }
}

class _ResponsiveSmokeReader implements PostgrestReader {
  @override
  Future<List<Map<String, dynamic>>> select(
    String table, {
    Map<String, dynamic>? eq,
    Map<String, List<Object?>>? inFilter,
    String? orderBy,
    bool ascending = false,
    int? limit,
  }) async {
    if (table == 'facilities') {
      return [
        {'name': 'Digos City Medical Center', 'is_active': true},
      ];
    }
    return const <Map<String, dynamic>>[];
  }
}
void main() {
  final repo = TabangRepository.instance;

  setUp(repo.resetForTesting);

  Future<void> usePhone(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Widget host(Widget child) {
    return MaterialApp(
      theme: TabangTheme.light,
      home: Scaffold(body: child),
    );
  }

  testWidgets('page headers show context and stack actions on narrow screens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      host(
        SizedBox(
          width: 360,
          child: PageHeader(
            title: 'Blood requests',
            subtitle: 'Review requests and their current status.',
            actions: [
              OutlinedButton.icon(
                onPressed: () {},
                icon: const Icon(Icons.add),
                label: const Text('New request'),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Blood requests'), findsOneWidget);
    expect(
      find.text('Review requests and their current status.'),
      findsOneWidget,
    );
    expect(find.text('New request'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('login form scrolls on a phone without a stray scrollbar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: TabangTheme.light,
        home: LoginScreen(
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    // One slim, transient rail — not the persistent Material scrollbar that
    // used to sit down the edge of the phone-sized window.
    expect(find.byKey(const ValueKey('loginScrollbar')), findsOneWidget);
    expect(find.byType(Scrollbar), findsOneWidget);
    final scrollbar = tester.widget<Scrollbar>(
      find.byKey(const ValueKey('loginScrollbar')),
    );
    expect(scrollbar.thickness, 4);
    expect(scrollbar.interactive, isFalse);

    // Quick Sign-in shortcuts are temporarily visible in production for QA.
    // They only prefill the form; Supabase still authenticates the account.
    await tester.drag(
      find.byKey(const ValueKey('loginScrollView')),
      const Offset(0, -420),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('QUICK SIGN-IN'));
    expect(find.text('QUICK SIGN-IN'), findsOneWidget);
    expect(find.textContaining('@tabang.app'), findsNothing);

    await tester.tap(find.text('QUICK SIGN-IN'));
    await tester.pumpAndSettle();
    expect(find.text('Juan Dela Cruz'), findsOneWidget);
    expect(find.text('Marco Villanueva'), findsOneWidget);
    expect(find.text('Administrator'), findsOneWidget);

    await tester.ensureVisible(find.text('Juan Dela Cruz'));
    await tester.tap(find.text('Juan Dela Cruz'));
    await tester.pumpAndSettle();
    final fields = tester.widgetList<TextFormField>(
      find.byType(TextFormField),
    ).toList();
    expect(fields[0].controller!.text, 'juan.delacruz@tabang.app');
    expect(fields[1].controller!.text, 'donor1234');
    expect(tester.takeException(), isNull);
  });

  testWidgets('registration asks for the name parts on a phone', (
    tester,
  ) async {
    await usePhone(tester);

    await tester.pumpWidget(
      MaterialApp(theme: TabangTheme.light, home: const RegisterScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('First name'), findsOneWidget);
    expect(find.text('Middle name (optional)'), findsOneWidget);
    expect(find.text('Last name'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('home rails and cards fit a 360 px phone', (tester) async {
    await usePhone(tester);
    final user = repo.userById('USR-038')!;

    await tester.pumpWidget(host(DiscoverPage(user: user)));
    await tester.pumpAndSettle();

    expect(find.text('Home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Home notification shortcut opens the notification action', (
    tester,
  ) async {
    await usePhone(tester);
    final user = repo.userById('USR-038')!;
    var opened = false;

    await tester.pumpWidget(
      host(
        DiscoverPage(
          user: user,
          unreadNotificationCount: 4,
          onOpenNotifications: () => opened = true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final shortcut = find.byTooltip('Notifications · 4 unread');
    expect(shortcut, findsOneWidget);
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    expect(opened, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty live Home feed shows non-bookable preview data', (
    tester,
  ) async {
    await usePhone(tester);
    final repository = SupabaseRepository(
      auth: _ResponsiveSmokeAuth(),
      rpc: _ResponsiveSmokeRpc(),
      reader: _ResponsiveSmokeReader(),
    );
    await AppRepository.initializeSupabaseForTesting(repository);
    addTearDown(() async => AppRepository.disposeSupabase());

    final user = repo.userById('USR-038')!;
    await tester.pumpWidget(host(DiscoverPage(user: user)));
    await tester.pumpAndSettle();

    expect(find.text('DEVELOPMENT PREVIEW'), findsOneWidget);
    expect(find.text('One Donation, Three Lives'), findsWidgets);
    expect(find.text('SAMPLE DRIVE'), findsWidgets);
    expect(find.text('Sample only'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('blood bank table, selection bar and dialog fit a phone', (
    tester,
  ) async {
    await usePhone(tester);
    final user = repo.userById('USR-038')!;

    await tester.pumpWidget(host(BloodBankPage(user: user)));
    await tester.pumpAndSettle();

    expect(find.text('Blood Bank'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // The table is horizontally scrollable, but its checkbox column stays
    // reachable so a phone user can still select a unit.
    final checkbox = find.byType(Checkbox).first;
    await tester.ensureVisible(checkbox);
    await tester.pumpAndSettle();
    await tester.tap(checkbox);
    await tester.pumpAndSettle();

    expect(find.text('1 unit selected'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await AppRepository.initializeSupabaseForTesting(
      SupabaseRepository(
        auth: _ResponsiveSmokeAuth(),
        rpc: _ResponsiveSmokeRpc(),
        reader: _ResponsiveSmokeReader(),
      ),
    );

    addTearDown(() async {
      await AppRepository.disposeSupabase();
    });

    final request = find.text('Request blood').first;
    await tester.ensureVisible(request);
    await tester.pumpAndSettle();
    await tester.tap(request);
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Post a blood request'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    // Scheduling regression: selecting Saturday must rebuild the Time list
    // to the published half-day hours (8–11), not keep a weekday hour that
    // the selected day does not offer.
    final dayDropdown = find.byType(DropdownButton<DateTime>);
    await tester.ensureVisible(dayDropdown);
    await tester.pumpAndSettle();

    final saturday = repo
        .bloodBankSlots(days: 14)
        .firstWhere((slot) => slot.weekday == DateTime.saturday);
    final saturdayDay = DateTime(
      saturday.year,
      saturday.month,
      saturday.day,
    );
    final dayButton = tester.widget<DropdownButton<DateTime>>(dayDropdown);
    final saturdayMenuItem = dayButton.items!.singleWhere(
      (item) => item.value == saturdayDay,
    );

    // The popup's overlay can make a text finder resolve the label behind the
    // active menu. Invoke the actual menu item's selected value through the
    // same callback used by DropdownButton, then verify the rebuilt UI.
    expect(dayButton.onChanged, isNotNull);
    dayButton.onChanged!(saturdayMenuItem.value);
    await tester.pumpAndSettle();

    final timeDropdown = tester.widget<DropdownButton<int>>(
      find.byType(DropdownButton<int>),
    );
    expect(
      timeDropdown.items!.map((item) => item.value).toList(),
      TabangRepository.bloodBankSaturdayHours,
    );
    expect(timeDropdown.value, saturday.hour);
    expect(tester.takeException(), isNull);
  });

  testWidgets('find donor map switch and list fit a 360 px phone', (
    tester,
  ) async {
    await usePhone(tester);
    final donor = repo.userById('USR-001')!;
    await tester.pumpWidget(host(FindDonorPage(user: donor)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // The blood-type row is wider than a phone; a visible scrollbar is the
    // only cue that more chips sit off-screen.
    expect(find.byKey(const ValueKey('mapChipScrollbar')), findsOneWidget);

    // The split handle belongs to the map/list boundary, not the Donors tab:
    // it stays available on Facilities and Drives too.
    final splitHandle = find.byKey(const ValueKey('mapSplitHandle'));
    final donationTabs = find.byType(SegmentedButton<int>);
    await tester.tap(
      find.descendant(of: donationTabs, matching: find.text('Facilities')),
    );
    await tester.pumpAndSettle();
    expect(splitHandle, findsOneWidget);
    await tester.tap(
      find.descendant(of: donationTabs, matching: find.text('Drives')),
    );
    await tester.pumpAndSettle();
    expect(splitHandle, findsOneWidget);
    await tester.tap(
      find.descendant(of: donationTabs, matching: find.text('Donors')),
    );
    await tester.pumpAndSettle();

    // Tapping the divider collapses the donor list; the restore bubble brings
    // the balanced split back with one tap.
    await tester.tap(splitHandle);
    await tester.pumpAndSettle();
    expect(find.text('Show donor list'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('Show donor list'));
    await tester.pumpAndSettle();
    expect(find.text('Show donor list'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('inventory booked slots fit a 360 px phone', (tester) async {
    await usePhone(tester);
    final staff = repo.userById('USR-010')!;

    await tester.pumpWidget(host(InventoryManagementPage(currentUser: staff)));
    await tester.pumpAndSettle();

    final booked = find.textContaining('Booked slots');
    await tester.ensureVisible(booked);
    await tester.pumpAndSettle();
    await tester.tap(booked);
    await tester.pumpAndSettle();

    expect(find.text('Awaiting verification'), findsWidgets);
    // Every request now carries documents and a booked slot, so the queue is
    // longer and the first pending row can sit below the fold. Scroll the row
    // itself into view and tap the card (its InkWell), not the label.
    final pendingRow = find
        .ancestor(
          of: find.textContaining('Awaiting verification').first,
          matching: find.byType(InkWell),
        )
        .first;
    await tester.ensureVisible(pendingRow);
    await tester.pumpAndSettle();
    await tester.tap(pendingRow);
    await tester.pumpAndSettle();
    // Verification lives only in the row's details now, so the opened slot must
    // offer the verify action.
    expect(find.text('Verify and open'), findsWidgets);
    expect(tester.takeException(), isNull);

    // Close the details before exercising the other tabs: the dialog is modal,
    // so leaving it open would make the next tab taps land on its barrier.
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    // The restyled request queue and the removed-units ledger fit too. The
    // tab row sits above the queue, so scroll it back into view first.
    final requestsTab = find.text('Requests');
    await tester.ensureVisible(requestsTab);
    await tester.pumpAndSettle();
    await tester.tap(requestsTab);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final removedTab = find.textContaining('Removed units');
    await tester.ensureVisible(removedTab);
    await tester.pumpAndSettle();
    await tester.tap(removedTab);
    await tester.pumpAndSettle();
    expect(
      find.text('No removed units'),
      findsOneWidget,
      reason: 'a fresh session has no ledger removals',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('statistics hierarchy fits a 360 px phone', (tester) async {
    await usePhone(tester);

    await tester.pumpWidget(host(const AdminOverviewPage()));
    await tester.pumpAndSettle();

    expect(find.text('Statistics'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('admin Home notification shortcut opens its action', (
    tester,
  ) async {
    await usePhone(tester);
    var opened = false;

    await tester.pumpWidget(
      host(
        AdminOverviewPage(
          unreadNotificationCount: 2,
          onOpenNotifications: () => opened = true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final shortcut = find.byTooltip('Notifications · 2 unread');
    expect(shortcut, findsOneWidget);
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    expect(opened, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('slim sidebar keeps its icons centred without a pin', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: TabangTheme.light,
        home: DonorShell(
          user: repo.userById('USR-001')!,
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
          compactNav: true,
          railPinned: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getRect(find.byKey(const ValueKey('donorShellPageViewport'))).left,
      74,
      reason: 'slim mode reserves only the icon rail width',
    );
    expect(find.byTooltip('Pin sidebar'), findsNothing);
    expect(find.byTooltip('Unpin sidebar'), findsNothing);

    final itemRect = tester.getRect(find.byTooltip('Blood Bank'));
    final iconRect = tester.getRect(find.byIcon(Icons.inventory_2_outlined));
    expect((iconRect.center.dx - itemRect.center.dx).abs(), lessThan(1.5));
    expect((iconRect.center.dy - itemRect.center.dy).abs(), lessThan(1.5));
    expect(itemRect.width, lessThan(80));

    // The desktop rail no longer expands on hover; the saved Settings mode
    // controls its width, so the viewport inset remains stable.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(30, 120));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(const Offset(30, 120));
    await tester.pumpAndSettle();
    expect(find.text('Digos City'), findsNothing);
    expect(
      tester.getRect(find.byKey(const ValueKey('donorShellPageViewport'))).left,
      74,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('admin sidebar follows Settings width without a pin', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: TabangTheme.light,
        home: AdminShell(
          user: repo.userById('USR-011')!,
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
          compactNav: true,
          railPinned: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getRect(find.byKey(const ValueKey('adminShellPageViewport'))).left,
      68,
      reason: 'slim admin mode reserves only the icon rail width',
    );
    expect(find.byTooltip('Pin sidebar'), findsNothing);
    expect(find.byTooltip('Unpin sidebar'), findsNothing);

    // Switching the root preference to extended updates the shell without a
    // sidebar pin interaction.
    await tester.pumpWidget(
      MaterialApp(
        theme: TabangTheme.light,
        home: AdminShell(
          user: repo.userById('USR-011')!,
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
          compactNav: false,
          railPinned: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getRect(find.byKey(const ValueKey('adminShellPageViewport'))).left,
      232,
      reason: 'extended admin mode reserves the full navigation rail',
    );
    expect(find.text('Chapter console'), findsOneWidget);
    expect(find.byTooltip('Pin sidebar'), findsNothing);
    expect(find.byTooltip('Unpin sidebar'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('staff phone navigation fits without a notifications tab', (
    tester,
  ) async {
    await usePhone(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: TabangTheme.light,
        home: AdminShell(
          user: repo.userById('USR-011')!,
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Removing Notifications leaves four destinations, which fit at phone
    // width without requiring a horizontal scrollbar.
    expect(find.byKey(const ValueKey('adminPhoneNavScrollbar')), findsNothing);
    expect(find.text('Overview'), findsWidgets);
    expect(find.text('Operations'), findsWidgets);
    expect(find.text('Messages'), findsWidgets);
    expect(find.text('Users'), findsWidgets);
    expect(find.text('Moderation'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('slim rails setting hides the bottom-bar labels', (tester) async {
    await usePhone(tester);
    await tester.pumpWidget(
      host(
        DonorShell(
          user: repo.userById('USR-001')!,
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
          compactNav: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.labelBehavior, NavigationDestinationLabelBehavior.alwaysHide);
    // Icons stay; the names under them disappear.
    expect(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byIcon(Icons.home),
      ),
      findsOneWidget,
    );
    // The label widget stays in the tree (Material keeps it for semantics)
    // but is faded to zero, so the name is not visible under the icon.
    final labelFade = tester.widget<FadeTransition>(
      find
          .ancestor(
            of: find.descendant(
              of: find.byType(NavigationBar),
              matching: find.text('Home'),
            ),
            matching: find.byType(FadeTransition),
          )
          .first,
    );
    expect(labelFade.opacity.value, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('message badge clears when the conversation is read', (
    tester,
  ) async {
    await usePhone(tester);
    await tester.pumpWidget(
      host(
        DonorShell(
          user: repo.userById('USR-001')!,
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Other destinations now carry unlabeled "new activity" dots, so pick the
    // navigation badge that actually carries the message count label.
    Badge messageBadge() => tester
        .widgetList<Badge>(
          find.descendant(
            of: find.byType(NavigationBar),
            matching: find.byType(Badge),
          ),
        )
        .firstWhere((badge) => badge.label != null);

    expect(repo.unreadMessageCountFor('USR-001'), 2);
    expect(messageBadge().isLabelVisible, isTrue);

    // Reading a conversation notifies the repository; the shell listens so the
    // rail and bottom-bar badge clear without a tab switch.
    repo.markThreadRead('ROOM-101', 'USR-001');
    await tester.pumpAndSettle();

    expect(messageBadge().isLabelVisible, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'phone bottom bar hides while scrolling and returns on scroll up',
    (tester) async {
      await usePhone(tester);
      await tester.pumpWidget(
        host(
          DonorShell(
            user: repo.userById('USR-001')!,
            themeMode: ThemeMode.light,
            onThemeModeChanged: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The six destinations need more than 360 px, so the bar scrolls and
      // carries a scrollbar at its top edge.
      expect(
        find.byKey(const ValueKey('donorPhoneNavScrollbar')),
        findsOneWidget,
      );

      double barHeight() => tester
          .getSize(find.byKey(const ValueKey('phoneNavigationBar')))
          .height;
      expect(barHeight(), 80);

      final feed = find
          .descendant(
            of: find.byType(DiscoverPage),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Scrollable &&
                  widget.axisDirection == AxisDirection.down,
            ),
          )
          .first;

      await tester.drag(feed, const Offset(0, -420));
      await tester.pumpAndSettle();
      expect(barHeight(), 0, reason: 'scrolling toward the end hides the bar');

      await tester.drag(feed, const Offset(0, 140));
      await tester.pumpAndSettle();
      expect(barHeight(), 80, reason: 'scrolling back up restores the bar');

      // Fling to the very end. Once the page cannot scroll further down the
      // bar must pin itself instead of leaving the user without navigation.
      await tester.fling(feed, const Offset(0, -6000), 6000);
      await tester.pumpAndSettle();
      expect(
        barHeight(),
        80,
        reason: 'the bar returns at the bottom of the list',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('phone account menu has no bottom-bar pin action', (
    tester,
  ) async {
    await usePhone(tester);
    await tester.pumpWidget(
      host(
        DonorShell(
          user: repo.userById('USR-001')!,
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bar = find.byKey(const ValueKey('phoneNavigationBar'));
    expect(tester.getSize(bar).height, 80);

    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();
    expect(find.text('Pin bottom bar'), findsNothing);
    expect(find.text('Unpin bottom bar'), findsNothing);

    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings switches update immediately', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: TabangTheme.light,
        home: Scaffold(body: _SettingsHost(user: repo.userById('USR-001')!)),
      ),
    );
    await tester.pumpAndSettle();

    Switch switchFor(String label) {
      final row = find
          .ancestor(of: find.text(label), matching: find.byType(Row))
          .first;
      return tester.widget<Switch>(
        find.descendant(of: row, matching: find.byType(Switch)),
      );
    }

    expect(switchFor('Slim navigation rails').value, isFalse);
    expect(switchFor('Keep sidebar extended').value, isTrue);
    expect(find.text('slim=off extended=on'), findsOneWidget);

    await tester.tap(find.text('Slim navigation rails'));
    await tester.pumpAndSettle();
    expect(switchFor('Slim navigation rails').value, isTrue);
    expect(switchFor('Keep sidebar extended').value, isFalse);
    expect(find.text('slim=on extended=off'), findsOneWidget);

    await tester.tap(find.text('Keep sidebar extended'));
    await tester.pumpAndSettle();
    expect(switchFor('Slim navigation rails').value, isFalse);
    expect(switchFor('Keep sidebar extended').value, isTrue);
    expect(find.text('slim=off extended=on'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('offline status banner remains visible while disconnected', (
    tester,
  ) async {
    final offline = OfflineSyncService.instance;
    await offline.stop();

    final repository = SupabaseRepository(
      auth: _ResponsiveSmokeAuth(),
      rpc: _ResponsiveSmokeRpc(),
    );
    await AppRepository.initializeSupabaseForTesting(repository);
    addTearDown(() async {
      await offline.stop();
      await AppRepository.disposeSupabase();
    });

    // Exercise banner visibility without invoking secure storage or a
    // network probe; those belong to OfflineSyncService integration tests.
    offline.setConnectionStateForTesting(isOnline: false);

    await tester.pumpWidget(
      MaterialApp(
        theme: TabangTheme.light,
        home: const Scaffold(
          body: Column(
            children: [
              OfflineStatusBanner(),
              Expanded(child: SizedBox.expand()),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    final notice = find.byKey(
      const ValueKey('offlineStatusBannerViewport'),
    );
    expect(notice, findsOneWidget);
    expect(tester.getSize(notice).height, greaterThan(0));

    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(milliseconds: 320));
    expect(
      tester.getSize(notice).height,
      greaterThan(0),
      reason: 'the offline warning remains visible until the connection returns',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile editor and avatar picker fit a phone', (
    tester,
  ) async {
    await usePhone(tester);
    final user = repo.userById('USR-038')!;

    await tester.pumpWidget(host(ProfilePage(user: user)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Change avatar'));
    await tester.pumpAndSettle();
    expect(find.text('Choose your profile photo'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Edit profile'));
    await tester.pumpAndSettle();
    expect(find.text('Edit profile'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings and feedback dialog fit a 320 px phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final donor = repo.userById('USR-001')!;

    await tester.pumpWidget(
      host(
        SettingsPage(
          user: donor,
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
          compactNav: false,
          onCompactNavChanged: (_) {},
          railPinned: false,
          onRailPinnedChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(host(AboutHelpPage(user: donor)));
    await tester.pumpAndSettle();

    final faqTab = find.descendant(
      of: find.byType(SegmentedButton<int>),
      matching: find.text('FAQ'),
    );
    await tester.tap(faqTab);
    await tester.pumpAndSettle();

    final contactStaffButton = find.text('Contact chapter staff');
    await tester.ensureVisible(contactStaffButton);
    await tester.pumpAndSettle();
    await tester.tap(contactStaffButton);
    await tester.pumpAndSettle();

    expect(find.text('Message chapter staff'), findsOneWidget);
    expect(find.text('What is this about?'), findsOneWidget);
    expect(find.text('Message'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
 
}

/// Minimal owner for the settings preference props, mirroring how the root
/// app and the shells share them.
class _SettingsHost extends StatefulWidget {
  const _SettingsHost({required this.user});

  final AppUser user;

  @override
  State<_SettingsHost> createState() => _SettingsHostState();
}

class _SettingsHostState extends State<_SettingsHost> {
  ThemeMode theme = ThemeMode.light;
  bool compactNav = false;
  bool railPinned = true;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          'slim=${compactNav ? 'on' : 'off'} extended=${railPinned ? 'on' : 'off'}',
        ),
        Expanded(
          child: SettingsPage(
            user: widget.user,
            themeMode: theme,
            onThemeModeChanged: (value) => setState(() => theme = value),
            compactNav: compactNav,
            onCompactNavChanged: (value) => setState(() => compactNav = value),
            railPinned: railPinned,
            onRailPinnedChanged: (value) => setState(() => railPinned = value),
          ),
        ),
      ],
    );
  }
}
