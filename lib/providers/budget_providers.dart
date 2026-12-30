import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/budget.dart';
import '../models/exchange_rate.dart';
import '../models/subscription.dart';
import '../services/budget_service.dart';
import '../services/currency_service.dart';
import '../utils/money.dart';
import '../utils/spend_history.dart';
import 'category_providers.dart';
import 'currency_providers.dart';
import 'subscription_providers.dart';
import 'today_provider.dart';

/// Budget service singleton provider
final budgetServiceProvider = Provider<BudgetService>((ref) {
  return BudgetService();
});

/// The stored budget settings, limits in the currency they were set in.
/// Screens want [displayBudgetProvider].
class BudgetNotifier extends StateNotifier<BudgetSettings> {
  BudgetNotifier(this._budgetService, this._ref) : super(BudgetSettings()) {
    _loadSettings();
    // A budget from before limits had a currency: note the current one while
    // it is still the one the limits were typed in.
    if (state.currency == null && state.hasAnyLimit) {
      state = state.copyWith(currency: _ref.read(displayCurrencyProvider));
      _budgetService.saveSettings(state);
    }
  }

  final BudgetService _budgetService;
  final Ref _ref;

  void _loadSettings() {
    state = _budgetService.getSettings();
  }

  /// Limits are typed in the display currency, and all of them share one:
  /// bring the stored ones over before adding to them. False when the
  /// exchange rate for that is missing; nothing is changed then.
  Future<bool> _switchToDisplayCurrency() async {
    final display = _ref.read(displayCurrencyProvider);
    final (:settings, :converted) = _inDisplayCurrency(
      state,
      display: display,
      currencyService: _ref.read(currencyServiceProvider),
      rates: _ref.read(exchangeRatesProvider).value,
    );
    if (!converted && settings.hasAnyLimit) return false;
    await _budgetService.saveSettings(settings.copyWith(currency: display));
    return true;
  }

  /// Update overall monthly budget ([amount] in the display currency; null
  /// removes it). False when it couldn't be saved for want of exchange rates.
  Future<bool> setOverallBudget(double? amount) async {
    if (amount != null && !await _switchToDisplayCurrency()) return false;
    await _budgetService.setOverallBudget(amount);
    _loadSettings();
    return true;
  }

  /// Update category budget, like [setOverallBudget].
  Future<bool> setCategoryBudget(String categoryName, double? amount) async {
    if (amount != null && !await _switchToDisplayCurrency()) return false;
    await _budgetService.setCategoryBudget(categoryName, amount);
    _loadSettings();
    return true;
  }

  /// Toggle budget alerts
  Future<void> toggleAlerts(bool enabled) async {
    await _budgetService.toggleAlerts(enabled);
    _loadSettings();
  }

  /// Set warning threshold
  Future<void> setWarningThreshold(double threshold) async {
    await _budgetService.setWarningThreshold(threshold);
    _loadSettings();
  }

  /// Hide the budget alert for a day (BudgetService.shouldShowAlert).
  Future<void> dismissAlert() async {
    await _budgetService.markAlertShown();
    _loadSettings();
  }

  /// Clear all budgets
  Future<void> clearAllBudgets() async {
    await _budgetService.clearAllBudgets();
    _loadSettings();
  }
}

/// Stored budget settings provider
final budgetSettingsProvider = StateNotifierProvider<BudgetNotifier, BudgetSettings>((ref) {
  final budgetService = ref.watch(budgetServiceProvider);
  return BudgetNotifier(budgetService, ref);
});

/// A budget to compare with spending. `converted` is false when the exchange
/// rate is missing: the limits are then still in their own currency and prove
/// nothing.
typedef DisplayBudget = ({BudgetSettings settings, bool converted});

/// [settings] with its limits in [display]. Not rounded, as they are stored
/// that way: a limit nobody edits is the same again once the currency is.
DisplayBudget _inDisplayCurrency(
  BudgetSettings settings, {
  required String display,
  required CurrencyService currencyService,
  required ExchangeRateCache? rates,
}) {
  final from = settings.currency ?? display;
  if (from == display) {
    return (settings: settings.copyWith(currency: display), converted: true);
  }
  final rate = currencyService.convertOrNull(
    amount: 1,
    from: from,
    to: display,
    rates: rates,
  );
  if (rate == null) return (settings: settings, converted: false);
  return (
    settings: settings.withLimits((limit) => limit * rate, currency: display),
    converted: true,
  );
}

/// The budget with its limits in the display currency, to the cent.
final displayBudgetProvider = Provider<DisplayBudget>((ref) {
  final (:settings, :converted) = _inDisplayCurrency(
    ref.watch(budgetSettingsProvider),
    display: ref.watch(displayCurrencyProvider),
    currencyService: ref.watch(currencyServiceProvider),
    rates: ref.watch(exchangeRatesProvider).value,
  );
  return (settings: settings.withLimits(roundMoney), converted: converted);
});

/// Whether prices can't be converted yet because there are no exchange rates
/// at all, as after installing without a connection. ₹1,000 would count as
/// \$1,000.
final awaitingRatesProvider = Provider<bool>((ref) {
  final display = ref.watch(displayCurrencyProvider);
  final rates = ref.watch(exchangeRatesProvider).value ??
      ref.watch(currencyServiceProvider).getCachedRates();
  if (rates != null) return false;
  final subs = ref.watch(subscriptionProvider).value ?? const [];
  return subs.any((sub) => sub.currency != display);
});

/// The limits to compare spending with: none until they, and the prices, are
/// converted.
final _comparableBudgetProvider = Provider<BudgetSettings>((ref) {
  final (:settings, :converted) = ref.watch(displayBudgetProvider);
  final comparable = converted && !ref.watch(awaitingRatesProvider);
  return comparable ? settings : BudgetSettings();
});

/// Budget usage percentage provider (0.0 to 1.0+)
final budgetUsageProvider = Provider<double?>((ref) {
  final settings = ref.watch(_comparableBudgetProvider);
  final totalSpend = ref.watch(convertedTotalSpendProvider);

  if (!settings.hasBudget) return null;

  final budgetService = ref.read(budgetServiceProvider);
  return budgetService.calculateUsage(totalSpend, settings.overallMonthlyBudget);
});

/// Budget status provider
final budgetStatusProvider = Provider<BudgetStatus>((ref) {
  final settings = ref.watch(_comparableBudgetProvider);
  final totalSpend = ref.watch(convertedTotalSpendProvider);
  final budgetService = ref.read(budgetServiceProvider);

  return budgetService.getStatus(totalSpend, settings);
});

/// Remaining budget provider
final remainingBudgetProvider = Provider<double?>((ref) {
  final settings = ref.watch(_comparableBudgetProvider);
  final totalSpend = ref.watch(convertedTotalSpendProvider);
  final budgetService = ref.read(budgetServiceProvider);

  return budgetService.calculateRemaining(totalSpend, settings.overallMonthlyBudget);
});

/// Category budget status provider (family)
final categoryBudgetStatusProvider = Provider.family<BudgetStatus, String>((ref, categoryName) {
  final settings = ref.watch(_comparableBudgetProvider);
  final categorySpend = ref.watch(categorySpendByNameProvider)[categoryName] ?? 0.0;
  final budgetService = ref.read(budgetServiceProvider);

  return budgetService.getCategoryStatus(categoryName, categorySpend, settings);
});

/// Category spend keyed by category **display name** (converted to display
/// currency). Distinct from analytics' `categorySpendProvider`, which is keyed
/// by the `SubscriptionCategory` enum.
final categorySpendByNameProvider = Provider<Map<String, double>>((ref) {
  final subscriptions = ref.watch(subscriptionProvider).value ?? [];
  final monthlyCost = ref.watch(myMonthlyCostProvider);
  final categoryOf = ref.watch(categoryOfProvider);

  final Map<String, double> categorySpend = {};
  for (final sub in subscriptions) {
    if (!sub.isArchived && sub.deletedAt == null) {
      // Custom category name when the sub is filed under one.
      final categoryName = categoryOf(sub).name;
      final converted = monthlyCost(sub);
      categorySpend[categoryName] = (categorySpend[categoryName] ?? 0) + converted;
    }
  }

  return categorySpend.map((k, v) => MapEntry(k, roundMoney(v)));
});

/// Should show budget alert provider
final shouldShowBudgetAlertProvider = Provider<bool>((ref) {
  final settings = ref.watch(displayBudgetProvider).settings;
  final status = ref.watch(budgetStatusProvider);
  final budgetService = ref.read(budgetServiceProvider);

  if (!ref.watch(displayBudgetProvider).converted) return false;
  return budgetService.shouldShowAlert(settings, status);
});

/// Calendar cash-flow view of the current month against the budget.
///
/// Distinct from the gauge's monthly-equivalent numbers: this sums the
/// charges that actually land on the statement this month, so an annual
/// bill counts in full in its renewal month instead of as 1/12th.
class BudgetForecast {
  const BudgetForecast({
    required this.billedSoFar,
    required this.upcoming,
    required this.upcomingCount,
  });

  /// Pure core: split this calendar month's real charges into already-billed
  /// (1st → [today]) and still-to-come ([today]+1 → month end). [convertedCharge]
  /// returns what a sub's bill on a given date costs in display currency, so
  /// this stays currency-agnostic and unit-testable. Archived subs count up to
  /// the day they were archived; deleted ones and non-positive charges (free
  /// trials with no post-trial price) are skipped.
  factory BudgetForecast.forMonth({
    required List<Subscription> subscriptions,
    required DateTime today,
    required double Function(Subscription sub, DateTime date) convertedCharge,
  }) {
    final day = DateTime(today.year, today.month, today.day);
    final monthStart = DateTime(day.year, day.month, 1);
    final monthEnd = DateTime(day.year, day.month + 1, 0);

    double billed = 0;
    double upcoming = 0;
    var upcomingCount = 0;

    for (final sub in subscriptions) {
      for (final date in billedDates(sub, monthStart, monthEnd)) {
        final charge = convertedCharge(sub, date);
        if (charge <= 0) continue;
        if (date.isAfter(day)) {
          upcoming += charge;
          upcomingCount++;
        } else {
          billed += charge;
        }
      }
    }

    return BudgetForecast(
      billedSoFar: roundMoney(billed),
      upcoming: roundMoney(upcoming),
      upcomingCount: upcomingCount,
    );
  }

  /// Charges from the 1st through today (inclusive), display currency.
  final double billedSoFar;

  /// Charges after today through month end, display currency.
  final double upcoming;

  /// Number of renewals still to come this month.
  final int upcomingCount;

  /// Where the month ends up if nothing changes.
  double get projected => roundMoney(billedSoFar + upcoming);
}

/// Null without a budget, and while a bill of this month can't be converted.
final budgetForecastProvider = Provider<BudgetForecast?>((ref) {
  final settings = ref.watch(_comparableBudgetProvider);
  if (!settings.hasBudget) return null;

  final subscriptions = ref.watch(subscriptionProvider).value ?? [];
  final displayCurrency = ref.watch(displayCurrencyProvider);
  final rates = ref.watch(exchangeRatesProvider).value;
  final service = ref.read(currencyServiceProvider);
  final shareOf = ref.watch(myShareOfProvider);

  ref.watch(todayProvider);
  var complete = true;
  final forecast = BudgetForecast.forMonth(
    subscriptions: [...subscriptions, ...ref.watch(datedArchivedProvider)],
    today: clock.now(),
    // My share of each bill, like every other personal total, at the price
    // it had that day.
    convertedCharge: (sub, date) {
      final charge = priceOn(sub, date);
      final converted = service.convertOrNull(
        amount: charge.price * shareOf(sub),
        from: charge.currency,
        to: displayCurrency,
        rates: rates,
      );
      if (converted == null) complete = false;
      return converted ?? 0;
    },
  );
  return complete ? forecast : null;
});
