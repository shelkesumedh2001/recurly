import 'package:flutter/material.dart';

import '../models/credit_card.dart';
import '../models/subscription.dart';

/// A way of paying that isn't a tracked [CreditCardInfo].
class PaymentMethod {
  const PaymentMethod(this.id, this.label, this.icon);

  /// Stored in [Subscription.paymentMethod] and synced: never rename one.
  final String id;
  final String label;
  final IconData icon;
}

const List<PaymentMethod> kPaymentMethods = [
  PaymentMethod('credit_card', 'Credit card', Icons.credit_card_outlined),
  PaymentMethod('debit_card', 'Debit card', Icons.credit_card_outlined),
  PaymentMethod('upi', 'UPI', Icons.qr_code_2_outlined),
  PaymentMethod('paypal', 'PayPal', Icons.account_balance_wallet_outlined),
  PaymentMethod('google_play', 'Google Play', Icons.play_arrow_outlined),
  PaymentMethod('apple', 'Apple', Icons.phone_iphone_outlined),
  PaymentMethod(
    'bank_transfer',
    'Bank transfer',
    Icons.account_balance_outlined,
  ),
  PaymentMethod('gift_card', 'Gift card', Icons.card_giftcard_outlined),
  PaymentMethod('cash', 'Cash', Icons.payments_outlined),
  PaymentMethod('other', 'Other', Icons.more_horiz),
];

/// Display name for a stored method id. An id added by a newer version of
/// the app is shown as it is rather than hidden.
String paymentMethodLabel(String id) {
  for (final method in kPaymentMethods) {
    if (method.id == id) return method.label;
  }
  return id;
}

/// What [sub] is paid with: the tracked [card] when it exists on this
/// device, otherwise the payment method; null when neither is known.
String? paidWithLabel(Subscription sub, {CreditCardInfo? card}) {
  if (card != null) return card.name;
  final method = sub.paymentMethod;
  return method == null ? null : paymentMethodLabel(method);
}
