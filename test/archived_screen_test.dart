import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/main.dart' show rootNavigatorKey;
import 'package:monthglass/models/custom_category.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/category_providers.dart';
import 'package:monthglass/providers/household_providers.dart';
import 'package:monthglass/providers/subscription_providers.dart';
import 'package:monthglass/screens/archived_screen.dart';
import 'package:monthglass/services/database_service.dart';

class _FakeDatabase extends Fake implements DatabaseService {
  _FakeDatabase(this.archived);

  final List<Subscription> archived;

  @override
  List<Subscription> getArchivedSubscriptions() => archived;

  /// Changed on another device while the screen is open.
  final changed = <String, Subscription>{};

  @override
  Subscription? getSubscriptionById(String id) =>
      changed[id] ?? archived.firstWhere((sub) => sub.id == id);
}

/// Records calls; the real notifier needs Hive and notifications.
class _FakeNotifier extends StateNotifier<AsyncValue<List<Subscription>>>
    implements SubscriptionNotifier {
  _FakeNotifier() : super(const AsyncValue.data([]));

  final calls = <String>[];

  @override
  Future<void> unarchiveSubscription(String id) async =>
      calls.add('unarchive $id');

  @override
  Future<void> deleteSubscription(String id) async => calls.add('delete $id');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _FakeNotifier notifier;
  late _FakeDatabase database;

  Subscription sub(String id, String name, {DateTime? archivedAt, String? owner}) =>
      Subscription(
        id: id,
        name: name,
        price: 10,
        billingCycle: BillingCycle.monthly,
        firstBillDate: DateTime(2026, 1, 10),
        category: SubscriptionCategory.other,
        createdAt: DateTime(2026),
        isArchived: true,
        archivedAt: archivedAt,
        ownerUid: owner,
      );

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseServiceProvider.overrideWithValue(database),
            localDataUidProvider.overrideWithValue('me'),
            memberNameProvider.overrideWithValue((_) => 'Alex'),
            subscriptionProvider.overrideWith((ref) => notifier),
            categoryOfProvider.overrideWithValue(
              (_) => UnifiedCategory.fromEnum(SubscriptionCategory.other),
            ),
          ],
          child: MaterialApp(
            navigatorKey: rootNavigatorKey,
            home: const ArchivedScreen(),
          ),
        ),
      );

  setUp(() {
    notifier = _FakeNotifier();
    database = _FakeDatabase([
      sub('gym', 'Gym', archivedAt: DateTime(2026, 3, 5, 18)),
      sub('tv', 'TV', owner: 'me'),
    ]);
  });

  testWidgets('one that is active again elsewhere is not deleted',
      (tester) async {
    await pump(tester);
    await tester.tap(find.text('TV'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete Forever'));
    await tester.pumpAndSettle();
    database.changed['tv'] = sub('tv', 'TV').copyWith(isArchived: false);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(notifier.calls, isEmpty);
    expect(find.text('TV was changed on another device'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets("a member's copy can't be changed", (tester) async {
    database = _FakeDatabase([sub('tv', 'TV', owner: 'other')]);
    await pump(tester);
    await tester.tap(find.text('TV'));
    await tester.pumpAndSettle();
    expect(find.text('Delete Forever'), findsNothing);
    expect(find.textContaining('Alex pays for TV'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
    await tester.drag(find.text('TV'), const Offset(700, 0));
    await tester.pumpAndSettle();
    expect(notifier.calls, isEmpty);
    expect(find.text('TV'), findsOneWidget);
  });

  testWidgets('says when a subscription was archived, if that is known',
      (tester) async {
    await pump(tester);
    expect(find.text('Ended on Mar 5, 2026'), findsOneWidget);
    // The title of the page, and the one from before this was noted.
    expect(find.text('Archived'), findsNWidgets(2));
  });

  testWidgets('a tap offers to unarchive it', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Gym'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unarchive'));
    await tester.pumpAndSettle();
    expect(notifier.calls, ['unarchive gym']);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('a tap offers to delete it, which asks first', (tester) async {
    await pump(tester);
    await tester.tap(find.text('TV'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete Forever'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    expect(notifier.calls, isEmpty);

    await tester.tap(find.text('Delete Forever'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(notifier.calls, ['delete tv']);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('its buttons can be read on a phone, also held sideways',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final size in const [Size(360, 800), Size(800, 360)]) {
      tester.view.physicalSize = size;
      await pump(tester);
      await tester.tap(find.text('TV'));
      await tester.pumpAndSettle();

      final label = find.text('Delete Forever');
      expect(
        tester.renderObject<RenderParagraph>(label).size.height,
        lessThan(30),
        reason: 'on one line at $size',
      );
      await tester.ensureVisible(find.text('Cancel'));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(label, findsNothing);
    }
  });
}
