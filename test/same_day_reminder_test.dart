import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/credit_card.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/services/notification_service.dart';

/// Reminders are rebuilt on every app start. On a billing day that must not
/// drop the "renews today" reminder that hasn't fired yet.
void main() {
  Subscription sub(
    DateTime firstBill, {
    DateTime? createdAt,
    DateTime? trialEnd,
    BillingCycle cycle = BillingCycle.monthly,
  }) =>
      Subscription(
        id: 'gym',
        name: 'Gym',
        price: 40,
        billingCycle: cycle,
        firstBillDate: firstBill,
        category: SubscriptionCategory.other,
        createdAt: createdAt ?? DateTime(2026, 1, 2),
        isFreeTrial: trialEnd != null,
        trialEndDate: trialEnd,
      );

  DateTime firstBill(Subscription s, DateTime now) => withClock(
        Clock.fixed(now),
        () => NotificationService.firstBillToRemind(s),
      );

  test('on a billing day, reminders start from today', () {
    final morning = DateTime(2026, 12, 14, 8);
    for (final s in [
      sub(DateTime(2026, 1, 14)),
      sub(DateTime(2026, 12, 7), cycle: BillingCycle.weekly),
      sub(DateTime(2026, 12, 14)), // first bill, added earlier
      sub(DateTime(2026, 10, 1), trialEnd: DateTime(2026, 10, 14)),
    ]) {
      expect(firstBill(s, morning), DateTime(2026, 12, 14));
    }
  });

  test('on other days, reminders start from the next bill', () {
    final s = sub(DateTime(2026, 1, 14));
    expect(firstBill(s, DateTime(2026, 12, 13, 23)), DateTime(2026, 12, 14));
    expect(firstBill(s, DateTime(2026, 12, 15)), DateTime(2027, 1, 14));
  });

  test('a sub added today and starting today gets no "renews today"', () {
    final s = sub(DateTime(2026, 12, 14), createdAt: DateTime(2026, 12, 14, 7));
    expect(firstBill(s, DateTime(2026, 12, 14, 8)), DateTime(2027, 1, 14));
  });

  test('card payments due today are included, short months too', () {
    DateTime due(int day, DateTime now) => withClock(
          Clock.fixed(now),
          () => NotificationService.firstDueToRemind(
            CreditCardInfo(
              id: 'amex',
              name: 'Amex',
              cutoffDay: 1,
              dueDay: day,
              createdAt: DateTime(2026),
            ),
          ),
        );
    expect(due(14, DateTime(2026, 12, 14, 8)), DateTime(2026, 12, 14));
    expect(due(14, DateTime(2026, 12, 15)), DateTime(2027, 1, 14));
    expect(due(31, DateTime(2027, 2, 28, 8)), DateTime(2027, 2, 28));
  });
}
