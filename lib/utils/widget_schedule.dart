import 'package:flutter/material.dart';

import '../models/subscription.dart';
import '../theme/theme_presets.dart';
import 'billing_cycle.dart';
import 'money_sum.dart';
import 'spend_history.dart';

/// Everything the home-screen widgets need for the next [_daysAhead] days.
///
/// Widgets redraw while the app is closed, so they get one entry per day
/// instead of today's numbers: "in 2 days" and "left this month" stay right
/// without the app being opened. All money is formatted here; the Android side
/// only picks the entry for the current date.
///
/// [convert] leaves an amount without an exchange rate in its own currency, so
/// the totals can be in more than one.
Map<String, dynamic> buildWidgetSchedule({
  required List<Subscription> subscriptions,
  required DateTime now,
  required String currency,
  required Money Function(double amount, String from) convert,
  required double Function(Subscription sub) shareOf,
  required String Function(double amount, String currency) format,
  required String Function(Subscription sub) iconOf,
  required WidgetPalette light,
  required WidgetPalette dark,
}) {
  final today = DateTime(now.year, now.month, now.day);
  final lastDay = DateTime(today.year, today.month, today.day + _daysAhead);
  final start = DateTime(today.year, today.month);
  final end = DateTime(lastDay.year, lastDay.month + 1, 0);

  final bills = <_Bill>[];
  for (final sub in subscriptions) {
    final dates = billedDates(sub, start, end);
    // The bills beyond the schedule that a list of the next ones may need:
    // the next one of a yearly sub, or several of a weekly one.
    final beyond = sub.deletedAt == null && !sub.isArchived
        ? _billsBeyond(sub, end)
        : const <DateTime>[];
    for (final date in [...dates, ...beyond]) {
      final charge = priceOn(sub, date);
      bills.add(
        _Bill(
          sub: sub,
          date: date,
          money: convert(charge.price * shareOf(sub), charge.currency),
        ),
      );
    }
  }
  bills.sort((a, b) {
    final byDate = a.date.compareTo(b.date);
    return byDate != 0 ? byDate : b.money.amount.compareTo(a.money.amount);
  });

  final days = <Map<String, dynamic>>[];
  for (var i = 0; i <= _daysAhead; i++) {
    final day = DateTime(today.year, today.month, today.day + i);
    final paid = MoneySum();
    final left = MoneySum();
    final total = MoneySum();
    var billed = 0;
    var unpaid = 0;
    for (final bill in bills) {
      if (bill.date.year != day.year || bill.date.month != day.month) continue;
      // A bill due today still counts as left.
      final isPaid = bill.date.isBefore(day);
      (isPaid ? paid : left).add(bill.money);
      total.add(bill.money);
      if (bill.money.amount > 0) {
        billed++;
        if (!isPaid) unpaid++;
      }
    }
    final totals = total.amounts;
    days.add({
      'date': _isoDay(day),
      'left': left.format(format, currency: currency),
      'paid': paid.format(format, currency: currency),
      'total': total.format(format, currency: currency),
      'hasBills': totals.isNotEmpty,
      'level': switch (totals.length) {
        0 => 0.0,
        1 => (left.amounts[totals.keys.single] ?? 0) / totals.values.single,
        // Amounts in different currencies can't be compared; bills can.
        _ => unpaid / billed,
      },
    });
  }

  return {
    'version': 1,
    'days': days,
    'bills': [
      for (final bill in bills)
        {
          'date': _isoDay(bill.date),
          'name': bill.sub.name,
          'amount': format(bill.money.amount, bill.money.currency),
          'logo': bill.sub.logoUrl ?? '',
          'icon': iconOf(bill.sub),
        },
    ],
    'light': light.toJson(),
    'dark': dark.toJson(),
  };
}

const int _daysAhead = 60;

/// The most bills a widget lists (WidgetPainter.billList).
const int _listedBills = 6;

/// The next bill after [end], and those that follow within two months.
Iterable<DateTime> _billsBeyond(Subscription sub, DateTime end) {
  final soon = addCalendarDays(end, 60);
  final bills = sub.billsFrom(addCalendarDays(end, 1)).take(_listedBills);
  final next = bills.first;
  return bills.where((bill) => bill == next || !bill.isAfter(soon));
}

String _isoDay(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

class _Bill {
  _Bill({required this.sub, required this.date, required this.money});

  final Subscription sub;
  final DateTime date;
  final Money money;
}

/// The widget colours for one app theme.
class WidgetPalette {
  const WidgetPalette({
    required this.background,
    required this.text,
    required this.subtext,
    required this.accent,
  });

  /// A custom accent colour wins over the theme's own.
  factory WidgetPalette.of(ThemePreset preset, {Color? customAccent}) =>
      WidgetPalette(
        background: preset.backgroundColor,
        text: preset.textColor,
        subtext: preset.subtextColor,
        accent: customAccent ?? preset.widgetAccent ?? preset.accentColor,
      );

  final Color background;
  final Color text;
  final Color subtext;
  final Color accent;

  Map<String, dynamic> toJson() => {
        'background': background.toARGB32(),
        'text': text.toARGB32(),
        'subtext': subtext.toARGB32(),
        'accent': accent.toARGB32(),
      };
}
