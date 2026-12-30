import 'dart:io';

import 'package:clock/clock.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/models/theme_preferences.dart';
import 'package:monthglass/providers/analytics_providers.dart';
import 'package:monthglass/providers/app_icon_providers.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/credit_card_providers.dart';
import 'package:monthglass/screens/auth_screen.dart';
import 'package:monthglass/screens/credit_cards_screen.dart';
import 'package:monthglass/screens/onboarding_screen.dart';
import 'package:monthglass/services/app_icon_service.dart';
import 'package:monthglass/services/credit_card_service.dart';
import 'package:monthglass/services/theme_service.dart';
import 'package:monthglass/widgets/analytics/monthly_comparison_chip.dart';
import 'package:monthglass/widgets/analytics/subscription_count_chart.dart';
import 'package:monthglass/widgets/app_icon_picker.dart';
import 'package:monthglass/widgets/subscription_card.dart';

class _NoCards extends CreditCardNotifier {
  _NoCards(super.service, super.ref) {
    state = const [];
  }
}

/// The largest text Android offers, on a small phone. What doesn't fit there
/// must move or wrap, not get lost.
void main() {
  setUpAll(() async {
    setupFirebaseCoreMocks();
    await Firebase.initializeApp();
    // The test font is far wider than a real one, so nothing would fit.
    final fonts = '${Platform.environment['FLUTTER_ROOT']}'
        '/bin/cache/artifacts/material_fonts';
    final roboto = FontLoader('Roboto');
    for (final weight in ['Regular', 'Medium', 'Bold']) {
      final bytes = File('$fonts/Roboto-$weight.ttf').readAsBytesSync();
      roboto.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await roboto.load();
  });

  const small = Size(360, 640);

  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = small;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentFirebaseUserProvider.overrideWithValue(null),
          ...overrides,
        ],
        child: MaterialApp(
          theme: ThemeService().generateLightTheme(ThemePreferences()),
          home: home,
        ),
      ),
    );
    await tester.pump();
  }

  bool isCut(WidgetTester tester, String text) => tester
      .renderObject<RenderParagraph>(
        find.descendant(
          of: find.text(text),
          matching: find.byType(RichText),
        ),
      )
      .didExceedMaxLines;

  final trial = Subscription(
    id: 'trial',
    name: 'Cloud Storage',
    price: 0,
    priceAfterTrial: 12,
    billingCycle: BillingCycle.monthly,
    category: SubscriptionCategory.other,
    firstBillDate: DateTime(2026, 6, 20),
    createdAt: DateTime(2026),
    isFreeTrial: true,
    trialEndDate: DateTime(2026, 6, 20),
  );

  testWidgets('the name of a trial is not lost beside its badge',
      (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 6, 15, 12)), () async {
      await pump(
        tester,
        Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(20),
            child: SubscriptionCard(subscription: trial),
          ),
        ),
      );
      expect(isCut(tester, 'Cloud Storage'), isFalse);
      expect(find.text('TRIAL'), findsOneWidget);

      // In its details, no word is broken in two.
      await tester.tap(find.text('Cloud Storage'));
      await tester.pumpAndSettle();
      final title = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.text('Cloud Storage').last,
          matching: find.byType(RichText),
        ),
      );
      expect(
        title.size.width,
        greaterThanOrEqualTo(title.getMinIntrinsicWidth(double.infinity)),
      );
    });
  });

  testWidgets('every theme can be reached on the welcome page', (tester) async {
    await pump(tester, const OnboardingScreen());
    final last = find.text('Forest');
    await tester.scrollUntilVisible(last, 200);
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    expect(find.text('Get Started').hitTestable(), findsOneWidget);
  });

  testWidgets('the way to an account stays on the screen', (tester) async {
    await pump(tester, const AuthScreen());
    final signUp = find.text('Sign Up');
    await tester.ensureVisible(signUp);
    await tester.pumpAndSettle();
    expect(tester.getRect(signUp).right, lessThan(small.width));
  });

  testWidgets('the change since last month stays inside its box',
      (tester) async {
    await pump(
      tester,
      const Scaffold(
        body: Center(child: SizedBox(width: 260, child: MonthlyComparisonChip())),
      ),
      overrides: [
        monthlyComparisonProvider.overrideWithValue(
          MonthlyComparison(
            currentMonth: 2985.9,
            lastMonth: 1920.7,
            delta: 1065.2,
            percentChange: 55.4,
          ),
        ),
      ],
    );
    expect(find.textContaining('vs last month'), findsOneWidget);
    // It would report an overflow otherwise.
    expect(tester.takeException(), isNull);
  });

  testWidgets('the months under the growth chart keep apart', (tester) async {
    await pump(
      tester,
      const Scaffold(
        // As wide as in its card on Analytics.
        body: Padding(
          padding: EdgeInsets.all(40),
          child: SubscriptionCountChart(),
        ),
      ),
      overrides: [
        subscriptionCountOverTimeProvider.overrideWithValue([
          for (var month = 1; month <= 12; month++)
            SubscriptionCountData(month, 2026, month),
        ]),
      ],
    );
    await tester.pumpAndSettle();
    final months = [
      for (var month = 1; month <= 12; month++)
        find.text(DateFormat('MMM').format(DateTime(0, month))),
    ].where((name) => name.evaluate().isNotEmpty).map(tester.getRect).toList();
    expect(months.length, greaterThan(3));
    for (var i = 1; i < months.length; i++) {
      expect(months[i].left - months[i - 1].right, greaterThan(4));
    }
  });

  testWidgets('one button adds the first card', (tester) async {
    await pump(
      tester,
      const CreditCardsScreen(),
      overrides: [
        creditCardsProvider.overrideWith(
          (ref) => _NoCards(CreditCardService(), ref),
        ),
      ],
    );
    expect(find.text('Add card'), findsOneWidget);
  });

  testWidgets('a sheet is as tall as its content', (tester) async {
    await pump(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAppIconPicker(context),
            child: const Text('open'),
          ),
        ),
      ),
      overrides: [
        appIconProvider.overrideWith((ref) async => AppIcon.values.first),
      ],
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final hint = find.textContaining('The new icon can take');
    expect(tester.getRect(hint).bottom, lessThan(small.height));
  });
}
