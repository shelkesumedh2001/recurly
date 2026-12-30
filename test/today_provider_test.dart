import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/subscription_providers.dart';
import 'package:monthglass/providers/today_provider.dart';
import 'package:monthglass/providers/trial_providers.dart';
import 'package:monthglass/services/database_service.dart';
import 'package:monthglass/services/notification_service.dart';

/// The app's list with fixed contents, without a database.
class _Subs extends SubscriptionNotifier {
  _Subs(Ref ref, List<Subscription> subs, {NotificationService? reminders})
      : super(DatabaseService(), reminders ?? NotificationService(), ref) {
    state = AsyncValue.data(subs);
  }

  @override
  Future<void> loadSubscriptions() async {}
}

void main() {
  late DateTime now;
  var builds = 0;

  Future<void> show(WidgetTester tester) => tester.pumpWidget(
        ProviderScope(
          child: DayWatcher(
            child: Consumer(
              builder: (_, ref, __) {
                builds++;
                return Text(
                  '${ref.watch(todayProvider).day}',
                  textDirection: TextDirection.ltr,
                );
              },
            ),
          ),
        ),
      );

  testWidgets('today moves on at midnight, day after day', (tester) async {
    now = DateTime(2026, 8, 5, 23, 59);
    await withClock(Clock(() => now), () async {
      await show(tester);
      expect(find.text('5'), findsOneWidget);

      now = DateTime(2026, 8, 6, 0, 0, 1);
      await tester.pump(const Duration(seconds: 61));
      await tester.pump();
      expect(find.text('6'), findsOneWidget);

      now = DateTime(2026, 8, 7, 0, 0, 2);
      await tester.pump(const Duration(days: 1));
      await tester.pump();
      expect(find.text('7'), findsOneWidget);
    });
  });

  testWidgets('today is right when the app comes back', (tester) async {
    now = DateTime(2026, 8, 5, 12);
    await withClock(Clock(() => now), () async {
      await show(tester);
      now = DateTime(2026, 8, 9, 12);
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('9'), findsOneWidget);

      // Nothing to work out again on the same day.
      final before = builds;
      now = DateTime(2026, 8, 9, 13);
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(builds, before);
    });
  });

  test('a new day changes the order of the list and ends trials', () {
    Subscription sub(String name, DateTime firstBill, {DateTime? trialEnd}) =>
        Subscription(
          id: name,
          name: name,
          price: 10,
          billingCycle: BillingCycle.monthly,
          category: SubscriptionCategory.other,
          firstBillDate: firstBill,
          createdAt: DateTime(2026),
          isFreeTrial: trialEnd != null,
          trialEndDate: trialEnd,
        );
    now = DateTime(2026, 8, 5, 12);
    withClock(Clock(() => now), () {
      final container = ProviderContainer(
        overrides: [
          localDataUidProvider.overrideWithValue(null),
          homeSortModeProvider.overrideWithValue(HomeSortMode.date),
          subscriptionProvider.overrideWith(
            (ref) => _Subs(ref, [
              sub('Trial', DateTime(2026, 8, 5), trialEnd: DateTime(2026, 8, 5)),
              sub('Gym', DateTime(2026, 1, 6)),
              sub('Books', DateTime(2026, 1, 20)),
            ]),
          ),
        ],
      );
      addTearDown(container.dispose);
      List<String> names() => [
            for (final sub in container.read(subscriptionProvider).value!)
              sub.name,
          ];
      expect(names(), ['Trial', 'Gym', 'Books']);
      expect(container.read(expiredTrialsProvider), isEmpty);

      now = DateTime(2026, 8, 6, 0, 0, 1);
      container.read(todayProvider.notifier).state = DateTime(2026, 8, 6);
      // The gym has billed today, and again in a month.
      expect(names(), ['Books', 'Trial', 'Gym']);
      expect(container.read(expiredTrialsProvider).single.name, 'Trial');
    });
  });

  testWidgets('reminders move along with the day', (tester) async {
    final reminders = _Reminders();
    final container = ProviderContainer(
      overrides: [
        currentFirebaseUserProvider.overrideWithValue(null),
        homeSortModeProvider.overrideWithValue(HomeSortMode.date),
        subscriptionProvider.overrideWith(
          (ref) => _Subs(ref, const [], reminders: reminders),
        ),
      ],
    )..read(subscriptionProvider);
    await tester.pump(const Duration(seconds: 2));
    expect(reminders.rebuilt, 0);

    container.read(todayProvider.notifier).state = DateTime(2026, 8, 6);
    await tester.pump(const Duration(seconds: 2));
    expect(reminders.rebuilt, 1);
    container.dispose();
  });
}

class _Reminders implements NotificationService {
  int rebuilt = 0;

  @override
  Future<void> rescheduleAllNotifications() async => rebuilt++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
