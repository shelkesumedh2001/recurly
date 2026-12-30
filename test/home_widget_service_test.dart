import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/services/currency_service.dart';
import 'package:monthglass/services/database_service.dart';
import 'package:monthglass/services/home_widget_service.dart';
import 'package:monthglass/theme/theme_presets.dart';
import 'package:monthglass/utils/money_sum.dart';
import 'package:monthglass/utils/widget_schedule.dart';

Subscription _sub(
  String name,
  double price,
  DateTime firstBill, {
  BillingCycle cycle = BillingCycle.monthly,
  DateTime? trialEnd,
  double? priceAfterTrial,
  DateTime? archivedAt,
  DateTime? deletedAt,
}) =>
    Subscription(
      id: name,
      name: name,
      price: price,
      billingCycle: cycle,
      firstBillDate: firstBill,
      category: SubscriptionCategory.entertainment,
      createdAt: DateTime(2026),
      isFreeTrial: trialEnd != null,
      trialEndDate: trialEnd,
      priceAfterTrial: priceAfterTrial,
      isArchived: archivedAt != null,
      archivedAt: archivedAt,
      deletedAt: deletedAt,
    );

Map<String, dynamic> _schedule(
  List<Subscription> subs,
  DateTime now, {
  double share = 1,
  Money Function(double amount, String from)? convert,
}) =>
    withClock(
      Clock.fixed(now),
      () => buildWidgetSchedule(
        subscriptions: subs,
        now: now,
        currency: 'USD',
        convert: convert ?? (amount, _) => (amount: amount, currency: 'USD'),
        shareOf: (_) => share,
        format: (amount, currency) => currency == 'USD'
            ? amount.toStringAsFixed(2)
            : '$currency ${amount.toStringAsFixed(2)}',
        iconOf: (_) => '*',
        light: WidgetPalette.of(ThemePresets.light),
        dark: WidgetPalette.of(ThemePresets.darkWarm),
      ),
    );

Map<String, dynamic> _day(Map<String, dynamic> schedule, String date) =>
    (schedule['days'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((d) => d['date'] == date);

List<String> _bills(Map<String, dynamic> schedule) =>
    (schedule['bills'] as List)
        .cast<Map<String, dynamic>>()
        .map((b) => '${b['date']} ${b['name']} ${b['amount']}')
        .toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final spotify = _sub('Spotify', 12, DateTime(2026, 1, 2));
  final netflix = _sub('Netflix', 16, DateTime(2026, 1, 16));
  final gym = _sub('Gym', 40, DateTime(2026, 1, 19));

  group('without an exchange rate', () {
    Money keep(double amount, String from) => (amount: amount, currency: from);
    final hotstar = _sub('Hotstar', 1000, DateTime(2026, 1, 20))
      ..currency = 'INR';

    test('amounts keep their own currency', () {
      final s = _schedule(
        [spotify, netflix, hotstar],
        DateTime(2026, 12, 14),
        convert: keep,
      );
      final today = _day(s, '2026-12-14');
      expect(today['paid'], '12.00');
      expect(today['left'], '16.00 + INR 1000.00');
      expect(today['total'], '28.00 + INR 1000.00');
      // Two of the three bills.
      expect(today['level'], closeTo(2 / 3, 1e-9));
      expect(_bills(s), contains('2026-12-20 Hotstar INR 1000.00'));
    });

    test('the level is exact when all bills share a currency', () {
      final s = _schedule([hotstar], DateTime(2026, 12, 14), convert: keep);
      expect(_day(s, '2026-12-14')['level'], 1);
      expect(_day(s, '2026-12-21')['level'], 0);
      expect(_day(s, '2026-12-21')['left'], '0.00');
    });
  });

  test('splits the month into paid and left, for each coming day', () {
    final s = _schedule([spotify, netflix, gym], DateTime(2026, 12, 14, 18));

    final today = _day(s, '2026-12-14');
    expect(today['paid'], '12.00');
    expect(today['left'], '56.00');
    expect(today['total'], '68.00');
    expect(today['level'], closeTo(56 / 68, 1e-9));

    // A bill counts as left on its own day and as paid from the next.
    expect(_day(s, '2026-12-16')['left'], '56.00');
    expect(_day(s, '2026-12-17')['left'], '40.00');
    expect(_day(s, '2026-12-31')['left'], '0.00');
    // A new month starts full again without the app being opened.
    expect(_day(s, '2027-01-01')['left'], '68.00');
    expect((s['days'] as List).length, 61);
  });

  test('lists this month from its first day, in date order', () {
    final s = _schedule([gym, netflix, spotify], DateTime(2026, 12, 14));
    expect(_bills(s).take(4), [
      '2026-12-02 Spotify 12.00',
      '2026-12-16 Netflix 16.00',
      '2026-12-19 Gym 40.00',
      '2027-01-02 Spotify 12.00',
    ]);
  });

  test('a yearly bill far away is still listed as the next one', () {
    final s = _schedule(
      [_sub('Domain', 15, DateTime(2026, 10, 1), cycle: BillingCycle.yearly)],
      DateTime(2026, 12, 14),
    );
    expect(_bills(s), ['2027-10-01 Domain 15.00']);
    expect(_day(s, '2026-12-14')['hasBills'], isFalse);
  });

  test('a yearly bill within the schedule is followed by the next one', () {
    final s = _schedule(
      [_sub('Domain', 15, DateTime(2026, 1, 10), cycle: BillingCycle.yearly)],
      DateTime(2027, 1, 1),
    );
    expect(_bills(s), ['2027-01-10 Domain 15.00', '2028-01-10 Domain 15.00']);
  });

  test('lists the next weekly bills beyond the schedule too', () {
    final s = _schedule(
      [_sub('Paper', 2, DateTime(2026, 6, 2), cycle: BillingCycle.weekly)],
      DateTime(2026, 7, 2),
    );
    expect(
      _bills(s),
      containsAllInOrder(['2026-09-01 Paper 2.00', '2026-09-08 Paper 2.00']),
    );
  });

  test('counts my share, stops at the archive day, skips deleted', () {
    final s = _schedule(
      [
        spotify,
        _sub('Old', 10, DateTime(2026, 1, 5), archivedAt: DateTime(2026, 12, 8)),
        _sub('Gone', 99, DateTime(2026, 1, 20), deletedAt: DateTime(2026, 12)),
      ],
      DateTime(2026, 12, 14),
      share: 0.5,
    );
    final today = _day(s, '2026-12-14');
    expect(today['paid'], '11.00');
    expect(today['left'], '0.00');
    expect(_bills(s).where((b) => b.contains('Old')).length, 1);
    expect(_bills(s).where((b) => b.contains('Gone')), isEmpty);
  });

  test('works with no subscriptions', () {
    final s = _schedule([], DateTime(2026, 12, 14));
    expect(s['bills'], isEmpty);
    expect(_day(s, '2026-12-14')['level'], 0.0);
  });

  test('a custom accent colour wins, and Monthglass Light keeps amber', () {
    const custom = Color(0xFF123456);
    expect(
      WidgetPalette.of(ThemePresets.ocean, customAccent: custom).accent,
      custom,
    );
    expect(
      WidgetPalette.of(ThemePresets.monthglassLight).accent,
      ThemePresets.monthglass.accentColor,
    );
  });

  test('the next bill of a trial shows its post-trial price', () async {
    final dir = await Directory.systemTemp.createTemp('monthglass_widget_');
    addTearDown(() => dir.delete(recursive: true));
    Hive.init(dir.path);
    DatabaseService.registerAdapters();
    final box = await Hive.openBox<Subscription>('widget_subs');
    DatabaseService().debugSetSubscriptionsBox(box);
    await CurrencyService().initialize();

    final saved = <String, Object?>{};
    final redrawn = <Object?>[];
    const channel = MethodChannel('home_widget');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          ..setMockMethodCallHandler(channel, (call) async {
            final args = call.arguments as Map;
            if (call.method == 'saveWidgetData') {
              saved[args['id'] as String] = args['data'];
            } else if (call.method == 'updateWidget') {
              redrawn.add(args['qualifiedAndroidName']);
            }
            return true;
          });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    for (final trialEnd in [DateTime(2026, 11, 30), DateTime(2026, 12, 23)]) {
      await box.put(
        'Hulu',
        _sub('Hulu', 0, trialEnd, trialEnd: trialEnd, priceAfterTrial: 18),
      );
      await withClock(
        Clock.fixed(DateTime(2026, 12, 16)),
        () => HomeWidgetService().updateWidgetData(displayCurrency: 'USD'),
      );
      final schedule = jsonDecode(saved[HomeWidgetService.scheduleKey]! as String)
          as Map<String, dynamic>;
      final next = (schedule['bills'] as List).first as Map<String, dynamic>;
      expect(next['name'], 'Hulu');
      expect(next['amount'], r'$18.00');
    }
    expect(redrawn.toSet(), {
      'com.sumedh.recurly.SubscriptionWidgetProvider',
      'com.sumedh.recurly.HourglassWidgetProvider',
      'com.sumedh.recurly.MonthWidgetProvider',
    });
  });
}
