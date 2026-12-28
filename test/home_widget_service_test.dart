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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the next bill of a trial shows its post-trial price', () async {
    final dir = await Directory.systemTemp.createTemp('monthglass_widget_');
    addTearDown(() => dir.delete(recursive: true));
    Hive.init(dir.path);
    DatabaseService.registerAdapters();
    final box = await Hive.openBox<Subscription>('widget_subs');
    DatabaseService().debugSetSubscriptionsBox(box);
    await CurrencyService().initialize();

    final saved = <String, Object?>{};
    const channel = MethodChannel('home_widget');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          ..setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'saveWidgetData') {
              final args = call.arguments as Map;
              saved[args['id'] as String] = args['data'];
            }
            return true;
          });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    for (final trialEnd in [DateTime(2026, 11, 30), DateTime(2026, 12, 23)]) {
      await box.put(
        'hulu',
        Subscription(
          id: 'hulu',
          name: 'Hulu',
          price: 0,
          billingCycle: BillingCycle.monthly,
          firstBillDate: trialEnd,
          category: SubscriptionCategory.entertainment,
          createdAt: DateTime(2026, 11, 1),
          isFreeTrial: true,
          trialEndDate: trialEnd,
          priceAfterTrial: 18,
        ),
      );
      await withClock(
        Clock.fixed(DateTime(2026, 12, 16)),
        () => HomeWidgetService().updateWidgetData(displayCurrency: 'USD'),
      );
      expect(saved['next_renewal_name'], 'Hulu');
      expect(saved['next_renewal_price'], r'$18.00');
    }
  });
}
