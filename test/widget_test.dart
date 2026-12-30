import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:monthglass/main.dart';
import 'package:monthglass/models/budget.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/models/sync_status.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/budget_providers.dart';
import 'package:monthglass/providers/household_providers.dart';
import 'package:monthglass/providers/preferences_providers.dart';
import 'package:monthglass/providers/subscription_providers.dart';
import 'package:monthglass/providers/sync_providers.dart';
import 'package:monthglass/screens/budget_settings_screen.dart';
import 'package:monthglass/screens/home_screen.dart';
import 'package:monthglass/screens/main_navigation.dart';
import 'package:monthglass/screens/onboarding_screen.dart';
import 'package:monthglass/services/budget_service.dart';
import 'package:monthglass/services/credit_card_service.dart';
import 'package:monthglass/services/currency_service.dart';
import 'package:monthglass/services/custom_category_service.dart';
import 'package:monthglass/services/database_service.dart';
import 'package:monthglass/services/notification_service.dart';
import 'package:monthglass/services/preferences_service.dart';
import 'package:monthglass/services/sync_service.dart';
import 'package:monthglass/services/theme_service.dart';
import 'package:monthglass/utils/constants.dart';
import 'package:monthglass/utils/price_change.dart';
import 'package:monthglass/utils/spend_history.dart';
import 'package:monthglass/widgets/add_subscription_sheet.dart';
import 'package:monthglass/widgets/analytics/budget_gauge.dart';
import 'package:monthglass/widgets/theme/theme_preview_card.dart';

/// Boots the real app shell (MonthglassApp → MainNavigation → HomeScreen)
/// against mocked Firebase, a fake Firestore, and temp-dir Hive boxes.
/// Catches provider-wiring and startup regressions the unit tests can't.
void main() {
  late Directory tempDir;

  setUpAll(() async {
    setupFirebaseCoreMocks();
    await Firebase.initializeApp();

    tempDir = await Directory.systemTemp.createTemp('monthglass_smoke_');
    Hive.init(tempDir.path);
    DatabaseService.registerAdapters();

    // Services normally initialized by main(): each just opens a Hive box,
    // which works fine on a plain Hive.init (no path_provider needed).
    DatabaseService().debugSetSubscriptionsBox(
      await Hive.openBox<Subscription>('smoke_subscriptions'),
    );
    await PreferencesService().initialize();
    await ThemeService().initialize();
    await BudgetService().initialize();
    await CustomCategoryService().initialize();
    await CreditCardService().initialize();
    await CurrencyService().initialize();

    SyncService.debugFirestoreOverride = FakeFirebaseFirestore();
  });

  tearDownAll(() async {
    SyncService.debugFirestoreOverride = null;
    await tempDir.delete(recursive: true);
  });

  /// Seed the first-run onboarding flag so a test controls whether it boots
  /// into onboarding or straight into the home shell.
  ///
  /// Must go through [WidgetTester.runAsync]: the Hive put is real disk I/O,
  /// which never completes inside testWidgets' FakeAsync zone — awaiting it
  /// directly hangs the test until the 10-minute timeout.
  Future<void> setOnboardingComplete(WidgetTester tester, bool complete) async {
    await tester.runAsync(
      () => PreferencesService().updatePreferences(
        PreferencesService().getPreferences().copyWith(
              onboardingComplete: complete,
            ),
      ),
    );
  }

  Widget bootApp({List<Override> overrides = const []}) => ProviderScope(
        overrides: [
          // Signed-out session: FirebaseAuth's real stream needs platform
          // channels that don't exist in tests.
          authStateProvider.overrideWith((ref) => Stream.value(null)),
          ...overrides,
        ],
        child: const MonthglassApp(),
      );

  testWidgets('App smoke test', (WidgetTester tester) async {
    // Already-onboarded user boots straight into the home shell.
    await setOnboardingComplete(tester, true);

    await tester.pumpWidget(bootApp());
    await tester.pump();

    // The app shell built without crashing and reached the main navigation.
    expect(find.byType(MonthglassApp), findsOneWidget);
    expect(find.byType(MainNavigation), findsOneWidget);
  });

  testWidgets('a camera beside the side rail moves the pages only once',
      (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 700);
    addTearDown(tester.view.reset);
    await setOnboardingComplete(tester, true);
    await tester.pumpWidget(bootApp());
    await tester.pump();

    double gap() =>
        tester.getTopLeft(find.text('Monthglass')).dx -
        tester.getTopRight(find.byType(NavigationRail)).dx;
    final usual = gap();

    tester.view.padding = const FakeViewPadding(left: 60);
    await tester.pump();
    expect(gap(), usual);
  });

  testWidgets('Home shows the full app name on a narrow phone',
      (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    await setOnboardingComplete(tester, true);

    // The test font is far wider than a real one, so rows below the title
    // overflow at this width. Only the title is under test here.
    final reportError = FlutterError.onError;
    FlutterError.onError = (details) {
      if (!details.exceptionAsString().contains('overflowed')) {
        reportError?.call(details);
      }
    };
    await tester.pumpWidget(bootApp());
    await tester.pump();
    FlutterError.onError = reportError;

    final title = find.descendant(
      of: find.byType(AppBar),
      matching: find.text(AppConstants.appName),
    );
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: title, matching: find.byType(RichText)),
    );
    expect(
      paragraph.size.width,
      greaterThanOrEqualTo(paragraph.getMaxIntrinsicWidth(double.infinity)),
      reason: 'The name must shrink to fit, not get cut off',
    );
    // Laid out in full isn't enough: it must also be painted in full, between
    // the screen edge and the first action.
    final painted = tester.getRect(title);
    expect(painted.left, greaterThanOrEqualTo(0));
    expect(
      painted.right,
      lessThanOrEqualTo(tester.getRect(find.byTooltip('Search')).left),
    );
  });

  testWidgets('a subscription reminder opens Home from another page',
      (WidgetTester tester) async {
    await setOnboardingComplete(tester, true);
    await tester.pumpWidget(bootApp());
    await tester.pump();
    final navigator = tester.state<NavigatorState>(
      find.ancestor(
        of: find.byType(MainNavigation),
        matching: find.byType(Navigator),
      ),
    );
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    unawaited(navigator.push<void>(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text('A page'))),
    ),);
    await settle();
    expect(find.text('A page'), findsOneWidget);

    NotificationService().tappedPayload.value = 'sub-1';
    await settle();
    expect(find.text('A page'), findsNothing);

    // A sheet may hold something half typed, so it stays.
    unawaited(showModalBottomSheet<void>(
      context: navigator.context,
      builder: (_) => const Text('A sheet'),
    ),);
    await settle();
    NotificationService().tappedPayload.value = 'sub-1';
    await settle();
    expect(find.text('A sheet'), findsOneWidget);
  });

  testWidgets('a subscription reminder leaves a page with unsaved input open',
      (WidgetTester tester) async {
    await setOnboardingComplete(tester, true);
    await tester.pumpWidget(bootApp());
    await tester.pump();
    final navigator = tester.state<NavigatorState>(
      find.ancestor(
        of: find.byType(MainNavigation),
        matching: find.byType(Navigator),
      ),
    );
    Future<void> tapReminder() async {
      NotificationService().tappedPayload.value = 'sub-1';
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    unawaited(navigator.push<void>(
      MaterialPageRoute(builder: (_) => const BudgetSettingsScreen()),
    ),);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField).first, '250');
    await tapReminder();
    expect(find.text('250'), findsOneWidget);

    // The same amount as is saved, however it is written.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(BudgetSettingsScreen)),
    );
    await tester.runAsync(
      () => container
          .read(budgetSettingsProvider.notifier)
          .setOverallBudget(250),
    );
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, '250.00');
    await tapReminder();
    expect(find.byType(BudgetSettingsScreen), findsNothing);
  });

  testWidgets('beside the side rail a page makes room for the keyboard once',
      (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 600);
    tester.view.padding = const FakeViewPadding(left: 40);
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    addTearDown(tester.view.reset);
    await setOnboardingComplete(tester, true);
    await tester.pumpWidget(bootApp());
    await tester.pump();
    expect(find.byType(NavigationRail), findsOneWidget);
    final page = MediaQuery.of(tester.element(find.byType(HomeScreen)));
    expect(page.viewInsets.bottom, 0);
    expect(page.padding.left, 0);
  });

  testWidgets('turning the phone keeps the pages as they are',
      (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 900);
    addTearDown(tester.view.reset);
    await setOnboardingComplete(tester, true);
    await tester.pumpWidget(bootApp());
    await tester.pump();
    await tester.tap(find.byTooltip('Search'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Net');
    await tester.pump();
    final home = tester.state(find.byType(HomeScreen));

    for (final size in const [Size(900, 400), Size(400, 900)]) {
      tester.view.physicalSize = size;
      await tester.pump();
      expect(
        find.byType(NavigationRail),
        size.width > size.height ? findsOneWidget : findsNothing,
      );
      expect(tester.state(find.byType(HomeScreen)), same(home));
      expect(find.widgetWithText(TextField, 'Net'), findsOneWidget);
    }
  });

  testWidgets('the add button stays off the app bar above the keyboard',
      (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 360);
    addTearDown(tester.view.reset);
    await setOnboardingComplete(tester, true);
    await tester.pumpWidget(bootApp());
    await tester.pump();
    // The page without subscriptions has no such button.
    await tester.tap(find.byTooltip('Search'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'gym');
    await tester.pump();
    expect(find.byTooltip('Add subscription'), findsOneWidget);
    // A window this low has it, too.
    tester.view.physicalSize = const Size(500, 250);
    await tester.pump();
    expect(find.byTooltip('Add subscription'), findsOneWidget);
    tester.view.physicalSize = const Size(800, 360);
    tester.view.viewInsets = const FakeViewPadding(bottom: 230);
    await tester.pump();
    expect(find.byTooltip('Add subscription'), findsNothing);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    expect(find.byTooltip('Add subscription'), findsOneWidget);
  });

  testWidgets('the question about reminders waits for the page on top',
      (WidgetTester tester) async {
    await setOnboardingComplete(tester, true);
    final box = Hive.box<Subscription>('smoke_subscriptions');
    await tester.runAsync(
      () => box.put(
        'synced',
        Subscription(
          id: 'synced',
          name: 'Netflix',
          price: 15.49,
          currency: 'USD',
          billingCycle: BillingCycle.monthly,
          category: SubscriptionCategory.entertainment,
          firstBillDate: DateTime(2026, 1, 22),
          createdAt: DateTime(2026),
        ),
      ),
    );
    addTearDown(() => tester.runAsync(() => box.delete('synced')));
    await tester.pumpWidget(
      bootApp(
        overrides: [
          notificationServiceProvider
              .overrideWithValue(_StubNotificationService(permission: false)),
        ],
      ),
    );
    await tester.pump();
    final home = tester.element(find.byType(MainNavigation));
    final navigator = Navigator.of(home);
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    // Signing in: the sync is done before the sign-in page has closed.
    unawaited(navigator.push<void>(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text('Sign in'))),
    ),);
    await settle();
    ProviderScope.containerOf(home).read(firstSyncDoneProvider.notifier).state =
        true;
    await settle();
    expect(find.text('Want a heads-up before it bills?'), findsNothing);

    navigator.pop();
    await settle();
    expect(find.text('Want a heads-up before it bills?'), findsOneWidget);
  });

  testWidgets('an empty Home has one button to add a subscription',
      (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    await setOnboardingComplete(tester, true);

    // The test font is far wider than a real one, so a hint overflows its row.
    final reportError = FlutterError.onError;
    FlutterError.onError = (details) {
      if (!details.exceptionAsString().contains('overflowed')) {
        reportError?.call(details);
      }
    };
    await tester.pumpWidget(bootApp());
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    FlutterError.onError = reportError;

    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.text('Add subscription'), findsOneWidget);
  });

  testWidgets("the others' subscriptions follow the chosen order, too",
      (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(700, 2000);
    addTearDown(tester.view.reset);
    Subscription theirs(String name, {required int day, double price = 5}) =>
        Subscription(
          id: name,
          name: name,
          price: price,
          billingCycle: BillingCycle.yearly,
          firstBillDate: DateTime(clock.now().year + 1, 1, day),
          category: SubscriptionCategory.other,
          createdAt: DateTime(2026),
          ownerUid: 'uid-sam',
        );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authStateProvider.overrideWith((ref) => Stream.value(null)),
          isInHouseholdProvider.overrideWithValue(true),
          spendViewModeProvider
              .overrideWith((ref) => SpendViewMode.householdTotal),
          partnerSubscriptionsProvider.overrideWith(
            (ref) => Stream.value([
              theirs('Movies', day: 20, price: 9),
              theirs('books', day: 10),
              theirs('Gym', day: 15, price: 40),
            ]),
          ),
        ],
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    List<String> listed() {
      final names = ['Movies', 'books', 'Gym'];
      double top(String name) => tester.getTopLeft(find.text(name)).dy;
      return names..sort((a, b) => top(a).compareTo(top(b)));
    }

    final prefs = ProviderScope.containerOf(
      tester.element(find.byType(HomeScreen)),
    ).read(preferencesProvider.notifier);
    Future<void> sortBy(HomeSortMode mode) async {
      await tester.runAsync(() => prefs.setHomeSortModeIndex(mode.index));
      await tester.pump(const Duration(seconds: 1));
    }

    addTearDown(
      () => tester.runAsync(
        () => prefs.setHomeSortModeIndex(HomeSortMode.date.index),
      ),
    );
    expect(listed(), ['books', 'Gym', 'Movies']);
    await sortBy(HomeSortMode.price);
    expect(listed(), ['Gym', 'Movies', 'books']);
    await sortBy(HomeSortMode.name);
    expect(listed(), ['books', 'Gym', 'Movies']);
  });

  testWidgets('the budget heading lines up with the card below it',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authStateProvider.overrideWith((ref) => Stream.value(null)),
          budgetUsageProvider.overrideWithValue(0.5),
          budgetStatusProvider.overrideWithValue(BudgetStatus.safe),
        ],
        child: const MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: BudgetGauge())),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(
      tester.getTopLeft(find.text('Budget')).dx,
      tester.getTopLeft(find.byType(BudgetGauge)).dx,
    );
  });

  testWidgets('Fresh install boots into the onboarding theme picker',
      (WidgetTester tester) async {
    await setOnboardingComplete(tester, false);

    await tester.pumpWidget(bootApp());
    await tester.pump();

    // Lands on the onboarding theme picker, not the home shell.
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(find.text('Get Started'), findsOneWidget);
    expect(find.byType(MainNavigation), findsNothing);
  });

  testWidgets('the themes to choose from are not stretched on a wide screen',
      (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: OnboardingScreen())),
    );
    for (final (size, perRow) in [
      (const Size(360, 1600), 2),
      (const Size(800, 1600), 3),
    ]) {
      tester.view.physicalSize = size;
      await tester.pump();
      final cards = find.byType(ThemePreviewCard);
      final top = tester.getTopLeft(cards.first).dy;
      expect(
        [
          for (final card in cards.evaluate())
            if (tester.getTopLeft(find.byWidget(card.widget)).dy == top) card,
        ],
        hasLength(perRow),
      );
    }
  });

  testWidgets('Get Started persists onboarding completion',
      (WidgetTester tester) async {
    await setOnboardingComplete(tester, false);

    // Pump the screen directly (not the full app shell) so the tap's effect
    // is observable without mounting MainNavigation's tabs/timers.
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: OnboardingScreen()),
      ),
    );
    await tester.pump();

    expect(container.read(preferencesProvider).onboardingComplete, isFalse);

    await tester.tap(find.text('Get Started'));
    // The notifier persists to Hive (real disk I/O) BEFORE flipping state,
    // and that write only completes on the real event loop — poll for it
    // inside runAsync, bounded so a regression fails fast instead of hanging.
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!container.read(preferencesProvider).onboardingComplete &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();

    expect(container.read(preferencesProvider).onboardingComplete, isTrue);
  });

  /// Next-bill-date field. The anchor arithmetic it feeds is pinned in
  /// billing_cycle_test ("the anchor contract"); what's guarded here is the
  /// wiring — that the date can't be skipped, that a day chip fills it, and
  /// that a stale date can't survive a cycle change. A successful save
  /// can't be driven from here: `addSubscription` schedules notifications,
  /// and NotificationService.initialize() needs platform channels that
  /// don't exist on the test host. That path is in the DEV_STATUS device
  /// batch.
  group('add sheet — next bill date', () {
    // Pinned early in the month on purpose. Material caps a bottom sheet
    // at 640dp wide, so the lazy chip row only ever builds roughly the
    // first dozen days — with the clock late in the month, every "still
    // ahead" day would sit past the end of the built range.
    final now = DateTime(2026, 7, 2);

    Future<void> openSheet(WidgetTester tester, {double width = 800}) async {
      // The form is taller than the default 800x600 surface, which parks
      // SAVE off-screen where taps silently miss. Widening past 640 buys
      // nothing — Material caps the sheet there.
      tester.view.physicalSize = Size(width, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authStateProvider.overrideWith((ref) => Stream.value(null)),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => const AddSubscriptionSheet(),
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('the currency can be read in full on a narrow phone',
        (WidgetTester tester) async {
      // The test font is far wider than a real one, so other rows overflow
      // at this width. Only the currency is under test here.
      final reportError = FlutterError.onError;
      FlutterError.onError = (details) {
        if (!details.exceptionAsString().contains('overflowed')) {
          reportError?.call(details);
        }
      };
      await openSheet(tester, width: 360);
      FlutterError.onError = reportError;

      final currency = find.textContaining('USD');
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: currency, matching: find.byType(RichText)),
      );
      expect(
        paragraph.size.width,
        greaterThanOrEqualTo(paragraph.getMaxIntrinsicWidth(double.infinity)),
        reason: 'The code must shrink to fit, not get cut off',
      );
      // Painted in full too, and left of the arrow.
      final arrow = find.descendant(
        of: find.ancestor(of: currency, matching: find.byType(InputDecorator)),
        matching: find.byIcon(Icons.arrow_drop_down),
      );
      expect(
        tester.getRect(currency).right,
        lessThanOrEqualTo(tester.getRect(arrow).left),
      );
    });

    testWidgets('starts empty rather than defaulting to a wrong date',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        await openSheet(tester);

        // The regression this replaces: the field defaulted to today and
        // was silently accepted, putting the next bill a full cycle out.
        expect(find.text('Select date'), findsOneWidget);
      });
    });

    testWidgets('blocks save until the next bill date is given',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        await openSheet(tester);

        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        expect(
          find.text(
            'Pick when this bills next so reminders land on the right day',
          ),
          findsOneWidget,
        );
        // Still open — nothing was written.
        expect(find.byType(AddSubscriptionSheet), findsOneWidget);
      });
    });

    testWidgets('Save shows the first error, however far up it is',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        await openSheet(tester);
        tester.view.physicalSize = const Size(800, 700);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Price'),
          '7.50',
        );
        // Twice, as the page grows once the price is in.
        for (var i = 0; i < 2; i++) {
          await tester.drag(
            find.byType(AddSubscriptionSheet),
            const Offset(0, -2000),
          );
          await tester.pumpAndSettle();
        }
        final name = find.widgetWithText(TextFormField, 'Service Name');
        expect(tester.getRect(name).bottom, lessThan(0));

        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        // The date is missing, too, but that is further down.
        expect(tester.getRect(name).top, greaterThan(0));
        expect(
          tester.getRect(find.text('Please enter a service name')).bottom,
          lessThan(700),
        );
      });
    });

    testWidgets('the keyboard stays closed after picking a date',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        await openSheet(tester);
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Price'),
          '7.50',
        );
        expect(tester.testTextInput.isVisible, isTrue);

        final date = find.text('Select date');
        await tester.ensureVisible(date);
        await tester.pumpAndSettle();
        await tester.tap(date);
        await tester.pumpAndSettle();
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        expect(find.text('Select date'), findsNothing);
        expect(tester.testTextInput.isVisible, isFalse);
      });
    });

    testWidgets('a day chip fills the date and clears the error',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        await openSheet(tester);
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('8'));
        await tester.pumpAndSettle();

        // The 8th is still ahead of the 2nd, so it means this month.
        expect(find.text('Wed, Jul 8, 2026'), findsOneWidget);
        expect(find.textContaining('Bills in 6 days'), findsOneWidget);
        expect(
          find.text(
            'Pick when this bills next so reminders land on the right day',
          ),
          findsNothing,
        );
      });
    });

    testWidgets('a day already past this month resolves to next month',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        await openSheet(tester);

        // The 1st has been and gone; the NEXT one is in August.
        await tester.tap(find.text('1'));
        await tester.pumpAndSettle();

        expect(find.text('Sat, Aug 1, 2026'), findsOneWidget);
      });
    });

    testWidgets('free trials hide the field — the trial end is the first bill',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        await openSheet(tester);
        expect(find.text('Next bill date'), findsOneWidget);

        await tester.tap(find.byType(Switch).first);
        await tester.pumpAndSettle();

        expect(find.text('Next bill date'), findsNothing);
      });
    });

    Future<void> switchToWeekly(WidgetTester tester) async {
      await tester.tap(find.byType(DropdownButtonFormField<BillingCycle>));
      await tester.pumpAndSettle();
      // Both the closed button's label and the open menu item match, so
      // take the menu item.
      await tester.tap(find.text('Weekly').last);
      await tester.pumpAndSettle();
    }

    testWidgets('shrinking the cycle drops a date it can no longer reach',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        await openSheet(tester);

        // Jul 10 is fine monthly (window reaches Aug 2) but unreachable
        // weekly (which reaches only Jul 9).
        await tester.tap(find.text('10'));
        await tester.pumpAndSettle();
        expect(find.text('Select date'), findsNothing);

        await switchToWeekly(tester);

        // Kept, it would have saved an anchor resolving to the wrong day.
        expect(find.text('Select date'), findsOneWidget);
      });
    });

    testWidgets('typing a shorter custom cycle does not eat the chosen date',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        await openSheet(tester);

        // Pick a date, then a custom cycle, then retype the day count.
        await tester.tap(find.text('8'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(DropdownButtonFormField<BillingCycle>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Custom').last);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Service Name'),
          'Gym',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Price'),
          '9.99',
        );

        // The old per-keystroke range check wiped the date the moment an
        // intermediate value like "1" made the window one day wide.
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Bill every (days)'),
          '1',
        );
        await tester.pump();

        expect(find.text('Wed, Jul 8, 2026'), findsOneWidget);

        // The validator backstop — not silent data loss — is what refuses
        // the now-out-of-range date.
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('more than one billing cycle away'),
          findsOneWidget,
        );
        expect(find.byType(AddSubscriptionSheet), findsOneWidget);
      });
    });

    testWidgets('chip highlight follows the tapped day, not the clamped date',
        (WidgetTester tester) async {
      // April has 30 days: tapping "31" resolves to Apr 30. The highlight
      // must stay on 31 — chip 30 lighting up after tapping 31 reads as a
      // broken tap to exactly the end-of-month users this field serves.
      await withClock(Clock.fixed(DateTime(2026, 4, 2)), () async {
        await openSheet(tester);

        // The chip row builds lazily; scroll to the end so 31 exists.
        final chipRow = find.descendant(
          of: find.byType(FormField<DateTime>),
          matching: find.byType(ListView),
        );
        await tester.drag(chipRow, const Offset(-1200, 0));
        await tester.pumpAndSettle();

        await tester.tap(find.text('31'));
        await tester.pumpAndSettle();

        // Reads each chip's declared Semantics(selected:) — the same flag
        // that drives the visual highlight — located by the chip's own
        // semantics label so no tree-order assumptions are involved.
        bool chipSelected(int day) {
          final semantics = tester.widget<Semantics>(
            find.byWidgetPredicate(
              (w) =>
                  w is Semantics &&
                  w.properties.label == 'Bills on day $day of the month',
            ),
          );
          return semantics.properties.selected ?? false;
        }

        // Resolved date clamps to the month's last day…
        expect(find.text('Thu, Apr 30, 2026'), findsOneWidget);
        // …but the selection reflects what the user asked for.
        expect(chipSelected(31), isTrue);
        expect(chipSelected(30), isFalse);
      });
    });

    testWidgets('switching a trial off drops the stale trial-end date',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        // Editing a trial seeds the field from nextBillDate, which for a
        // trial IS the trial end — potentially months out, far outside the
        // window a monthly sub can represent. Switching the trial off
        // reveals that field, and a stale value there would save an anchor
        // resolving a whole cycle early.
        final trialSub = Subscription(
          id: 't1',
          name: 'Trial',
          price: 0,
          billingCycle: BillingCycle.monthly,
          firstBillDate: DateTime(2026, 7, 1),
          category: SubscriptionCategory.entertainment,
          createdAt: DateTime(2026, 7, 1),
          isFreeTrial: true,
          trialEndDate: DateTime(2026, 12, 1),
          priceAfterTrial: 9.99,
        );

        tester.view.physicalSize = const Size(800, 3000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              authStateProvider.overrideWith((ref) => Stream.value(null)),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: AddSubscriptionSheet(subscription: trialSub),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Next bill date'), findsNothing);

        await tester.tap(find.byType(Switch).first);
        await tester.pumpAndSettle();

        expect(find.text('Next bill date'), findsOneWidget);
        expect(find.text('Select date'), findsOneWidget);
        expect(find.textContaining('Dec 1, 2026'), findsNothing);
      });
    });

    testWidgets('shrinking the cycle keeps a date that is still reachable',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        await openSheet(tester);

        // Jul 8 sits inside the weekly window (through Jul 9) too.
        await tester.tap(find.text('8'));
        await tester.pumpAndSettle();

        await switchToWeekly(tester);

        expect(find.text('Wed, Jul 8, 2026'), findsOneWidget);
      });
    });
  });

  /// Edit mode and the stored anchor. When the user never moved the bill
  /// date, saving must keep `firstBillDate` as stored: re-deriving it
  /// ratchets a years-old start date to one cycle ago, and a legacy date
  /// outside the one-cycle window would fail validation and block saves
  /// that never touched the date. The save's Hive write lands before
  /// notification scheduling (which needs platform channels the test host
  /// lacks), so the persisted subscription is observable here even though
  /// the sheet then reports the scheduling failure.
  group('edit sheet — stored anchor', () {
    final now = DateTime(2026, 7, 2);

    /// Each edit test gets its own subscriptions box. Driving a real save
    /// runs Hive's write chain partly inside the test's FakeAsync zone,
    /// which dies with the test while still holding the box's internal
    /// write lock — the NEXT test's first write on a shared box then waits
    /// on that orphaned lock forever.
    Future<void> seedIntoFreshBox(WidgetTester tester, Subscription sub) async {
      await tester.runAsync(() async {
        DatabaseService().debugSetSubscriptionsBox(
          await Hive.openBox<Subscription>('edit_anchor_${sub.id}'),
        );
        await DatabaseService().addSubscription(sub);
      });
    }

    Future<void> mountEditSheet(
      WidgetTester tester,
      Subscription sub, {
      bool inHousehold = false,
    }) async {
      tester.view.physicalSize = const Size(800, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // Pushed as a real modal route (not a Scaffold body): the save path
      // ends in Navigator.pop, which must have a route to pop.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authStateProvider.overrideWith((ref) => Stream.value(null)),
            if (inHousehold) isInHouseholdProvider.overrideWithValue(true),
            // The real singleton's plugin calls neither complete nor fail
            // promptly on the test host, and futures it leaves in flight
            // hang the NEXT test's save — stub it so the save chain runs
            // to completion inside this test.
            notificationServiceProvider
                .overrideWithValue(_StubNotificationService()),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => AddSubscriptionSheet(subscription: sub),
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    /// Tap Save and drive the save to completion. The chain interleaves
    /// real I/O (Hive writes only complete on the real event loop, which
    /// testWidgets' FakeAsync zone never runs on its own) with fake-zone
    /// frames, so alternate runAsync beats with pumps until the sheet pops
    /// — the observable end of a successful save. A plain pumpAndSettle
    /// deadlocks here: the sheet's spinner keeps scheduling frames until
    /// the real-loop write finishes, which pumpAndSettle never allows.
    Future<void> saveAndAwaitWrite(
      WidgetTester tester,
      bool Function() persisted,
    ) async {
      await tester.tap(find.text('Save'));
      var done = false;
      for (var i = 0; i < 100 && !done; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        done = persisted() &&
            find.byType(AddSubscriptionSheet).evaluate().isEmpty;
      }
      expect(done, isTrue, reason: 'save did not complete and pop the sheet');
      await tester.pumpAndSettle();
    }

    testWidgets('a price edit keeps the years-old start date',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        final sub = Subscription(
          id: 'edit-anchor-price',
          name: 'Oldtimer',
          price: 9.99,
          billingCycle: BillingCycle.monthly,
          firstBillDate: DateTime(2021, 1, 15),
          category: SubscriptionCategory.entertainment,
          createdAt: DateTime(2021, 1, 15),
        );
        await seedIntoFreshBox(tester, sub);

        await mountEditSheet(tester, sub);
        await tester.enterText(
          find.widgetWithText(TextFormField, '9.99'),
          '12.99',
        );
        await saveAndAwaitWrite(
          tester,
          () => DatabaseService().getSubscriptionById(sub.id)!.price == 12.99,
        );

        // The regression this pins: the save re-derived the anchor from
        // the (unmoved) next bill date, overwriting 2021-01-15 with
        // 2026-06-15 — and every later edit kept ratcheting it forward.
        final saved = DatabaseService().getSubscriptionById(sub.id)!;
        expect(saved.price, 12.99);
        expect(saved.firstBillDate, DateTime(2021, 1, 15));
      });
    });

    testWidgets('says who sees the subscription now',
        (WidgetTester tester) async {
      final sub = Subscription(
        id: 'edit-sharing',
        name: 'Gym',
        price: 9.99,
        billingCycle: BillingCycle.monthly,
        firstBillDate: DateTime(2026, 1, 15),
        category: SubscriptionCategory.entertainment,
        createdAt: DateTime(2026),
        sharedWithAll: false,
      );
      await seedIntoFreshBox(tester, sub);
      await mountEditSheet(tester, sub, inHousehold: true);
      expect(find.text('Only you can see it'), findsOneWidget);

      // On another device, while the form is open.
      Future<void> change(Subscription changed) async {
        await tester
            .runAsync(() => DatabaseService().updateSubscription(changed));
        final element = tester.element(find.byType(AddSubscriptionSheet));
        await tester.runAsync(
          () => ProviderScope.containerOf(element)
              .read(subscriptionProvider.notifier)
              .loadSubscriptions(),
        );
        await tester.pumpAndSettle();
      }

      await change(
        sub.copyWith(sharing: (withAll: true, at: DateTime(2026, 2))),
      );
      expect(find.text('Only you can see it'), findsNothing);
      await change(
        sub.copyWith(
          splitWith: [
            {'uid': 'uid-b', 'sharePercent': 50.0, 'accepted': false},
          ],
        ),
      );
      expect(
        find.text('Split subscriptions are always visible'),
        findsOneWidget,
      );
    });

    testWidgets('a new price on the day a trial ends counts for its bill',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(DateTime(2026, 7, 2, 10)), () async {
        final today = DateTime(now.year, now.month, now.day);
        final sub = Subscription(
          id: 'edit-trial-day',
          name: 'Trialled',
          price: 0,
          billingCycle: BillingCycle.monthly,
          firstBillDate: today,
          category: SubscriptionCategory.entertainment,
          createdAt: DateTime(2026, 6),
          isFreeTrial: true,
          trialEndDate: today,
          priceAfterTrial: 10,
        );
        await seedIntoFreshBox(tester, sub);
        await mountEditSheet(tester, sub);
        final field = find.widgetWithText(TextFormField, '10');
        await tester.ensureVisible(field);
        await tester.enterText(field, '15');
        await saveAndAwaitWrite(
          tester,
          () =>
              DatabaseService().getSubscriptionById(sub.id)!.priceAfterTrial ==
              15,
        );
        final saved = DatabaseService().getSubscriptionById(sub.id)!;
        expect(priceOn(saved, DateTime(2026, 7)).price, 10);
        expect(priceOn(saved, today).price, 15);
        expect(priceOn(saved, DateTime(2026, 9)).price, 15);
        expect(priceSinceLastChange(saved), 15);
        // Also after the trial is extended.
        final extended = saved.copyWith(trialEndDate: DateTime(2026, 8));
        expect(priceSinceLastChange(extended), 15);
      });
    });

    testWidgets('an untouched out-of-window date no longer blocks a rename',
        (WidgetTester tester) async {
      await withClock(Clock.fixed(now), () async {
        // Legacy data: a future-dated anchor two weeks out. nextBillDate
        // returns it as-is, and the weekly window only reaches Jul 9 — so
        // the seeded date fails the window check unless edit mode exempts
        // the untouched value.
        final sub = Subscription(
          id: 'edit-anchor-window',
          name: 'Faraway',
          price: 4.99,
          billingCycle: BillingCycle.weekly,
          firstBillDate: DateTime(2026, 7, 16),
          category: SubscriptionCategory.entertainment,
          createdAt: DateTime(2026, 6, 1),
        );
        await seedIntoFreshBox(tester, sub);

        await mountEditSheet(tester, sub);
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Faraway'),
          'Faraway Plus',
        );
        await saveAndAwaitWrite(
          tester,
          () =>
              DatabaseService().getSubscriptionById(sub.id)!.name ==
              'Faraway Plus',
        );

        expect(
          find.text(
            'That is more than one billing cycle away — pick the very '
            'next bill',
          ),
          findsNothing,
        );
        final saved = DatabaseService().getSubscriptionById(sub.id)!;
        expect(saved.name, 'Faraway Plus');
        expect(saved.firstBillDate, DateTime(2026, 7, 16));
      });
    });
  });

  testWidgets('a new subscription is seen like all others, unless chosen',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final now = DateTime(2026, 7, 2);
    await withClock(Clock.fixed(now), () async {
      for (final (taps, sharing) in [
        (0, (withAll: true, at: neverChosen)),
        (1, (withAll: false, at: now)),
        (2, (withAll: true, at: now)),
      ]) {
        late _AddedSubs subs;
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey(taps),
            overrides: [
              authStateProvider.overrideWith((ref) => Stream.value(null)),
              isInHouseholdProvider.overrideWithValue(true),
              subscriptionProvider.overrideWith((ref) => subs = _AddedSubs(ref)),
            ],
            child: const MaterialApp(
              home: Scaffold(body: AddSubscriptionSheet()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Service Name'),
          'Gym',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Price'),
          '7.50',
        );
        await tester.tap(find.text('8'));
        for (var i = 0; i < taps; i++) {
          await tester.tap(find.text('Visible to household'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('Save'));
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(subs.added!.sharing, sharing, reason: '$taps');
      }
    });
  });

  testWidgets('a new subscription starts with the choice of the account',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authStateProvider.overrideWith((ref) => Stream.value(null)),
          isInHouseholdProvider.overrideWithValue(true),
          // The setting on the phone is still the one of another account.
          subscriptionProvider
              .overrideWith((ref) => _AddedSubs(ref)..sharesNew = false),
        ],
        child: const MaterialApp(home: Scaffold(body: AddSubscriptionSheet())),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Only you can see it'), findsOneWidget);
  });

  testWidgets('a new subscription stays private if the form said so',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    late _AddedSubs subs;
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith((ref) => Stream.value(null)),
        isInHouseholdProvider.overrideWithValue(true),
        subscriptionProvider.overrideWith((ref) => subs = _AddedSubs(ref)),
      ],
    );
    addTearDown(container.dispose);
    Future<void> choose({required bool shareAll}) async {
      // Only in memory: the choice arrives while the form is open.
      final preferences = container.read(preferencesProvider.notifier);
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      preferences.state =
          // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
          preferences.state.copyWith(householdShareAll: shareAll);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: AddSubscriptionSheet())),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Only you can see it'), findsNothing);
    // Chosen on another device while the form is open.
    await choose(shareAll: false);
    expect(find.text('Only you can see it'), findsOneWidget);
    await choose(shareAll: true);
    expect(find.text('Only you can see it'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Service Name'),
      'Gym',
    );
    await tester.enterText(find.widgetWithText(TextFormField, 'Price'), '7.50');
    await tester.tap(find.text('8'));
    await tester.tap(find.text('Save'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(subs.added!.sharedWithAll, isFalse);
  });

  testWidgets('template can be re-picked after dismissing the add sheet',
      (WidgetTester tester) async {
    // Regression: chip taps used to route through a global provider that
    // survived the sheet's dismissal. Re-tapping the same service then wrote
    // an identical value, which never notified, so the form stayed empty.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authStateProvider.overrideWith((ref) => Stream.value(null)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => const AddSubscriptionSheet(),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    Future<void> openSheetAndPickNetflix() async {
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Netflix'));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(TextFormField, 'Netflix'),
        findsOneWidget,
        reason: 'tapping the Netflix template must fill the name field',
      );
    }

    await openSheetAndPickNetflix();

    // Dismiss the sheet the way the system back button does.
    Navigator.of(tester.element(find.byType(AddSubscriptionSheet))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(AddSubscriptionSheet), findsNothing);

    await openSheetAndPickNetflix();
  });
}

/// Notes what the form adds instead of storing it.
class _AddedSubs extends SubscriptionNotifier {
  _AddedSubs(Ref ref)
      : super(DatabaseService(), _StubNotificationService(), ref);

  Subscription? added;
  bool? sharesNew;

  @override
  bool get sharesNewSubs => sharesNew ?? super.sharesNewSubs;

  @override
  Future<void> addSubscription(Subscription subscription) async =>
      added = subscription;
}

/// Every notification call the save path makes resolves immediately. The
/// real service is a closed singleton (private constructor), so this
/// implements-plus-noSuchMethod stands in for it; only Future-returning
/// members are ever reached from the save flow.
class _StubNotificationService implements NotificationService {
  _StubNotificationService({this.permission = true});

  final bool permission;

  @override
  Future<bool> hasPermission() async => permission;

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}
