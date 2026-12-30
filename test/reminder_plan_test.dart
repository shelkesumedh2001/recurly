import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/app_preferences.dart';
import 'package:monthglass/models/credit_card.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/services/notification_service.dart';

/// Which reminders a subscription or card gets, and when they appear.
void main() {
  Subscription sub({
    DateTime? firstBill,
    BillingCycle cycle = BillingCycle.monthly,
    int? customDays,
    DateTime? trialEnd,
    DateTime? createdAt,
    String currency = 'USD',
  }) =>
      Subscription(
        id: 'gym',
        name: 'Gym',
        price: 40,
        currency: currency,
        billingCycle: cycle,
        customDays: customDays,
        firstBillDate: firstBill ?? DateTime(2026, 1, 14),
        category: SubscriptionCategory.other,
        createdAt: createdAt ?? DateTime(2026, 1, 2),
        isFreeTrial: trialEnd != null,
        trialEndDate: trialEnd,
        priceAfterTrial: trialEnd == null ? null : 40,
      );

  final all = AppPreferences(
    reminder7DaysEnabled: true,
    reminder1DayEnabled: true,
    reminderOnDayEnabled: true,
  );

  List<Reminder> plan(Subscription s, AppPreferences prefs, DateTime now) =>
      withClock(
        Clock.fixed(now),
        () => NotificationService.remindersFor(s, prefs),
      );

  /// Without those that are due already and are only kept.
  List<Reminder> toCome(Subscription s, AppPreferences prefs, DateTime now) =>
      [
        for (final reminder in plan(s, prefs, now))
          if (reminder.fireAt.isAfter(now)) reminder,
      ];

  test('three bills ahead, at the chosen time, each id once', () {
    final reminders = plan(sub(), all, DateTime(2026, 12, 1, 12));
    expect(reminders.length, 12);
    expect({for (final r in reminders) r.id}.length, 12);
    expect(reminders.first.fireAt, DateTime(2026, 12, 7, 9));
    expect(reminders.first.title, 'Gym renews in 7 days');
    expect(reminders.last.fireAt, DateTime(2027, 2, 14, 9));
    expect(reminders.last.title, 'Gym renews today');
  });

  test("today's reminder stays all day, as Android may deliver it late", () {
    bool hasToday(DateTime now) => plan(sub(), all, now)
        .any((r) => r.fireAt == DateTime(2026, 12, 14, 9));
    expect(hasToday(DateTime(2026, 12, 14, 8, 50)), isTrue);
    expect(hasToday(DateTime(2026, 12, 14, 9, 10)), isTrue);
    expect(hasToday(DateTime(2026, 12, 14, 9, 40)), isTrue);
    expect(hasToday(DateTime(2026, 12, 14, 23)), isTrue);
    expect(hasToday(DateTime(2026, 12, 15, 0, 10)), isFalse);

    bool hasDayBefore(DateTime now) => plan(sub(), all, now)
        .any((r) => r.fireAt == DateTime(2026, 12, 13, 9));
    expect(hasDayBefore(DateTime(2026, 12, 13, 15)), isTrue);
    expect(hasDayBefore(DateTime(2026, 12, 14, 0, 10)), isFalse);
  });

  test('one due just before midnight stays a little into the next day', () {
    final late = all.copyWith(
      notificationTime: const TimeOfDayPreference(hour: 23, minute: 50),
    );
    bool hasDayBefore(DateTime now) => plan(sub(), late, now)
        .any((r) => r.fireAt == DateTime(2026, 12, 13, 23, 50));
    expect(hasDayBefore(DateTime(2026, 12, 14, 0, 10)), isTrue);
    expect(hasDayBefore(DateTime(2026, 12, 14, 0, 30)), isFalse);
  });

  test('a reminder about to arrive shares its id with no other', () {
    final reminders = plan(sub(), all, DateTime(2026, 12, 14, 9, 10));
    expect({for (final r in reminders) r.id}.length, reminders.length);
    final before = plan(sub(), all, DateTime(2026, 12, 14, 8, 50));
    int idOf(List<Reminder> list) => list
        .firstWhere((r) => r.fireAt == DateTime(2026, 12, 14, 9))
        .id;
    expect(idOf(reminders), idOf(before));
  });

  test('a reminder keeps its id as time passes', () {
    final ids = <DateTime, int>{};
    for (var day = 1; day <= 60; day++) {
      for (final r in plan(sub(), all, DateTime(2026, 12, day, 9, 5))) {
        expect(ids.putIfAbsent(r.fireAt, () => r.id), r.id);
      }
    }
    expect(ids.values.toSet(), hasLength(ids.length));
  });

  test('a bill every day still gets its reminders a week ahead', () {
    final daily = sub(firstBill: DateTime(2026, 12))
        .copyWith(billingCycle: BillingCycle.custom, customDays: 1);
    final reminders = toCome(
      daily,
      AppPreferences(
        reminder7DaysEnabled: true,
        reminder3DaysEnabled: false,
        reminder1DayEnabled: false,
        reminderOnDayEnabled: true,
      ),
      DateTime(2026, 12, 10, 12),
    );
    expect(reminders.where((r) => r.daysBefore == 7), hasLength(3));
    expect(reminders.where((r) => r.daysBefore == 0), hasLength(3));
  });

  test('always the right number of calendar days before the bill', () {
    // Covers the clock changes of any timezone the tests run in.
    for (var i = 0; i < 365; i++) {
      final bill = DateTime(2026, 6, 1 + i);
      for (final r in plan(
        sub(firstBill: bill),
        all,
        DateTime(bill.year, bill.month, bill.day - 10),
      ).where((r) => r.billDate == bill)) {
        expect(
          r.fireAt,
          DateTime(bill.year, bill.month, bill.day - r.daysBefore, 9),
        );
      }
    }
  });

  test('a cycle shorter than the lead time still gets reminders', () {
    final daily = sub(
      cycle: BillingCycle.custom,
      customDays: 1,
      firstBill: DateTime(2026, 12, 1),
    );
    final weekBefore = AppPreferences(
      reminder7DaysEnabled: true,
      reminder3DaysEnabled: false,
    );
    expect(
      toCome(daily, weekBefore, DateTime(2026, 12, 14, 12))
          .map((r) => r.fireAt),
      [
        DateTime(2026, 12, 15, 9),
        DateTime(2026, 12, 16, 9),
        DateTime(2026, 12, 17, 9),
      ],
    );
  });

  test('a trial ending tomorrow, added too late for its own reminder, gets '
      'the renewal-day one', () {
    final now = DateTime(2026, 12, 14, 20);
    final late = sub(trialEnd: DateTime(2026, 12, 15), createdAt: now);
    expect(toCome(late, all, now).first.title, 'Gym renews today');
    expect(toCome(late, all, now).first.fireAt, DateTime(2026, 12, 15, 9));

    final inTime = sub(
      trialEnd: DateTime(2026, 12, 15),
      createdAt: DateTime(2026, 12, 10),
    );
    expect(
      plan(inTime, all, now).any((r) => r.fireAt == DateTime(2026, 12, 15, 9)),
      isFalse,
    );
  });

  test('names the amount in its own currency', () {
    final yen = sub(currency: 'JPY');
    expect(
      plan(yen, all, DateTime(2026, 12, 1)).first.body,
      contains('Your ¥40 subscription'),
    );
  });

  test('nothing when every reminder is off', () {
    expect(
      plan(
        sub(),
        AppPreferences(reminder3DaysEnabled: false),
        DateTime(2026, 12, 1),
      ),
      isEmpty,
    );
  });

  test('card payments: three months ahead, never a week before', () {
    final card = CreditCardInfo(
      id: 'amex',
      name: 'Amex',
      cutoffDay: 1,
      dueDay: 31,
      createdAt: DateTime(2026),
    );
    final reminders = withClock(
      Clock.fixed(DateTime(2027, 2, 10)),
      () => NotificationService.cardReminders(card, all),
    );
    expect(
      reminders.where((r) => r.daysBefore == 0).map((r) => r.fireAt),
      [
        DateTime(2027, 2, 28, 9),
        DateTime(2027, 3, 31, 9),
        DateTime(2027, 4, 30, 9),
      ],
    );
    expect(reminders.any((r) => r.daysBefore == 7), isFalse);
  });
}
