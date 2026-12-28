import 'package:clock/clock.dart';

import '../models/enums.dart';
import 'card_dates.dart';

/// Advance [date] by exactly one [BillingCycle]. Single source of truth
/// for billing arithmetic — mirrors the semantics users see on their
/// bank statements.
///
/// - Monthly: add one calendar month. If the source day doesn't exist in
///   the target month (Jan 31 → Feb), clamp to the target month's last day.
/// - Yearly: add one calendar year, with the same day-clamp (Feb 29 →
///   Feb 28 on non-leap years).
/// - Weekly: add 7 calendar days via the date constructor. Using
///   `Duration(days: 7)` (168 hours) drifts ±1 h across DST boundaries.
/// - Custom: add `customDays` calendar days. Falls back to a 30-day
///   month-equivalent when `customDays` is null (legacy custom subs
///   created before the field existed).
DateTime addOneCycle(BillingCycle cycle, DateTime date, {int? customDays}) {
  switch (cycle) {
    case BillingCycle.monthly:
      return _addMonths(date, 1);
    case BillingCycle.yearly:
      return _addMonths(date, 12);
    case BillingCycle.weekly:
      return _addDays(date, 7);
    case BillingCycle.custom:
      return _addDays(date, _customStep(customDays));
  }
}

/// Bill number [n] of a chain that starts at [anchor] (bill 0).
///
/// Counted from the anchor instead of from the previous bill, so a short
/// month doesn't shift the days after it: a bill on the 31st is charged on
/// Feb 28 and then on Mar 31 again, and Feb 29 comes back in leap years.
DateTime billNumber(
  BillingCycle cycle,
  DateTime anchor,
  int n, {
  int? customDays,
}) {
  switch (cycle) {
    case BillingCycle.monthly:
      return _addMonths(anchor, n);
    case BillingCycle.yearly:
      return _addMonths(anchor, 12 * n);
    case BillingCycle.weekly:
      return _addDays(anchor, 7 * n);
    case BillingCycle.custom:
      return _addDays(anchor, _customStep(customDays) * n);
  }
}

/// The bills on or after [from] of the chain that starts at [anchor], in
/// date order and without end.
Iterable<DateTime> billsFrom(
  BillingCycle cycle,
  DateTime anchor,
  DateTime from, {
  int? customDays,
}) sync* {
  // Start one bill early and let the check below find the first one, so
  // years of past bills aren't walked one by one.
  final months =
      (from.year - anchor.year) * 12 + from.month - anchor.month;
  final days = calendarDaysBetween(anchor, from);
  final passed = switch (cycle) {
    BillingCycle.monthly => months,
    BillingCycle.yearly => months ~/ 12,
    BillingCycle.weekly => days ~/ 7,
    BillingCycle.custom => days ~/ _customStep(customDays),
  };
  for (var n = passed > 1 ? passed - 1 : 0;; n++) {
    final bill = billNumber(cycle, anchor, n, customDays: customDays);
    if (!bill.isBefore(from)) yield bill;
  }
}

// Non-positive day counts (bad/legacy data) fall back to the 30-day
// month-equivalent: a zero step would loop bill-date math forever.
int _customStep(int? customDays) =>
    (customDays == null || customDays <= 0) ? 30 : customDays;

/// Whole calendar days from [from] to [to], ignoring the time of day.
///
/// Counted in UTC: across a clock change a local day has 23 or 25 hours, and
/// `difference().inDays` then turns "tomorrow" into 0 days.
int calendarDaysBetween(DateTime from, DateTime to) =>
    DateTime.utc(to.year, to.month, to.day)
        .difference(DateTime.utc(from.year, from.month, from.day))
        .inDays;

/// Midnight of the day [days] after [date] (before it when negative).
/// Unlike adding a [Duration], this can't land on the wrong day when the
/// clocks change.
DateTime addCalendarDays(DateTime date, int days) =>
    DateTime(date.year, date.month, date.day + days);

/// Step [date] back by exactly one [BillingCycle] — the inverse of
/// [addOneCycle], sharing its clamping semantics.
///
/// Used to derive a subscription's stored anchor (`firstBillDate`) from the
/// next bill date the user actually knows: anchoring one cycle back means
/// `nextBillDate` lands exactly on the date they picked, and the current
/// month's budget forecast still sees the charge that already happened.
///
/// Not a perfect inverse where month-length clamping bites: Mar 31 back one
/// month is Feb 28, and forward again is Mar 28. That asymmetry is inherent
/// to calendar months and matches [addOneCycle]'s existing behaviour.
DateTime subtractOneCycle(
  BillingCycle cycle,
  DateTime date, {
  int? customDays,
}) {
  switch (cycle) {
    case BillingCycle.monthly:
      return _addMonths(date, -1);
    case BillingCycle.yearly:
      return _addMonths(date, -12);
    case BillingCycle.weekly:
      return _addDays(date, -7);
    case BillingCycle.custom:
      return _addDays(date, -_customStep(customDays));
  }
}

/// The anchor (`firstBillDate`) to store for a subscription whose NEXT
/// bill the user picked. Normally `picked - one cycle`, so `nextBillDate`
/// resolves to exactly the picked date while the current month's
/// already-billed charge stays visible to the budget forecast.
///
/// The subtraction is lossy where month-length clamping bites: picked
/// Mar 31 steps back to Feb 28, and walking forward from Feb 28 lands on
/// Mar 28 — three days early, silently, for exactly the end-of-month
/// billers the next-bill field exists to serve (also Feb 29 on yearly).
/// When the round trip doesn't reproduce the pick, store the pick itself:
/// `nextBillDate` returns a future anchor as-is, so the date is exact.
///
/// The fallback is safe for the budget forecast: lossiness requires
/// `picked.day > len(previous month)`, but a next-month pick satisfies
/// `picked.day <= today.day <= len(current month)` (the window ends at
/// today + one cycle, day-clamped) — so a lossy pick is always in the
/// current month, where the charge is upcoming and nothing this month is
/// missed. Yearly's only lossy pick is Feb 29, whose previous charge is a
/// year old. Weekly/custom day arithmetic is always exact.
///
/// [billingDay] is the day of the month a monthly sub bills on when a short
/// month hides it: the 31st picked in June is Jun 30. The month before a
/// short one always has that day, so anchoring there keeps it.
DateTime anchorForNextBill(
  BillingCycle cycle,
  DateTime picked, {
  int? customDays,
  int? billingDay,
}) {
  var anchor = subtractOneCycle(cycle, picked, customDays: customDays);
  if (cycle == BillingCycle.monthly && billingDay != null) {
    anchor = occurrenceInMonth(anchor.year, anchor.month, billingDay);
  }
  // Self-protection, not just the form's job: an anchor still in the
  // future means [picked] was more than one cycle out, and `nextBillDate`
  // would return that future anchor as-is — a full cycle early. Storing
  // the pick itself is exact for any future date, so a caller that skips
  // the form's one-cycle window (an import or sync path) degrades safely.
  final now = clock.now();
  final today = DateTime(now.year, now.month, now.day);
  if (anchor.isAfter(today)) return picked;
  if (addOneCycle(cycle, anchor, customDays: customDays) != picked) {
    return picked;
  }
  return anchor;
}

DateTime _addDays(DateTime date, int days) {
  return DateTime(
    date.year,
    date.month,
    date.day + days,
    date.hour,
    date.minute,
    date.second,
    date.millisecond,
    date.microsecond,
  );
}

DateTime _addMonths(DateTime date, int months) {
  // Absolute month count, so negative [months] lands in the right year.
  // The old `year + (month + months - 1) ~/ 12` form broke stepping back
  // across January: Dart's `%` returns non-negative, so Jan - 1 produced
  // December of the *same* year. Identical results for positive months.
  final totalMonths = date.year * 12 + (date.month - 1) + months;
  final targetYear = totalMonths ~/ 12;
  final targetMonth = (totalMonths % 12) + 1;
  final daysInTargetMonth = daysInMonth(targetYear, targetMonth);
  final clampedDay =
      date.day > daysInTargetMonth ? daysInTargetMonth : date.day;
  return DateTime(
    targetYear,
    targetMonth,
    clampedDay,
    date.hour,
    date.minute,
    date.second,
    date.millisecond,
    date.microsecond,
  );
}
