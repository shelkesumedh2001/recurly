import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/utils/billing_cycle.dart';
import 'package:monthglass/utils/card_dates.dart';

void main() {
  Subscription sub({
    required BillingCycle cycle,
    int? customDays,
    required DateTime firstBillDate,
  }) {
    return Subscription(
      id: 'p1',
      name: 'Proj',
      price: 9.99,
      billingCycle: cycle,
      firstBillDate: firstBillDate,
      category: SubscriptionCategory.entertainment,
      createdAt: DateTime(2026, 1, 1),
      customDays: customDays,
    );
  }

  group('addOneCycle — monthly', () {
    test('Jan 31 → Feb 28 (non-leap year, day clamped)', () {
      final result = addOneCycle(BillingCycle.monthly, DateTime(2025, 1, 31));
      expect(result, DateTime(2025, 2, 28));
    });

    test('Jan 31 → Feb 29 (leap year, day clamped)', () {
      final result = addOneCycle(BillingCycle.monthly, DateTime(2024, 1, 31));
      expect(result, DateTime(2024, 2, 29));
    });

    test('Mar 31 → Apr 30 (30-day month, day clamped)', () {
      final result = addOneCycle(BillingCycle.monthly, DateTime(2025, 3, 31));
      expect(result, DateTime(2025, 4, 30));
    });

    test('Dec 31 → Jan 31 (year rollover, no clamp needed)', () {
      final result = addOneCycle(BillingCycle.monthly, DateTime(2025, 12, 31));
      expect(result, DateTime(2026, 1, 31));
    });

    test('Jun 15 → Jul 15 (ordinary case)', () {
      final result = addOneCycle(BillingCycle.monthly, DateTime(2025, 6, 15));
      expect(result, DateTime(2025, 7, 15));
    });

    test('preserves hour/minute on ordinary case', () {
      final result = addOneCycle(
        BillingCycle.monthly,
        DateTime(2025, 6, 15, 9, 30),
      );
      expect(result, DateTime(2025, 7, 15, 9, 30));
    });
  });

  group('addOneCycle — yearly', () {
    test('Feb 29 leap → Feb 28 next (non-leap) year', () {
      final result = addOneCycle(BillingCycle.yearly, DateTime(2024, 2, 29));
      expect(result, DateTime(2025, 2, 28));
    });

    test('Jan 15 2025 → Jan 15 2026', () {
      final result = addOneCycle(BillingCycle.yearly, DateTime(2025, 1, 15));
      expect(result, DateTime(2026, 1, 15));
    });
  });

  group('addOneCycle — weekly', () {
    test('Jan 1 → Jan 8 (calendar day, not 168h)', () {
      final result = addOneCycle(BillingCycle.weekly, DateTime(2025, 1, 1));
      expect(result, DateTime(2025, 1, 8));
    });

    test('Dec 28 → Jan 4 (month + year rollover)', () {
      final result = addOneCycle(BillingCycle.weekly, DateTime(2025, 12, 28));
      expect(result, DateTime(2026, 1, 4));
    });

    test('preserves hour/minute across 7-day add', () {
      final result = addOneCycle(
        BillingCycle.weekly,
        DateTime(2025, 3, 5, 0, 0),
      );
      expect(result.year, 2025);
      expect(result.month, 3);
      expect(result.day, 12);
      expect(result.hour, 0);
      expect(result.minute, 0);
    });
  });

  group('addOneCycle — custom', () {
    test('falls back to 30-day add when customDays is null (legacy)', () {
      final result = addOneCycle(BillingCycle.custom, DateTime(2025, 1, 1));
      expect(result, DateTime(2025, 1, 31));
    });

    test('14-day cycle: Jan 1 → Jan 15', () {
      final result = addOneCycle(
        BillingCycle.custom,
        DateTime(2025, 1, 1),
        customDays: 14,
      );
      expect(result, DateTime(2025, 1, 15));
    });

    test('60-day cycle: Jan 1 → Mar 2 (calendar add, month rollover)', () {
      final result = addOneCycle(
        BillingCycle.custom,
        DateTime(2025, 1, 1),
        customDays: 60,
      );
      expect(result, DateTime(2025, 3, 2));
    });

    test('preserves hour/minute on calendar-day add', () {
      final result = addOneCycle(
        BillingCycle.custom,
        DateTime(2025, 6, 15, 9, 30),
        customDays: 21,
      );
      expect(result, DateTime(2025, 7, 6, 9, 30));
    });

    test('non-positive customDays falls back to 30 (never a zero step)', () {
      // A zero/negative step would make bill-date projection loops hang.
      expect(
        addOneCycle(BillingCycle.custom, DateTime(2025, 1, 1), customDays: 0),
        DateTime(2025, 1, 31),
      );
      expect(
        addOneCycle(BillingCycle.custom, DateTime(2025, 1, 1), customDays: -7),
        DateTime(2025, 1, 31),
      );
    });
  });

  group('subtractOneCycle', () {
    test('Feb 15 → Jan 15 (ordinary case)', () {
      final result =
          subtractOneCycle(BillingCycle.monthly, DateTime(2026, 2, 15));
      expect(result, DateTime(2026, 1, 15));
    });

    test('Jan 15 → Dec 15 of the PREVIOUS year', () {
      // The formula this replaced returned Dec of the same year: Dart's `%`
      // is non-negative, so stepping back across January lost a year.
      final result =
          subtractOneCycle(BillingCycle.monthly, DateTime(2026, 1, 15));
      expect(result, DateTime(2025, 12, 15));
    });

    test('Jan 1 → Dec 1 of the previous year (year boundary)', () {
      final result =
          subtractOneCycle(BillingCycle.monthly, DateTime(2026, 1, 1));
      expect(result, DateTime(2025, 12, 1));
    });

    test('Mar 31 → Feb 28 (non-leap year, day clamped)', () {
      final result =
          subtractOneCycle(BillingCycle.monthly, DateTime(2025, 3, 31));
      expect(result, DateTime(2025, 2, 28));
    });

    test('Mar 31 → Feb 29 (leap year, day clamped)', () {
      final result =
          subtractOneCycle(BillingCycle.monthly, DateTime(2024, 3, 31));
      expect(result, DateTime(2024, 2, 29));
    });

    test('yearly: Jan 15 2026 → Jan 15 2025', () {
      final result =
          subtractOneCycle(BillingCycle.yearly, DateTime(2026, 1, 15));
      expect(result, DateTime(2025, 1, 15));
    });

    test('yearly: Feb 29 leap → Feb 28 of the previous (non-leap) year', () {
      final result =
          subtractOneCycle(BillingCycle.yearly, DateTime(2024, 2, 29));
      expect(result, DateTime(2023, 2, 28));
    });

    test('weekly: Jan 4 → Dec 28 (month + year rollover)', () {
      final result =
          subtractOneCycle(BillingCycle.weekly, DateTime(2026, 1, 4));
      expect(result, DateTime(2025, 12, 28));
    });

    test('custom: 14-day cycle steps back 14 calendar days', () {
      final result = subtractOneCycle(
        BillingCycle.custom,
        DateTime(2026, 1, 15),
        customDays: 14,
      );
      expect(result, DateTime(2026, 1, 1));
    });

    test('custom: falls back to 30 days when customDays is null (legacy)', () {
      final result =
          subtractOneCycle(BillingCycle.custom, DateTime(2026, 1, 31));
      expect(result, DateTime(2026, 1, 1));
    });

    test('custom: non-positive customDays falls back to 30', () {
      final result = subtractOneCycle(
        BillingCycle.custom,
        DateTime(2026, 1, 31),
        customDays: 0,
      );
      expect(result, DateTime(2026, 1, 1));
    });

    test('preserves hour/minute', () {
      final result = subtractOneCycle(
        BillingCycle.monthly,
        DateTime(2026, 2, 15, 9, 30),
      );
      expect(result, DateTime(2026, 1, 15, 9, 30));
    });

    test('round-trips with addOneCycle on dates that do not clamp', () {
      for (final cycle in BillingCycle.values) {
        final start = DateTime(2026, 3, 15);
        final there = addOneCycle(cycle, start, customDays: 21);
        final back = subtractOneCycle(cycle, there, customDays: 21);
        expect(back, start, reason: 'round trip failed for $cycle');
      }
    });
  });

  group('anchorForNextBill', () {
    // The function reads the clock (an anchor that would land in the
    // future falls back to the pick itself), so every case pins today.
    test('clamp-free pick: anchor is one cycle back', () {
      withClock(Clock.fixed(DateTime(2026, 7, 16)), () {
        expect(
          anchorForNextBill(BillingCycle.monthly, DateTime(2026, 7, 22)),
          DateTime(2026, 6, 22),
        );
      });
    });

    test('lossy monthly pick falls back to the pick itself (Mar 31)', () {
      // subtract → Feb 28, and Feb 28 + 1 month = Mar 28 ≠ Mar 31: walking
      // forward from the clamped anchor would bill three days early.
      withClock(Clock.fixed(DateTime(2026, 3, 5)), () {
        expect(
          anchorForNextBill(BillingCycle.monthly, DateTime(2026, 3, 31)),
          DateTime(2026, 3, 31),
        );
      });
    });

    test('lossy monthly pick falls back to the pick itself (Jul 31)', () {
      // June has 30 days: subtract → Jun 30 → forward → Jul 30 ≠ Jul 31.
      withClock(Clock.fixed(DateTime(2026, 7, 16)), () {
        expect(
          anchorForNextBill(BillingCycle.monthly, DateTime(2026, 7, 31)),
          DateTime(2026, 7, 31),
        );
      });
    });

    test('day 31 after a 31-day month is NOT lossy (Aug 31)', () {
      // July has 31 days: subtract → Jul 31 → forward → Aug 31. Exact, so
      // the anchor keeps the budget-forecast benefit of sitting one back.
      withClock(Clock.fixed(DateTime(2026, 8, 10)), () {
        expect(
          anchorForNextBill(BillingCycle.monthly, DateTime(2026, 8, 31)),
          DateTime(2026, 7, 31),
        );
      });
    });

    test('lossy yearly pick falls back to the pick itself (Feb 29)', () {
      withClock(Clock.fixed(DateTime(2028, 2, 10)), () {
        expect(
          anchorForNextBill(BillingCycle.yearly, DateTime(2028, 2, 29)),
          DateTime(2028, 2, 29),
        );
      });
    });

    test('weekly and custom day arithmetic are always exact', () {
      withClock(Clock.fixed(DateTime(2026, 1, 1)), () {
        expect(
          anchorForNextBill(BillingCycle.weekly, DateTime(2026, 1, 4)),
          DateTime(2025, 12, 28),
        );
        expect(
          anchorForNextBill(
            BillingCycle.custom,
            DateTime(2026, 1, 15),
            customDays: 14,
          ),
          DateTime(2026, 1, 1),
        );
      });
    });

    test('a pick beyond one cycle stores the pick, not a future anchor', () {
      // The form's window blocks these, but the function must not rely on
      // it: `picked - one cycle` would still be in the future, and
      // `nextBillDate` returns a future anchor as-is — a full cycle early.
      // Storing the pick itself keeps any out-of-window caller (import,
      // sync) exact.
      withClock(Clock.fixed(DateTime(2026, 7, 16)), () {
        final picked = DateTime(2026, 8, 31); // window ends Aug 16
        expect(anchorForNextBill(BillingCycle.monthly, picked), picked);
        final s = sub(
          cycle: BillingCycle.monthly,
          firstBillDate: anchorForNextBill(BillingCycle.monthly, picked),
        );
        expect(s.nextBillDate, picked);
      });
    });
  });

  group('anchorForNextBill → nextBillDate (the anchor contract)', () {
    test('END-OF-MONTH: the picked 31st stays the 31st', () {
      // The bug this pins: with a bare subtract, today = Mar 5 and picked
      // Mar 31 stored anchor Feb 28, and the sub then displayed — and
      // scheduled reminders for — Mar 28. The card, calendar, and
      // notifications were all silently three days early.
      withClock(Clock.fixed(DateTime(2026, 3, 5)), () {
        final picked = DateTime(2026, 3, 31);
        final s = sub(
          cycle: BillingCycle.monthly,
          firstBillDate: anchorForNextBill(BillingCycle.monthly, picked),
        );
        expect(s.nextBillDate, picked);
        // And the budget forecast still sees it as this month's upcoming
        // charge — the fallback stores a future anchor, which must not
        // hide the renewal from renewalsInRange.
        expect(
          s.renewalsInRange(DateTime(2026, 3, 1), DateTime(2026, 3, 31)),
          [picked],
        );
      });
    });

    test('END-OF-MONTH: Feb 29 yearly stays Feb 29', () {
      withClock(Clock.fixed(DateTime(2028, 2, 10)), () {
        final picked = DateTime(2028, 2, 29);
        final s = sub(
          cycle: BillingCycle.yearly,
          firstBillDate: anchorForNextBill(BillingCycle.yearly, picked),
        );
        expect(s.nextBillDate, picked);
      });
    });
  });

  group('subtractOneCycle → nextBillDate (the anchor contract)', () {
    // Why the add sheet stores `picked - one cycle` as firstBillDate: it
    // makes nextBillDate land exactly on the date the user picked.
    test('anchoring one cycle back reproduces the picked date', () {
      withClock(Clock.fixed(DateTime(2026, 7, 16)), () {
        final picked = DateTime(2026, 7, 22);
        final s = sub(
          cycle: BillingCycle.monthly,
          firstBillDate:
              subtractOneCycle(BillingCycle.monthly, picked),
        );
        expect(s.nextBillDate, picked);
      });
    });

    test('holds at the far edge of the range (today + one cycle)', () {
      withClock(Clock.fixed(DateTime(2026, 7, 16)), () {
        final picked = DateTime(2026, 8, 16);
        final s = sub(
          cycle: BillingCycle.monthly,
          firstBillDate: subtractOneCycle(BillingCycle.monthly, picked),
        );
        expect(s.nextBillDate, picked);
      });
    });

    test('holds at the near edge of the range (tomorrow)', () {
      withClock(Clock.fixed(DateTime(2026, 7, 16)), () {
        final picked = DateTime(2026, 7, 17);
        final s = sub(
          cycle: BillingCycle.monthly,
          firstBillDate: subtractOneCycle(BillingCycle.monthly, picked),
        );
        expect(s.nextBillDate, picked);
      });
    });

    test('holds for yearly across a year boundary', () {
      withClock(Clock.fixed(DateTime(2026, 7, 16)), () {
        final picked = DateTime(2027, 3, 3);
        final s = sub(
          cycle: BillingCycle.yearly,
          firstBillDate: subtractOneCycle(BillingCycle.yearly, picked),
        );
        expect(s.nextBillDate, picked);
      });
    });
  });

  group('Subscription.upcomingRenewals (calendar projection)', () {
    test('custom 14-day sub projects every 14 days — NOT monthly', () {
      withClock(Clock.fixed(DateTime(2026, 7, 15)), () {
        final s = sub(
          cycle: BillingCycle.custom,
          customDays: 14,
          firstBillDate: DateTime(2026, 7, 6),
        );
        // Next bill: Jul 20 (7/6 + 14), then every 14 days.
        final dates = s.upcomingRenewals(DateTime(2026, 9, 1));
        expect(dates, [
          DateTime(2026, 7, 20),
          DateTime(2026, 8, 3),
          DateTime(2026, 8, 17),
          DateTime(2026, 8, 31),
        ]);
      });
    });

    test('monthly sub projects one date per month with day-clamp', () {
      withClock(Clock.fixed(DateTime(2026, 1, 15)), () {
        final s = sub(
          cycle: BillingCycle.monthly,
          firstBillDate: DateTime(2026, 1, 31),
        );
        // February clamps; the months after it are back on their own day.
        final dates = s.upcomingRenewals(DateTime(2026, 4, 30));
        expect(dates, [
          DateTime(2026, 1, 31),
          DateTime(2026, 2, 28),
          DateTime(2026, 3, 31),
          DateTime(2026, 4, 30),
        ]);
      });
    });

    test('end date before next bill yields empty projection', () {
      withClock(Clock.fixed(DateTime(2026, 7, 15)), () {
        final s = sub(
          cycle: BillingCycle.monthly,
          firstBillDate: DateTime(2026, 7, 1),
        );
        expect(s.upcomingRenewals(DateTime(2026, 7, 20)), isEmpty);
      });
    });
  });

  group('end-of-month bills', () {
    test('nextBillDate keeps the 31st after a short month', () {
      final s = sub(
        cycle: BillingCycle.monthly,
        firstBillDate: DateTime(2026, 12, 31),
      );
      for (final (today, next) in [
        (DateTime(2027, 2, 1), DateTime(2027, 2, 28)),
        (DateTime(2027, 2, 28), DateTime(2027, 3, 31)),
        (DateTime(2027, 4, 1), DateTime(2027, 4, 30)),
        (DateTime(2028, 2, 10), DateTime(2028, 2, 29)),
      ]) {
        withClock(Clock.fixed(today), () => expect(s.nextBillDate, next));
      }
    });

    test('a yearly Feb 29 comes back in leap years', () {
      final s = sub(
        cycle: BillingCycle.yearly,
        firstBillDate: DateTime(2024, 2, 29),
      );
      expect(s.renewalsInRange(DateTime(2024), DateTime(2028, 12, 31)), [
        DateTime(2024, 2, 29),
        DateTime(2025, 2, 28),
        DateTime(2026, 2, 28),
        DateTime(2027, 2, 28),
        DateTime(2028, 2, 29),
      ]);
    });

    test('the 31st picked in a short month is remembered', () {
      withClock(Clock.fixed(DateTime(2026, 6, 10)), () {
        final s = sub(
          cycle: BillingCycle.monthly,
          firstBillDate: anchorForNextBill(
            BillingCycle.monthly,
            DateTime(2026, 6, 30),
            billingDay: 31,
          ),
        );
        expect(s.nextBillDate, DateTime(2026, 6, 30));
        expect(s.billingDay, 31);
        expect(s.upcomingRenewals(DateTime(2026, 8, 31)), [
          DateTime(2026, 6, 30),
          DateTime(2026, 7, 31),
          DateTime(2026, 8, 31),
        ]);
      });
    });

    test('every day of the month, picked on every day of a year', () {
      for (var i = 0; i < 366; i++) {
        final today = DateTime(2027, 6, 1 + i);
        withClock(Clock.fixed(today), () {
          for (var day = 1; day <= 31; day++) {
            final picked = nextOccurrenceOfDay(day, today);
            final s = sub(
              cycle: BillingCycle.monthly,
              firstBillDate: anchorForNextBill(
                BillingCycle.monthly,
                picked,
                billingDay: day,
              ),
            );
            expect(s.nextBillDate, picked, reason: 'day $day on $today');
            final following = s.billsFrom(addCalendarDays(picked, 1)).first;
            expect(
              following,
              nextOccurrenceOfDay(day, picked),
              reason: 'second bill, day $day on $today',
            );
          }
        });
      }
    });
  });

  group('billsFrom', () {
    test('finds the same bills as walking the chain from its start', () {
      final anchor = DateTime(2020, 1, 31);
      for (final cycle in BillingCycle.values) {
        final walked = [
          for (var n = 0; n < 4000; n++)
            billNumber(cycle, anchor, n, customDays: 11),
        ];
        for (final from in [
          DateTime(2019, 5, 5),
          anchor,
          DateTime(2020, 2, 1),
          DateTime(2024, 2, 29),
          DateTime(2026, 12, 31),
        ]) {
          expect(
            billsFrom(cycle, anchor, from, customDays: 11).take(5).toList(),
            walked.where((d) => !d.isBefore(from)).take(5).toList(),
            reason: '$cycle from $from',
          );
        }
      }
    });
  });

  test('calendar days are counted right across clock changes', () {
    // Whole years, so both changes of any timezone the tests run in.
    for (var i = 0; i < 730; i++) {
      final day = DateTime(2026, 1, 1 + i);
      final next = addCalendarDays(day, 1);
      expect(calendarDaysBetween(day, next), 1);
      expect(calendarDaysBetween(DateTime(day.year, day.month, day.day, 23), next), 1);
      expect(addCalendarDays(next, -1), day);
      final s = sub(cycle: BillingCycle.monthly, firstBillDate: next);
      withClock(
        Clock.fixed(DateTime(day.year, day.month, day.day, 22)),
        () => expect(s.daysUntilRenewal, 1),
      );
    }
  });
}
