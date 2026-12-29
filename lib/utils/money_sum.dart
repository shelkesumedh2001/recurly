import 'money.dart';

/// An amount and what it is in.
typedef Money = ({double amount, String currency});

/// A total of amounts that may not all be convertible: kept per currency, as
/// ₹1,000 and \$20 have no sum without an exchange rate.
class MoneySum {
  final Map<String, double> _amounts = {};

  void add(Money money) => _amounts.update(
        money.currency,
        (sum) => sum + money.amount,
        ifAbsent: () => money.amount,
      );

  /// The amounts above zero in whole cents, by currency.
  Map<String, double> get amounts => {
        for (final MapEntry(:key, :value) in _amounts.entries)
          if (roundMoney(value) > 0) key: roundMoney(value),
      };

  /// As one text, like "\$20.00 + 1,000.00 INR", with [currency] first. Nothing
  /// at all is zero in [currency].
  String format(
    String Function(double amount, String currency) format, {
    required String currency,
  }) {
    final parts = amounts;
    if (parts.isEmpty) return format(0, currency);
    final own = parts.remove(currency);
    return [
      if (own != null) format(own, currency),
      for (final MapEntry(:key, :value) in parts.entries) format(value, key),
    ].join(' + ');
  }
}
