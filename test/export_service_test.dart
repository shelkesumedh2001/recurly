import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/custom_category.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/services/currency_service.dart';
import 'package:monthglass/services/export_service.dart';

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
}
