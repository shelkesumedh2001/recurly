import '../models/exchange_rate.dart';
import '../models/subscription.dart';
import '../services/account_ledger.dart';
import '../services/currency_service.dart';
import 'money.dart';

/// The last price change of a sub, both prices in its current currency.
class PriceChange {
  const PriceChange({required this.from, required this.to});

  final double from;
  final double to;

  double get amount => roundMoney(to - from);

  /// Null when it was free before (a percentage of nothing is meaningless).
  double? get percent => from > 0 ? (to - from) / from * 100 : null;
}

/// What [sub] costs since its last price change. Where that wasn't recorded
/// (before 1.1.0), a change made once its trial was over is taken for one of
/// the recurring price.
///
/// Not rounded to cents, as the old price of a member's copy isn't either.
double priceSinceLastChange(Subscription sub) {
  final last = sub.lastPriceChange;
  if (last?['factor'] case final num factor) {
    final price = (last!['price'] as num) * factor.toDouble();
    // 500.49999999999994 would be shown as 500 instead of 501.
    return double.parse(price.toStringAsFixed(6));
  }
  // It was free before.
  if (last?['newShare'] case final num price) return price.toDouble();
  // In a member's copy made by version 1.0.8 this is the full price.
  final me = AccountLedger().dataOwner;
  final isCopy = sub.ownerUid != null &&
      // Not known before the first sign-in with version 1.1.0.
      (me == null ? !sub.isSplit : sub.ownerUid != me);
  if (last?['newPrice'] case final num price when !isCopy) {
    return price.toDouble();
  }
  final changedAt = DateTime.tryParse(last?['date'] as String? ?? '');
  final end = sub.trialEndDate;
  if (!sub.isFreeTrial || changedAt == null || end == null) return sub.price;
  return changedAt.isBefore(DateTime(end.year, end.month, end.day))
      ? sub.price
      : sub.chargePerRenewal;
}

/// The last price change of [sub], or null when the old price was in another
/// currency and the exchange rate is missing.
PriceChange? lastPriceChangeOf(
  Subscription sub, {
  required CurrencyService currencyService,
  required ExchangeRateCache? rates,
}) {
  final last = sub.lastPriceChange;
  if (last == null) return null;
  final from = currencyService.convertOrNull(
    amount: (last['price'] as num).toDouble(),
    from: last['currency'] as String? ?? sub.currency,
    to: sub.currency,
    rates: rates,
  );
  return from == null ? null : PriceChange(from: from, to: priceSinceLastChange(sub));
}
