import 'dart:convert';
import 'dart:io';
import 'dart:math';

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

  test("a category's bar is as long as its share", () async {
    final report = ExportService().buildPdfReport(
      const [],
      totalMonthlySpend: 10,
      categorySpend: {
        for (final (category, amount) in [
          (SubscriptionCategory.entertainment, 7.5),
          (SubscriptionCategory.finance, 2.5),
        ])
          UnifiedCategory.fromEnum(category): amount,
      },
      displayCurrency: 'USD',
      currencyService: CurrencyService(),
    );
    final contents = RegExp(
      r'/FlateDecode[^>]*>>stream\n(.*?)\nendstream',
      dotAll: true,
    ).allMatches(latin1.decode(await report.save()));
    final drawing = [
      for (final content in contents)
        latin1.decode(zlib.decode(latin1.encode(content[1]!))),
    ].join('\n');

    /// How wide the rounded shapes in [color] are.
    List<double> widths(String color) => [
          for (final shape
              in RegExp('cm ([0-9. mlc]+) $color rg f').allMatches(drawing))
            RegExp(r'([\d.]+) [\d.]+ l')
                .allMatches(shape[1]!)
                .map((m) => double.parse(m[1]!))
                .reduce(max),
        ];
    final full = widths('0.93333 0.93333 0.93333');
    final bars = widths('0.90588 0.29804 0.23529');
    expect(full, hasLength(2));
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
