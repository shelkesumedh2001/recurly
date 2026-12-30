import 'dart:io';

import 'package:clock/clock.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:monthglass/models/app_preferences.dart';
import 'package:monthglass/models/budget.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/exchange_rate.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/providers/analytics_providers.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/budget_providers.dart';
import 'package:monthglass/providers/credit_card_providers.dart';
import 'package:monthglass/providers/currency_providers.dart';
import 'package:monthglass/providers/preferences_providers.dart';
import 'package:monthglass/services/budget_service.dart';
import 'package:monthglass/services/credit_card_service.dart';
import 'package:monthglass/services/database_service.dart';
import 'package:monthglass/services/preferences_service.dart';

/// Currency choice, budget limits, card statements and price changes, on the
/// real services with an on-disk store.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  final now = DateTime(2026, 12, 14, 12);
  final rates = ExchangeRateCache(
    baseCurrency: 'USD',
    rates: {'INR': 80, 'EUR': 0.5},
    lastUpdated: DateTime(2026, 12, 14),
  );

  Subscription sub(
    String id, {
    double price = 10,
    String currency = 'USD',
    BillingCycle cycle = BillingCycle.monthly,
    DateTime? firstBill,
    String? cardId,
    List<Map<String, dynamic>>? priceHistory,
  }) =>
      Subscription(
        id: id,
        name: id,
        price: price,
        currency: currency,
        billingCycle: cycle,
        firstBillDate: firstBill ?? DateTime(2026, 1, 20),
        category: SubscriptionCategory.other,
        createdAt: DateTime(2026),
        cardId: cardId,
        priceHistory: priceHistory,
      );

  /// Signed out: Firebase Auth's listeners register and report nothing.
  void mockAuthChannels() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in ['registerIdTokenListener', 'registerAuthStateListener']) {
      messenger
        ..setMockMessageHandler(
          'dev.flutter.pigeon.firebase_auth_platform_interface'
          '.FirebaseAuthHostApi.$name',
          (_) async => const StandardMessageCodec().encodeMessage(['auth/$name']),
        )
        ..setMockMethodCallHandler(MethodChannel('auth/$name'), (_) async => null);
    }
  }

  setUpAll(() async {
    mockAuthChannels();
    setupFirebaseCoreMocks();
    await Firebase.initializeApp();
    dir = await Directory.systemTemp.createTemp('money_providers');
    Hive.init(dir.path);
    DatabaseService.registerAdapters();
    DatabaseService().debugSetSubscriptionsBox(
      await Hive.openBox<Subscription>('money_subs'),
    );
    await PreferencesService().initialize();
    await BudgetService().initialize();
    await CreditCardService().initialize();
  });

  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  setUp(() async {
    await DatabaseService().deleteAllSubscriptions();
    await PreferencesService().updatePreferences(AppPreferences());
    await BudgetService().saveSettings(BudgetSettings());
  });

  ProviderContainer container({ExchangeRateCache? withRates}) {
    final c = ProviderContainer(
      overrides: [
        currentFirebaseUserProvider.overrideWithValue(null),
        exchangeRatesProvider.overrideWith((ref) async => withRates ?? rates),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  group('display currency', () {
    test('survives another setting being saved afterwards', () async {
      final c = container()
        ..read(preferencesProvider); // loaded before the choice, as in the app
      c.read(displayCurrencyProvider.notifier).setCurrency('EUR');
      await pumpEventQueue();
      await c.read(preferencesProvider.notifier).completeOnboarding();

      final saved = PreferencesService().getPreferences();
      expect(saved.displayCurrency, 'EUR');
      expect(saved.onboardingComplete, isTrue);
      expect(container().read(displayCurrencyProvider), 'EUR');
    });

    test('survives another setting changed while it is being saved', () async {
      final c = container()..read(preferencesProvider);
      c.read(displayCurrencyProvider.notifier).setCurrency('EUR');
      await c.read(preferencesProvider.notifier).completeOnboarding();
      final saved = PreferencesService().getPreferences();
      expect((saved.displayCurrency, saved.onboardingComplete), ('EUR', true));
    });

    test('a chosen one is not replaced by the subscriptions\' own', () async {
      final c = container()
        ..read(displayCurrencyProvider.notifier).setCurrency('EUR');
      await pumpEventQueue();
      await DatabaseService().addSubscription(sub('a', currency: 'INR'));
      expect(container().read(displayCurrencyProvider), 'EUR');
      c.read(displayCurrencyProvider.notifier).detectFromSubscriptions();
      expect(c.read(displayCurrencyProvider), 'EUR');
    });

    test('an unchosen one follows them, and is saved for the widgets',
        () async {
      await DatabaseService().addSubscription(sub('a', currency: 'INR'));
      expect(container().read(displayCurrencyProvider), 'INR');
      await pumpEventQueue();
      final saved = PreferencesService().getPreferences();
      expect(saved.displayCurrency, 'INR');
      expect(saved.displayCurrencyChosen, isFalse);
    });
  });

  group('budget', () {
    Future<ProviderContainer> ready([ExchangeRateCache? r]) async {
      final c = container(withRates: r)
        ..listen(displayBudgetProvider, (_, __) {});
      await c.read(exchangeRatesProvider.future);
      return c;
    }

    double? limit(ProviderContainer c) =>
        c.read(displayBudgetProvider).settings.overallMonthlyBudget;

    test('a limit keeps its value when the currency changes', () async {
      final c = await ready();
      final budget = c.read(budgetSettingsProvider.notifier);
      await budget.setOverallBudget(49.75);
      await budget.setCategoryBudget('A', 5);
      c.read(displayCurrencyProvider.notifier).setCurrency('INR');
      expect(limit(c), 3980);
      expect(
        c.read(displayBudgetProvider).settings.getCategoryBudget('A'),
        400,
      );
      // And comes back exactly.
      c.read(displayCurrencyProvider.notifier).setCurrency('USD');
      expect(limit(c), 49.75);
    });

    test('a new limit brings the others into its currency', () async {
      final c = await ready();
      await c.read(budgetSettingsProvider.notifier).setCategoryBudget('A', 5);
      c.read(displayCurrencyProvider.notifier).setCurrency('INR');
      await c.read(budgetSettingsProvider.notifier).setOverallBudget(1000);
      final saved = BudgetService().getSettings();
      expect(saved.currency, 'INR');
      expect(saved.overallMonthlyBudget, 1000);
      expect(saved.categoryBudgets, {'A': 400});
    });

    test('limits nobody edits survive an edit in another currency', () async {
      final c = await ready();
      final budget = c.read(budgetSettingsProvider.notifier);
      final currency = c.read(displayCurrencyProvider.notifier)
        ..setCurrency('INR');
      await budget.setOverallBudget(5001);
      await budget.setCategoryBudget('A', 2500.50);
      await budget.setCategoryBudget('B', 999.99);

      currency.setCurrency('USD');
      await budget.setCategoryBudget('B', 12.34);
      // To the cent on screen.
      expect(limit(c), 62.51);

      currency.setCurrency('INR');
      expect(limit(c), 5001);
      expect(
        c.read(displayBudgetProvider).settings.categoryBudgets,
        {'A': 2500.50, 'B': 987.20},
      );
    });

    test('a budget from an older version is in the currency shown then',
        () async {
      await BudgetService()
          .saveSettings(BudgetSettings(overallMonthlyBudget: 100));
      final c = await ready();
      c.read(displayCurrencyProvider.notifier).setCurrency('EUR');
      expect(limit(c), 50);
      expect(BudgetService().getSettings().currency, 'USD');
      await pumpEventQueue();
    });

    test('no alert while the rate is missing', () async {
      await DatabaseService().addSubscription(sub('a', price: 500));
      final c = await ready(
        ExchangeRateCache(
          baseCurrency: 'USD',
          rates: {},
          lastUpdated: DateTime(2026, 12, 14),
        ),
      );
      await c.read(budgetSettingsProvider.notifier).setOverallBudget(100);
      expect(c.read(shouldShowBudgetAlertProvider), isTrue);
      c.read(displayCurrencyProvider.notifier).setCurrency('INR');
      expect(c.read(shouldShowBudgetAlertProvider), isFalse);

      // Nor is a new limit mixed in with those that can't be converted.
      final budget = c.read(budgetSettingsProvider.notifier);
      expect(await budget.setCategoryBudget('Music', 300), isFalse);
      final saved = BudgetService().getSettings();
      expect((saved.currency, saved.overallMonthlyBudget), ('USD', 100));
    });

    test('limits from before 1.1.0 keep the currency they were shown in',
        () async {
      await PreferencesService()
          .updatePreferences(AppPreferences(displayCurrency: 'USD'));
      await BudgetService()
          .saveSettings(BudgetSettings(overallMonthlyBudget: 5000));
      await DatabaseService().addSubscription(sub('a', currency: 'INR'));
      // Version 1.0.8 followed the subscriptions without saving it.
      final c = container();
      // The app asks for the currency before anything reads the budget.
      expect(c.read(displayCurrencyProvider), 'INR');
      c.listen(displayBudgetProvider, (_, __) {});
      await c.read(exchangeRatesProvider.future);
      expect(limit(c), 5000);
      expect(BudgetService().getSettings().currency, 'INR');
      await pumpEventQueue();
    });
  });

  test('a card statement counts every bill on it, charged ones included',
      () async {
    await withClock(Clock.fixed(now), () async {
      final card = await CreditCardService()
          .addCard(name: 'Amex', cutoffDay: 28, dueDay: 5);
      // Statement: Nov 29 to Dec 28.
      await DatabaseService().addSubscription(
        sub(
          'weekly',
          cycle: BillingCycle.weekly,
          firstBill: DateTime(2026, 11, 2),
          cardId: card.id,
        ),
      );
      await DatabaseService().addSubscription(
        sub('billed', firstBill: DateTime(2026, 1, 5), cardId: card.id),
      );
      await DatabaseService().addSubscription(sub('other card'));

      final c = container();
      await c.read(exchangeRatesProvider.future);
      final charges = c.read(cardStatementChargesProvider(card.id));
      expect(
        charges.map((x) => '${x.subscription.id} ${x.date.month}/${x.date.day}'),
        ['weekly 11/30', 'billed 12/5', 'weekly 12/7', 'weekly 12/14',
          'weekly 12/21', 'weekly 12/28',],
      );
      expect(c.read(cardStatementTotalProvider(card.id)), 60);
    });
  });

  test('a card statement has no total while a rate is missing', () async {
    await withClock(Clock.fixed(now), () async {
      final card = await CreditCardService()
          .addCard(name: 'Visa', cutoffDay: 28, dueDay: 5);
      await DatabaseService().addSubscription(
        sub('a', currency: 'INR', price: 1000, cardId: card.id),
      );
      Future<double?> total(Map<String, double> known) async {
        final c = container(
          withRates: ExchangeRateCache(
            baseCurrency: 'USD',
            rates: known,
            lastUpdated: now,
          ),
        );
        c.read(displayCurrencyProvider.notifier).setCurrency('USD');
        await c.read(exchangeRatesProvider.future);
        expect(c.read(cardStatementChargesProvider(card.id)), hasLength(1));
        return c.read(cardStatementTotalProvider(card.id));
      }

      expect(await total({}), isNull);
      expect(await total({'INR': 80}), 12.5);
      await pumpEventQueue();
    });
  });

  test('no forecast while an earlier price of this month needs a rate',
      () async {
    await withClock(Clock.fixed(now), () async {
      await DatabaseService().addSubscription(
        sub(
          'a',
          price: 12,
          firstBill: DateTime(2026, 1, 2),
          priceHistory: [
            {
              'price': 1000.0,
              'currency': 'INR',
              'date': DateTime(2026, 12, 10).toIso8601String(),
            },
          ],
        ),
      );
      Future<BudgetForecast?> forecast(Map<String, double> known) async {
        final c = container(
          withRates: ExchangeRateCache(
            baseCurrency: 'USD',
            rates: known,
            lastUpdated: now,
          ),
        );
        await c.read(exchangeRatesProvider.future);
        await c.read(budgetSettingsProvider.notifier).setOverallBudget(100);
        return c.read(budgetForecastProvider);
      }

      expect(await forecast({}), isNull);
      expect((await forecast({'INR': 80}))?.billedSoFar, 12.5);
      await pumpEventQueue();
    });
  });

  test('no forecast while an archived sub still needs a rate', () async {
    await withClock(Clock.fixed(now), () async {
      await DatabaseService().addSubscription(sub('a'));
      await DatabaseService().addSubscription(
        sub('b', currency: 'INR', price: 1000, firstBill: DateTime(2026, 12, 2))
            .copyWith(isArchived: true, archivedAt: DateTime(2026, 12, 10)),
      );
      Future<ProviderContainer> start(ExchangeRateCache? known) async {
        final c = ProviderContainer(
          overrides: [
            currentFirebaseUserProvider.overrideWithValue(null),
            exchangeRatesProvider.overrideWith((ref) async => known),
          ],
        );
        addTearDown(c.dispose);
        await c.read(exchangeRatesProvider.future);
        await c.read(budgetSettingsProvider.notifier).setOverallBudget(100);
        return c;
      }

      expect((await start(null)).read(budgetForecastProvider), isNull);
      expect(
        (await start(rates)).read(budgetForecastProvider)?.projected,
        22.5,
      );
      await pumpEventQueue();
    });
  });

  test('the forecast lists every bill of the next 30 days', () async {
    await withClock(Clock.fixed(now), () async {
      await DatabaseService().addSubscription(
        sub('daily', cycle: BillingCycle.custom, firstBill: now)
            .copyWith(customDays: 1),
      );
      final c = container();
      expect(c.read(upcomingRenewalsProvider).length, 30);
    });
  });

  test('a price change across currencies compares like with like', () async {
    final changed = sub(
      'a',
      price: 1200,
      currency: 'INR',
      priceHistory: [
        {'price': 10, 'currency': 'USD', 'date': '2026-11-01T00:00:00.000'},
      ],
    );
    final c = container();
    // $10 was ₹800, so +₹400 = +$5 a month.
    expect(
      computeTotalPriceChangeImpact(
        subs: [changed],
        currencyService: c.read(currencyServiceProvider),
        displayCurrency: 'USD',
        rates: rates,
      ),
      closeTo(5, 1e-9),
    );
  });
}
