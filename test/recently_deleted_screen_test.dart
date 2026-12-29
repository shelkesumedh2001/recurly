import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/main.dart' show rootNavigatorKey;
import 'package:monthglass/models/custom_category.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/providers/category_providers.dart';
import 'package:monthglass/providers/subscription_providers.dart';
import 'package:monthglass/screens/recently_deleted_screen.dart';
import 'package:monthglass/services/database_service.dart';

class _FakeDatabase extends Fake implements DatabaseService {
  _FakeDatabase(this.deleted);
  List<Subscription> deleted;

  @override
  List<Subscription> getRecentlyDeletedSubscriptions() => [...deleted];

  @override
  int getDaysUntilPermanentDeletion(Subscription subscription) => 29;
}

/// Records calls; the real notifier needs Hive and notifications.
class _FakeNotifier extends StateNotifier<AsyncValue<List<Subscription>>>
    implements SubscriptionNotifier {
  _FakeNotifier() : super(const AsyncValue.data([]));

  final calls = <String>[];

  void changedElsewhere() => state = AsyncValue.data([...state.value!]);

  @override
  Future<void> deleteSubscription(String id) async => calls.add('delete $id');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Subscription sub(String id, String name) => Subscription(
        id: id,
        name: name,
        price: 10,
        category: SubscriptionCategory.other,
        billingCycle: BillingCycle.monthly,
        firstBillDate: DateTime(2026),
        createdAt: DateTime(2026),
        deletedAt: DateTime(2026, 3, 5),
      );

  testWidgets('one restored on another device leaves the page', (tester) async {
    final database = _FakeDatabase([sub('gym', 'Gym'), sub('tv', 'TV')]);
    final notifier = _FakeNotifier();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseServiceProvider.overrideWithValue(database),
          subscriptionProvider.overrideWith((ref) => notifier),
          categoryOfProvider.overrideWithValue(
            (_) => UnifiedCategory.fromEnum(SubscriptionCategory.other),
          ),
        ],
        child: MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: const RecentlyDeletedScreen(),
        ),
      ),
    );
    expect(find.text('TV'), findsOneWidget);

    // Also while the question before deleting it is open.
    await tester.drag(find.text('TV'), const Offset(-700, 0));
    await tester.pumpAndSettle();
    database.deleted = [sub('gym', 'Gym')];
    notifier.changedElsewhere();
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete Forever'));
    await tester.pumpAndSettle();

    expect(find.text('TV'), findsNothing);
    expect(find.text('Gym'), findsOneWidget);
    expect(notifier.calls, isEmpty);
  });
}
