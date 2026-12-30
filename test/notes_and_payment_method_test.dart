import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:monthglass/models/credit_card.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/subscription_providers.dart';
import 'package:monthglass/services/budget_service.dart';
import 'package:monthglass/services/credit_card_service.dart';
import 'package:monthglass/services/currency_service.dart';
import 'package:monthglass/services/custom_category_service.dart';
import 'package:monthglass/services/database_service.dart';
import 'package:monthglass/services/notification_service.dart';
import 'package:monthglass/services/preferences_service.dart';
import 'package:monthglass/utils/payment_methods.dart';
import 'package:monthglass/utils/split_copies.dart';
import 'package:monthglass/widgets/add_subscription_sheet.dart';
import 'package:monthglass/widgets/subscription_card.dart';

/// Records what the sheet saves instead of writing it.
class _RecordingNotifier extends SubscriptionNotifier {
  _RecordingNotifier(super.databaseService, super.notificationService, super.ref);
  Subscription? saved;

  @override
  Future<void> updateSubscription(
    Subscription subscription, {
    bool? sharedWithAll,
    Subscription? before,
  }) async =>
      saved = subscription;
}

Subscription _sub({
  String? notes,
  String? paymentMethod,
  String? cardId,
  List<Map<String, dynamic>>? splitWith,
}) =>
    Subscription(
      id: 's1',
      name: 'Netflix',
      price: 15.49,
      billingCycle: BillingCycle.monthly,
      firstBillDate: DateTime(2026, 10, 5),
      category: SubscriptionCategory.entertainment,
      createdAt: DateTime(2026, 10, 5),
      notes: notes,
      paymentMethod: paymentMethod,
      cardId: cardId,
      splitWith: splitWith,
    );

void main() {
  late Directory tempDir;
  late CreditCardInfo card;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('monthglass_payment_');
    Hive.init(tempDir.path);
    DatabaseService.registerAdapters();
    DatabaseService().debugSetSubscriptionsBox(
      await Hive.openBox<Subscription>('payment_subs'),
    );
    await PreferencesService().initialize();
    await BudgetService().initialize();
    await CustomCategoryService().initialize();
    await CurrencyService().initialize();
    await CreditCardService().initialize();
    card = await CreditCardService()
        .addCard(name: 'Amex Gold', cutoffDay: 10, dueDay: 25);
  });

  tearDownAll(() async {
    await tempDir.delete(recursive: true);
  });

  group('storage', () {
    test('survives JSON (sync, backup)', () {
      final back = Subscription.fromJson(
        _sub(notes: 'Family plan', paymentMethod: 'upi').toJson(),
      );
      expect(back.notes, 'Family plan');
      expect(back.paymentMethod, 'upi');
    });

    test('data written before the field existed has no payment method', () {
      final json = _sub().toJson()..remove('paymentMethod');
      expect(Subscription.fromJson(json).paymentMethod, isNull);
    });

    test('survives Hive (HiveField 26)', () async {
      final box = await Hive.openBox<Subscription>('payment_roundtrip');
      await box.put('a', _sub(paymentMethod: 'paypal'));
      await box.put('b', _sub());
      await box.close();
      final reopened = await Hive.openBox<Subscription>('payment_roundtrip');
      expect(reopened.get('a')!.paymentMethod, 'paypal');
      expect(reopened.get('b')!.paymentMethod, isNull);
    });

    test('copyWith keeps both unless cleared', () {
      final sub = _sub(notes: 'n', paymentMethod: 'upi');
      expect(sub.copyWith(name: 'x').notes, 'n');
      expect(sub.copyWith(name: 'x').paymentMethod, 'upi');
      final cleared = sub.copyWith(clearNotes: true, clearPaymentMethod: true);
      expect(cleared.notes, isNull);
      expect(cleared.paymentMethod, isNull);
    });
  });

  test("a split copy carries the note but not the owner's payment method", () {
    final copy = partnerCopyFor(
      _sub(
        notes: 'Family plan',
        paymentMethod: 'upi',
        splitWith: [
          {'uid': 'me', 'sharePercent': 50, 'accepted': true},
        ],
      ),
      ownerUid: 'owner',
      myUid: 'me',
    )!;
    expect(copy.notes, 'Family plan');
    expect(copy.paymentMethod, isNull);
  });

  group('labels', () {
    test('method ids are unique', () {
      final ids = kPaymentMethods.map((m) => m.id).toList();
      expect(ids.toSet(), hasLength(ids.length));
    });

    test('a tracked card wins, then the method, then nothing', () {
      expect(paidWithLabel(_sub(cardId: card.id), card: card), 'Amex Gold');
      expect(paidWithLabel(_sub(paymentMethod: 'upi')), 'UPI');
      expect(paidWithLabel(_sub()), isNull);
    });

    test('an unknown method id is shown as it is', () {
      expect(paymentMethodLabel('crypto'), 'crypto');
    });
  });

  group('edit sheet', () {
    late _RecordingNotifier notifier;

    Future<void> open(WidgetTester tester, Subscription sub) async {
      tester.view.physicalSize = const Size(800, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authStateProvider.overrideWith((ref) => Stream.value(null)),
            subscriptionProvider.overrideWith(
              (ref) => notifier = _RecordingNotifier(
                DatabaseService(),
                NotificationService(),
                ref,
              ),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(body: AddSubscriptionSheet(subscription: sub)),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Finder paidWith() =>
        find.ancestor(of: find.text('Paid with'), matching: find.byType(InputDecorator)).first;

    Future<void> pick(WidgetTester tester, String label) async {
      await tester.tap(paidWith());
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    Future<Subscription> save(WidgetTester tester) async {
      await tester.tap(find.text('Save'));
      await tester.pump();
      return notifier.saved!;
    }

    testWidgets('saves a note and a payment method', (tester) async {
      await open(tester, _sub());
      await pick(tester, 'UPI');
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Notes (optional)'),
        '  Family plan  ',
      );
      final saved = await save(tester);
      expect(saved.paymentMethod, 'upi');
      expect(saved.cardId, isNull);
      expect(saved.notes, 'Family plan');
    });

    testWidgets('picking a tracked card replaces the method', (tester) async {
      await open(tester, _sub(paymentMethod: 'upi'));
      await pick(tester, 'Amex Gold');
      final saved = await save(tester);
      expect(saved.cardId, card.id);
      expect(saved.paymentMethod, isNull);
    });

    testWidgets('both can be cleared', (tester) async {
      await open(tester, _sub(notes: 'old', paymentMethod: 'upi'));
      await pick(tester, 'Not set');
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Notes (optional)'),
        '',
      );
      final saved = await save(tester);
      expect(saved.paymentMethod, isNull);
      expect(saved.notes, isNull);
    });

    testWidgets('a card from another device is kept', (tester) async {
      await open(tester, _sub(cardId: 'elsewhere'));
      expect(tester.takeException(), isNull);
      expect(find.text('Card on another device'), findsOneWidget);
      expect((await save(tester)).cardId, 'elsewhere');
    });

    testWidgets('a method from a newer version is kept', (tester) async {
      await open(tester, _sub(paymentMethod: 'crypto'));
      expect(tester.takeException(), isNull);
      expect((await save(tester)).paymentMethod, 'crypto');
    });
  });

  group('details', () {
    Future<void> openDetails(
      WidgetTester tester,
      Subscription sub, {
      bool isPartnerSub = false,
    }) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authStateProvider.overrideWith((ref) => Stream.value(null)),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SubscriptionCard(
                subscription: sub,
                isPartnerSub: isPartnerSub,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Netflix'));
      await tester.pumpAndSettle();
    }

    testWidgets('show the note and the payment method', (tester) async {
      await openDetails(tester, _sub(notes: 'Cancel by mail', paymentMethod: 'upi'));
      expect(find.text('Paid with'), findsOneWidget);
      expect(find.text('UPI'), findsOneWidget);
      expect(find.text('Cancel by mail'), findsOneWidget);
    });

    testWidgets('leave both out when not set', (tester) async {
      await openDetails(tester, _sub(notes: ' '));
      expect(find.text('Paid with'), findsNothing);
      expect(find.text('Notes'), findsNothing);
    });

    testWidgets("hide another member's payment method", (tester) async {
      await openDetails(
        tester,
        _sub(notes: 'Family plan', paymentMethod: 'upi'),
        isPartnerSub: true,
      );
      expect(find.text('Paid with'), findsNothing);
      expect(find.text('Family plan'), findsOneWidget);
    });
  });
}
