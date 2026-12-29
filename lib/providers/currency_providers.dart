import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/exchange_rate.dart';
import '../models/subscription.dart';
import '../services/budget_service.dart';
import '../services/currency_service.dart';
import '../services/database_service.dart';
import '../services/preferences_service.dart';
import '../utils/money.dart';
import '../utils/split_copies.dart';
import 'auth_providers.dart';
import 'preferences_providers.dart';
import 'subscription_providers.dart';
import 'today_provider.dart';

/// Currency service singleton provider
final currencyServiceProvider = Provider<CurrencyService>((ref) {
  return CurrencyService();
});

/// The currency totals are shown in.
final displayCurrencyProvider = StateNotifierProvider<DisplayCurrencyNotifier, String>((ref) {
  return DisplayCurrencyNotifier(ref);
});

/// Notifier for display currency that persists changes to preferences
class DisplayCurrencyNotifier extends StateNotifier<String> {
  DisplayCurrencyNotifier(this._ref) : super(_savedCurrency()) {
    final detected = _detect();
    if (detected != null) {
      // Version 1.0.8 worked it out the same way at every start, without
      // saving it: this is what the limits were last shown in.
      _noteBudgetCurrency(detected);
      state = detected;
      // Not while providers are being built.
      Future.microtask(() => _persist(detected, chosen: false));
    }
  }

  final Ref _ref;

  static String _savedCurrency() {
    try {
      return PreferencesService().getPreferences().displayCurrency;
    } catch (e) {
      return 'USD';
    }
  }

  /// The most common currency of the user's subscriptions, or null when the
  /// current one should stay: the user picked it, or some subscription is
  /// in it.
  String? _detect() {
    try {
      if (PreferencesService().getPreferences().displayCurrencyChosen) {
        return null;
      }
      final counts = <String, int>{};
      for (final sub in DatabaseService().getActiveSubscriptions()) {
        counts[sub.currency] = (counts[sub.currency] ?? 0) + 1;
      }
      if (counts.isEmpty || counts.containsKey(state)) return null;
      return (counts.entries.toList()
            ..sort((a, b) => b.value.compareTo(a.value)))
          .first
          .key;
    } catch (e) {
      return null;
    }
  }

  /// Budget limits from before they had a currency are in the one they were
  /// shown in: note it on them before that changes.
  void _noteBudgetCurrency(String shownIn) {
    try {
      final budget = BudgetService().getSettings();
      if (budget.currency == null && budget.hasAnyLimit) {
        BudgetService().saveSettings(budget.copyWith(currency: shownIn));
      }
    } catch (e) {
      debugPrint('Budget currency not noted: $e');
    }
  }

  /// Follow the subscriptions the first sync brought in, unless the user
  /// picked a currency.
  void detectFromSubscriptions() {
    final detected = _detect();
    if (detected == null) return;
    _noteBudgetCurrency(state);
    state = detected;
    _persist(detected, chosen: false);
  }

  /// The user picked [currency].
  void setCurrency(String currency) {
    _noteBudgetCurrency(state);
    state = currency;
    _persist(currency, chosen: true);
  }

  /// Through [preferencesProvider], which writes all preferences at once:
  /// saved behind its back, the choice was undone by the next setting.
  Future<void> _persist(String currency, {required bool chosen}) async {
    if (!mounted) return;
    try {
      await _ref
          .read(preferencesProvider.notifier)
          .setDisplayCurrency(currency, chosen: chosen);
    } catch (e) {
      debugPrint('Saving the display currency failed: $e');
    }
  }
}

/// Exchange rates provider (async).
///
/// Self-healing: FutureProvider caches its result forever, so an app
/// launched offline used to pin a failed fetch until restart (the only
/// other refresh hooks are post-sync-init — signed-in users only — and the
/// manual settings refresh). While rates are missing or stale, schedule a
/// periodic re-fetch so connectivity returning actually fixes the totals.
final exchangeRatesProvider = FutureProvider<ExchangeRateCache?>((ref) async {
  final service = ref.read(currencyServiceProvider);
  final rates = await service.getRates();

  if (rates == null || rates.isStale) {
    final retry = Timer(const Duration(seconds: 45), ref.invalidateSelf);
    ref.onDispose(retry.cancel);
  }
  return rates;
});

/// Refresh exchange rates
final refreshRatesProvider = Provider<Future<void> Function()>((ref) {
  return () async {
    final service = ref.read(currencyServiceProvider);
    await service.getRates(forceRefresh: true);
    ref.invalidate(exchangeRatesProvider);
  };
});

/// Last rates update time provider
final lastRatesUpdateProvider = Provider<DateTime?>((ref) {
  final rates = ref.watch(exchangeRatesProvider);
  return rates.whenData((r) => r?.lastUpdated).value;
});

/// Check if rates are stale (>24h old)
final ratesStaleProvider = Provider<bool>((ref) {
  final rates = ref.watch(exchangeRatesProvider);
  return rates.whenData((r) => r?.isStale ?? true).value ?? true;
});

/// True when at least one active sub's price can't actually be converted
/// to the display currency (no cached rates yet, or the pair is missing).
/// `convert()` silently passes the raw amount through in that case, so
/// every "converted" total on screen is mixing currencies — surface it.
final conversionUnavailableProvider = Provider<bool>((ref) {
  final subscriptions = ref.watch(subscriptionProvider).value ?? [];
  final displayCurrency = ref.watch(displayCurrencyProvider);
  final rates = ref.watch(exchangeRatesProvider).value;
  final service = ref.read(currencyServiceProvider);

  // Archived ones still count towards this month and the open card statement
  // for a while.
  ref.watch(todayProvider);
  final recently = clock.now().subtract(const Duration(days: 62));
  final counted = [
    ...subscriptions.where((s) => !s.isArchived && s.deletedAt == null),
    ...ref
        .watch(datedArchivedProvider)
        .where((s) => s.archivedAt!.isAfter(recently)),
  ];
  final currencies = {
    for (final sub in counted) ...{
      sub.currency,
      for (final change in sub.priceHistory ?? const <Map<String, dynamic>>[])
        if (change['currency'] case final String currency) currency,
    },
  };
  return currencies.any(
    (currency) =>
        service.convertOrNull(
          amount: 1,
          from: currency,
          to: displayCurrency,
          rates: rates,
        ) ==
        null,
  );
});

/// The fraction of a sub I pay (1 unless it's split — see
/// [myShareFraction]), for the signed-in user.
final myShareOfProvider = Provider<double Function(Subscription)>((ref) {
  final uid = ref.watch(currentFirebaseUserProvider)?.uid;
  return (sub) => myShareFraction(sub, uid);
});

/// What I pay per month for [Subscription], in the display currency.
///
/// Every personal total — Analytics, budgets, home widget,
/// export — counts my share of a split sub, the same rule as Home
/// "My share", for owner and partner alike. Only the household views
/// count full prices.
final myMonthlyCostProvider = Provider<double Function(Subscription)>((ref) {
  final displayCurrency = ref.watch(displayCurrencyProvider);
  final rates = ref.watch(exchangeRatesProvider).value;
  final service = ref.watch(currencyServiceProvider);
  final shareOf = ref.watch(myShareOfProvider);
  return (sub) => service.convert(
        amount: sub.monthlyEquivalent * shareOf(sub),
        from: sub.currency,
        to: displayCurrency,
        rates: rates,
      );
});

/// What I pay per month in total, in the display currency.
final convertedTotalSpendProvider = Provider<double>((ref) {
  final subscriptions = ref.watch(subscriptionProvider).value ?? [];
  final monthlyCost = ref.watch(myMonthlyCostProvider);

  double total = 0;
  for (final sub in subscriptions) {
    if (!sub.isArchived && sub.deletedAt == null) {
      total += monthlyCost(sub);
    }
  }

  return roundMoney(total);
});

/// Format amount in display currency
final formatCurrencyProvider = Provider.family<String, double>((ref, amount) {
  final displayCurrency = ref.watch(displayCurrencyProvider);
  final service = ref.read(currencyServiceProvider);
  return service.formatAmount(amount, displayCurrency);
});

/// Available currencies provider
final availableCurrenciesProvider = Provider<List<CurrencyInfo>>((ref) {
  return CurrencyInfo.all;
});

/// Get currency info by code
final currencyInfoProvider = Provider.family<CurrencyInfo?, String>((ref, code) {
  return CurrencyInfo.getByCode(code);
});
