import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/budget.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/exchange_rate.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/providers/budget_providers.dart';
import 'package:monthglass/providers/currency_providers.dart';
import 'package:monthglass/providers/subscription_providers.dart';

void main() {
  /// How much of a budget of $100 is used by a sub of 1000 [currency].
  Future<double?> usage(String currency, {ExchangeRateCache? rates}) async {
    final container = ProviderContainer(
      overrides: [
        displayCurrencyProvider.overrideWith(_Dollars.new),
        exchangeRatesProvider.overrideWith((ref) async => rates),
        subscriptionProvider.overrideWith((ref) => _Subs(currency)),
        convertedTotalSpendProvider.overrideWithValue(1000),
        displayBudgetProvider.overrideWithValue(
          (
            settings:
                BudgetSettings(currency: 'USD', overallMonthlyBudget: 100),
            converted: true,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(exchangeRatesProvider.future);
    return container.read(budgetUsageProvider);
  }

  test('a budget is not compared with prices that need a missing rate',
      () async {
    expect(await usage('INR'), isNull);
    expect(await usage('USD'), isNotNull);
  });

  test('a currency without a rate does not switch it off', () async {
    final rates = ExchangeRateCache(
      baseCurrency: 'USD',
      rates: {'EUR': 0.9},
      lastUpdated: DateTime(2026),
    );
    expect(await usage('RUB', rates: rates), isNotNull);
  });
}

class _Dollars extends DisplayCurrencyNotifier {
  _Dollars(super.ref) {
    state = 'USD';
  }
}

class _Subs extends StateNotifier<AsyncValue<List<Subscription>>>
    implements SubscriptionNotifier {
  _Subs(String currency)
      : super(
          AsyncData([
            Subscription(
              id: 'a',
              name: 'a',
              price: 1000,
              currency: currency,
              billingCycle: BillingCycle.monthly,
              firstBillDate: DateTime(2026),
              category: SubscriptionCategory.other,
              createdAt: DateTime(2026),
            ),
          ]),
        );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
