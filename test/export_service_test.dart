import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/custom_category.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/services/currency_service.dart';
import 'package:monthglass/services/export_service.dart';
import 'package:pdf/widgets.dart' show Document;

void main() {
  /// Pages of a report with [count] subscriptions.
  int pages(int count, {bool priceChanges = false}) {
    final subscriptions = [
      for (var i = 0; i < count; i++)
        Subscription(
          id: '$i',
          name: 'Subscription $i',
          price: 9.99,
          currency: 'USD',
          billingCycle: BillingCycle.monthly,
          category: SubscriptionCategory.entertainment,
          firstBillDate: DateTime(2026, 1, 1 + i % 28),
          createdAt: DateTime(2026),
          priceHistory: priceChanges
              ? [
                  {'price': 7.99, 'date': '2026-06-01T00:00:00.000'},
                ]
              : null,
        ),
    ];
    final report = ExportService().buildPdfReport(
      subscriptions,
      totalMonthlySpend: 9.99 * count,
      categorySpend: {
        UnifiedCategory.fromEnum(SubscriptionCategory.entertainment):
            9.99 * count,
      },
      displayCurrency: 'USD',
      currencyService: CurrencyService(),
    );
    return report.document.pdfPageList.pages.length;
  }

  /// What [report] draws, as PDF commands.
  Future<String> drawing(Document report) async {
    final contents = RegExp(
      r'/FlateDecode[^>]*>>stream\n(.*?)\nendstream',
      dotAll: true,
    ).allMatches(latin1.decode(await report.save()));
    return [
      for (final content in contents)
        latin1.decode(zlib.decode(latin1.encode(content[1]!))),
    ].join('\n');
  }

  Subscription sub(String name, double price, String currency) => Subscription(
        id: name,
        name: name,
        price: price,
        currency: currency,
        billingCycle: BillingCycle.monthly,
        category: SubscriptionCategory.entertainment,
        firstBillDate: DateTime(2026, 1, 5),
        createdAt: DateTime(2026),
      );

  test('a report lists every renewal of the next 30 days', () async {
    final weekly = sub('Gym', 7, 'USD').copyWith(
      billingCycle: BillingCycle.weekly,
      firstBillDate: DateTime(2026, 6, 1),
    );
    final text = await withClock(
      Clock.fixed(DateTime(2026, 6, 10, 12)),
      () => drawing(
        ExportService().buildPdfReport(
          [weekly],
          totalMonthlySpend: 30,
          categorySpend: {
            UnifiedCategory.fromEnum(SubscriptionCategory.entertainment): 30,
          },
          displayCurrency: 'USD',
          currencyService: CurrencyService(),
        ),
      ),
    );
    for (final days in [5, 12, 19, 26]) {
      expect(text, contains(RegExp('\\($days\\)')), reason: 'in $days days');
    }
    expect(text, isNot(contains('(33)')));
  });

  group('without an exchange rate', () {
    final subs = [sub('Netflix', 20, 'USD'), sub('Hotstar', 1000, 'INR')];

    test('a CSV gives amounts and totals in their own currency', () {
      final rows = ExportService().csvRows(
        subs,
        displayCurrency: 'USD',
        currencyService: CurrencyService(),
      );
      expect(rows[1][4], '20.00');
      expect(rows[2][4], '1,000.00 INR');
      expect(
        rows.firstWhere((r) => r.isNotEmpty && r[0] == 'Total Monthly Spend'),
        ['Total Monthly Spend', r'$20.00 + 1,000.00 INR'],
      );
      expect(
        rows.firstWhere((r) => r.isNotEmpty && r[0] == 'Total Yearly Spend'),
        ['Total Yearly Spend', r'$240.00 + 12,000.00 INR'],
      );
    });

    test('a report never adds them up', () async {
      final text = await drawing(
        ExportService().buildPdfReport(
          subs,
          totalMonthlySpend: 1020,
          categorySpend: {
            UnifiedCategory.fromEnum(SubscriptionCategory.entertainment): 1020,
          },
          displayCurrency: 'USD',
          currencyService: CurrencyService(),
        ),
      );
      expect(text, isNot(contains('1,020')));
      expect(text, contains('1,000.00'));
      expect(text, contains('INR'));
      expect(text, contains('converted'));
    });
  });

  group('a name the PDF fonts have no letters for', () {
    test('is drawn as a picture', () async {
      final drawn = await ExportService().drawUnsupported(
        names: ['日本語', 'Netflix', 'Café', 'हॉटस्टार'],
        categories: ['🎬 Films', 'Music'],
      );
      expect(
        drawn.keys.map((key) => key.$1),
        ['日本語', 'हॉटस्टार', '🎬 Films'],
      );
      final report = ExportService().buildPdfReport(
        [sub('日本語', 10, 'USD')],
        totalMonthlySpend: 10,
        categorySpend: const {},
        displayCurrency: 'USD',
        currencyService: CurrencyService(),
        drawn: drawn,
      );
      expect(latin1.decode(await report.save()), contains('/Image'));
    });

    test('stays within a few lines however long it is', () async {
      final drawn = await ExportService()
          .drawUnsupported(names: ['日本語 ' * 300], categories: const []);
      final report = ExportService().buildPdfReport(
        [sub('日本語 ' * 300, 10, 'USD')],
        totalMonthlySpend: 10,
        categorySpend: const {},
        displayCurrency: 'USD',
        currencyService: CurrencyService(),
        drawn: drawn,
      );
      expect(report.document.pdfPageList.pages.length, lessThanOrEqualTo(2));
    });
  });

  test('a report has room for a short list of subscriptions', () {
    expect(pages(3), lessThanOrEqualTo(2));
  });

  test('a report spreads a long list of subscriptions over pages', () {
    expect(pages(41), inInclusiveRange(2, 4));
    expect(pages(300), inInclusiveRange(8, 20));
  });

  test('a report spreads a long list of price changes over pages', () {
    expect(pages(60, priceChanges: true), inInclusiveRange(4, 8));
  });

  test('a five-digit amount stays on one line', () async {
    final report = ExportService().buildPdfReport(
      [sub('Rent', 5132.5, 'INR')],
      totalMonthlySpend: 5132.5,
      categorySpend: {
        UnifiedCategory.fromEnum(SubscriptionCategory.entertainment): 5132.5,
      },
      displayCurrency: 'INR',
      currencyService: CurrencyService(),
    );
    final yearly = RegExp(r'([\d.]+) [\d.]+ Td \[\(61,590\.00\)\]')
        .firstMatch(await drawing(report))!;
    expect(double.parse(yearly[1]!), greaterThan(0), reason: 'after "INR"');
  });

  test("a category's bar is as long as its share", () async {
    final drawn = UnifiedCategory.fromCustom(
      CustomCategory(id: 'c', name: '映画', icon: '📦'),
    );
    final report = ExportService().buildPdfReport(
      const [],
      totalMonthlySpend: 10,
      categorySpend: {
        UnifiedCategory.fromEnum(SubscriptionCategory.entertainment): 7.5,
        drawn: 2.5,
      },
      displayCurrency: 'USD',
      currencyService: CurrencyService(),
      drawn: await ExportService()
          .drawUnsupported(names: const [], categories: [drawn.name]),
    );
    final page = await drawing(report);

    /// How wide the rounded shapes in [color] are.
    List<double> widths(String color) => [
          for (final shape
              in RegExp('cm ([0-9. mlc]+) $color rg f').allMatches(page))
            RegExp(r'([\d.]+) [\d.]+ l')
                .allMatches(shape[1]!)
                .map((m) => double.parse(m[1]!))
                .reduce(max),
        ];
    final full = widths('0.93333 0.93333 0.93333');
    final bars = widths('0.90588 0.29804 0.23529');
    expect(full, hasLength(2));
    expect(full[0], closeTo(full[1], 0.01));
    expect(
      [for (var i = 0; i < 2; i++) bars[i] / full[i]],
      [closeTo(0.75, 0.001), closeTo(0.25, 0.001)],
    );
  });

  group('a report can be made', () {
    Document report(Subscription sub, {String category = 'Other'}) =>
        ExportService().buildPdfReport(
          [sub],
          totalMonthlySpend: sub.price,
          categorySpend: {
            UnifiedCategory.fromCustom(
              CustomCategory(id: 'c', name: category, icon: '📦'),
            ): sub.price,
          },
          categoryName: (_) => category,
          displayCurrency: 'USD',
          currencyService: CurrencyService(),
        );
    Subscription sub(double price) => Subscription(
          id: 'a',
          name: 'Gym',
          price: price,
          billingCycle: BillingCycle.monthly,
          category: SubscriptionCategory.other,
          firstBillDate: DateTime(2026),
          createdAt: DateTime(2026),
        );

    test('with a very long category name', () async {
      final document = report(sub(10), category: 'LongName ' * 300);
      await document.save();
      expect(document.document.pdfPageList.pages.length, lessThan(5));
    });

    test('with nothing but a free trial', () async {
      final document = report(sub(0));
      final bytes = await document.save();
      expect(bytes, isNotEmpty);
    });
  });
}
