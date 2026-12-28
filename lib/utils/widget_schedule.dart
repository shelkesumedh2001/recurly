import 'package:flutter/material.dart';

import '../models/subscription.dart';
import '../theme/theme_presets.dart';
import 'billing_cycle.dart';
import 'money.dart';
import 'spend_history.dart';

/// Everything the home-screen widgets need for the next [_daysAhead] days.
///
/// Widgets redraw while the app is closed, so they get one entry per day
/// instead of today's numbers: "in 2 days" and "left this month" stay right
/// without the app being opened. All money is formatted here; the Android side
/// only picks the entry for the current date.
Map<String, dynamic> buildWidgetSchedule({
  required List<Subscription> subscriptions,
  required DateTime now,
  required ConvertToDisplay convert,
  required double Function(Subscription sub) shareOf,
  required String Function(double amount) format,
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
          amount: convert(charge.price * shareOf(sub), charge.currency),
        ),
      );
    }
  }
  bills.sort((a, b) {
    final byDate = a.date.compareTo(b.date);
    return byDate != 0 ? byDate : b.amount.compareTo(a.amount);
  });

  final days = <Map<String, dynamic>>[];
  for (var i = 0; i <= _daysAhead; i++) {
    final day = DateTime(today.year, today.month, today.day + i);
    var paid = 0.0;
    var left = 0.0;
    for (final bill in bills) {
      if (bill.date.year != day.year || bill.date.month != day.month) continue;
      // A bill due today still counts as left.
      if (bill.date.isBefore(day)) {
        paid += bill.amount;
      } else {
        left += bill.amount;
      }
    }
    paid = roundMoney(paid);
    left = roundMoney(left);
    final total = roundMoney(paid + left);
    days.add({
      'date': _isoDay(day),
      'left': format(left),
      'paid': format(paid),
      'total': format(total),
      'hasBills': total > 0,
      'level': total > 0 ? left / total : 0.0,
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
          'amount': format(roundMoney(bill.amount)),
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
  _Bill({required this.sub, required this.date, required this.amount});

  final Subscription sub;
  final DateTime date;
  final double amount;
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
