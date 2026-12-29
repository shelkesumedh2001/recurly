import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/split_proposal.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/preferences_providers.dart';
import 'package:monthglass/providers/subscription_providers.dart';
import 'package:monthglass/services/account_ledger.dart';
import 'package:monthglass/services/budget_service.dart';
import 'package:monthglass/services/credit_card_service.dart';
import 'package:monthglass/services/currency_service.dart';
import 'package:monthglass/services/custom_category_service.dart';
import 'package:monthglass/services/database_service.dart';
import 'package:monthglass/services/preferences_service.dart';
import 'package:monthglass/services/split_service.dart';
import 'package:monthglass/services/sync_queue.dart';
import 'package:monthglass/services/sync_service.dart';

import 'helpers/fakes.dart';

const _me = 'uid-a';
const _member = 'uid-b';

/// One of the user's phones: its own data, and the app as it runs there.
class _Phone {
  _Phone(this.subs, this._queue, this._ledger);

  static Future<_Phone> create(String name) async => _Phone(
        await memoryBox<Subscription>('$name-subs'),
        await memoryBox<dynamic>('$name-queue'),
        await memoryBox<dynamic>('$name-ledger'),
      );

  final Box<Subscription> subs;
  final Box<dynamic> _queue;
  final Box<dynamic> _ledger;
  ProviderContainer? _app;

  SubscriptionNotifier get app => _app!.read(subscriptionProvider.notifier);
  Subscription get gym => subs.get('gym')!;

  Future<void> open(FirebaseFirestore network, {bool shareAll = true}) async {
    DatabaseService().debugSetSubscriptionsBox(SlowBox(subs));
    SyncQueue.debugSetInstance(SyncQueue.withBox(SlowBox(_queue)));
    AccountLedger().debugSetBox(SlowBox(_ledger));
    connect(network);
    final app = _app = ProviderContainer(
      overrides: [
        currentFirebaseUserProvider.overrideWithValue(FakeUser(_me)),
        notificationServiceProvider.overrideWithValue(NoReminders()),
      ],
    );
    await app
        .read(preferencesProvider.notifier)
        .setHouseholdShareAll(shareAll);
    unawaited(this.app.settleOldSplits(upload: false));
    await SyncService().initialize(_me);
    await this.app.settleOldSplits();
    await settle();
  }

  static void connect(FirebaseFirestore network) =>
      SyncService.debugFirestoreOverride = network;

  Future<void> close() async {
    SyncService().dispose();
    await settle();
    _app?.dispose();
    _app = null;
  }
}

/// Who sees a sub is the user's choice. It has to hold whatever happens to the
/// sub otherwise, on whichever device and in whichever order it arrives.
void main() {
  late Directory dir;
  late FakeFirebaseFirestore fs;
  late _Phone phone;
  late _Phone tablet;

  CollectionReference<Map<String, dynamic>> cloud([String uid = _me]) =>
      fs.collection('users').doc(uid).collection('subscriptions');

  Future<Map<String, dynamic>> gymDoc() async =>
      (await cloud().doc('gym').get()).data()!;

  Future<bool> isVisible([String id = 'gym']) async =>
      (await cloud().doc(id).get()).data()!['householdVisible'] as bool;

  DateTime time(int minute) => DateTime(2026, 12, 9, 12, minute);

  /// Do [what] at a certain time.
  Future<T> at<T>(int minute, Future<T> Function() what) =>
      withClock(Clock.fixed(time(minute)), () async {
        final result = await what();
        await settle();
        return result;
      });

  Subscription sub(
    String id, {
    double price = 100,
    bool shared = true,
    DateTime? chosenAt,
    DateTime? updatedAt,
    DateTime? createdAt,
    bool split = false,
  }) =>
      Subscription(
        id: id,
        name: id,
        price: price,
        billingCycle: BillingCycle.monthly,
        firstBillDate: DateTime(2026, 6),
        category: SubscriptionCategory.other,
        createdAt: createdAt ?? DateTime(2026),
        updatedAt: updatedAt ?? DateTime(2026, 12),
        ownerUid: _me,
        sharedWithAll: shared,
        sharingChosenAt: chosenAt,
        splitWith: split
            ? [
                {'uid': _member, 'sharePercent': 50.0, 'accepted': true},
              ]
            : null,
      );

  Future<void> memberLeavesSplit() => SplitService().rejectSplit(
        partnerUid: _member,
        proposal: SplitProposal(
          subId: 'gym',
          ownerUid: _me,
          partnerUid: _member,
          subscriptionName: 'gym',
          totalPrice: 100,
          partnerSharePercent: 50,
          createdAt: DateTime(2026, 12),
        ),
      );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sharing_choice');
    Hive.init(dir.path);
    DatabaseService.registerAdapters();
    await PreferencesService().initialize();
    await BudgetService().initialize();
    await CustomCategoryService().initialize();
    await CurrencyService().initialize();
    await CreditCardService().initialize();
    fs = FakeFirebaseFirestore();
    SplitService.debugFirestoreOverride = fs;
    for (final uid in [_me, _member]) {
      await fs.collection('users').doc(uid).set({'householdId': 'h'});
    }
    await fs.collection('households').doc('h').set({
      'members': [_me, _member],
    });
    phone = await _Phone.create('phone');
    tablet = await _Phone.create('tablet');
  });

  tearDown(() async {
    await phone.close();
    await tablet.close();
    SyncService.debugFirestoreOverride = null;
    SplitService.debugFirestoreOverride = null;
    SyncQueue.debugSetInstance(null);
    AccountLedger().debugSetBox(null);
    await Hive.close();
    await dir.delete(recursive: true);
  });

  group('a hidden sub stays hidden', () {
    test('when a form opened before that is saved', () async {
      await cloud().doc('gym').set(sub('gym').toJson());
      await phone.open(fs);
      final inForm = phone.gym.copyWith(price: 120);
      await cloud().doc('gym').set(
            sub('gym', shared: false, chosenAt: time(1), split: true).toJson(),
          );
      await settle();
      await at(2, () => phone.app.updateSubscription(inForm));
      final doc = await gymDoc();
      expect((doc['price'], doc['sharedWithAll']), (120, false));
      expect(doc['splitWith'], hasLength(1));
      expect(phone.gym.sharedWithAll, isFalse);
    });

    test('when such a form is saved without a connection', () async {
      await cloud().doc('gym').set(
            sub('gym', shared: false, chosenAt: time(1), split: true).toJson(),
          );
      await phone.open(fs);
      _Phone.connect(NoUploads(fs));
      await at(2, () => phone.app.updateSubscription(sub('gym', price: 120)));
      expect((phone.gym.price, phone.gym.sharedWithAll), (120, false));
      expect(phone.gym.splitWith, hasLength(1));
    });

    test('when an older choice to show it arrives late, with a new price',
        () async {
      await cloud()
          .doc('gym')
          .set(sub('gym', shared: false, chosenAt: time(0)).toJson());
      await phone.open(fs);
      await phone.close();

      await phone.open(Offline(fs));
      await at(1, () async {
        await phone.app.updateSubscription(phone.gym, sharedWithAll: true);
      });
      await phone.close();

      await tablet.open(fs);
      await at(2, () async {
        await tablet.app.updateSubscription(tablet.gym, sharedWithAll: false);
      });
      await tablet.close();

      await phone.open(Offline(fs));
      await at(3, () async {
        await phone.app.updateSubscription(phone.gym.copyWith(price: 120));
      });
      await phone.close();
      await phone.open(fs);
      expect((await gymDoc())['price'], 120);
      expect(await isVisible(), isFalse);
      expect(phone.gym.householdVisible, isFalse);
    });

    test('when its split ends while a change waits to be uploaded', () async {
      await cloud()
          .doc('gym')
          .set(sub('gym', shared: false, chosenAt: time(0)).toJson());
      await phone.open(fs);
      await SplitService()
          .proposeSplit(ownerUid: _me, subId: 'gym', shares: {_member: 50});
      await settle();
      expect(await isVisible(), isTrue);

      _Phone.connect(NoUploads(fs));
      await at(1, () async {
        await phone.app.updateSubscription(phone.gym.copyWith(price: 120));
      });
      await memberLeavesSplit();
      await settle();
      _Phone.connect(fs);
      await SyncService().drainPendingOps(_me);
      await settle();
      final doc = await gymDoc();
      expect((doc['price'], doc['splitWith']), (120, null));
      expect(await isVisible(), isFalse);
      expect(phone.gym.householdVisible, isFalse);
    });

    test('when its split ends while the app is closed', () async {
      await cloud().doc('gym').set(
            sub('gym', shared: false, chosenAt: time(0), split: true).toJson(),
          );
      await phone.open(fs);
      await phone.close();
      await memberLeavesSplit();
      expect(await isVisible(), isTrue);
      await phone.open(fs);
      expect(await isVisible(), isFalse);
    });

    test('also when it was hidden during the split', () async {
      await cloud().doc('gym').set(sub('gym', split: true).toJson());
      await phone.open(fs);
      await at(1, () => phone.app.applyHouseholdVisibility(shareAll: false));
      expect(await isVisible(), isTrue);
      await SplitService().removeSplit(ownerUid: _me, subId: 'gym');
      await settle();
      expect(await isVisible(), isFalse);
      expect(phone.gym.householdVisible, isFalse);
    });

    test('for the members, even while its document says otherwise', () async {
      final left = sub('gym', shared: false, chosenAt: time(0)).toJson();
      await cloud().doc('gym').set({...left, 'householdVisible': true});
      await cloud().doc('tv').set(sub('tv').toJson());
      SyncService.debugFirestoreOverride = fs;
      await SyncService().initializeHouseholdSync(_member, 'h');
      await settle();
      expect(
        SyncService().partnerSubscriptions.value.map((s) => s.id),
        ['tv'],
      );
    });
  });

  group('a choice to show a sub', () {
    test('is not undone by the app hiding it after an earlier split', () async {
      await cloud().doc('gym').set(
            sub('gym', shared: false, chosenAt: time(0), split: true).toJson(),
          );
      await phone.open(fs);
      _Phone.connect(NoUploads(fs));
      await memberLeavesSplit();
      await settle();
      expect(phone.gym.householdVisible, isFalse);
      await phone.close();

      await tablet.open(fs);
      await at(1, () async {
        await tablet.app.updateSubscription(tablet.gym, sharedWithAll: true);
      });
      await tablet.close();
      await phone.open(fs);
      expect(await isVisible(), isTrue);
      expect(phone.gym.householdVisible, isTrue);
    });

    test('is not lost when the app is closed before it is uploaded', () async {
      await cloud()
          .doc('gym')
          .set(sub('gym', shared: false, chosenAt: time(0)).toJson());
      await phone.open(fs);
      await phone.close();
      await phone.subs.put(
        'gym',
        phone.gym.copyWith(sharing: (withAll: true, at: time(1))),
      );
      await phone.open(fs);
      expect(await isVisible(), isTrue);
    });

    test('does not bring back an outdated price', () async {
      await cloud()
          .doc('gym')
          .set(sub('gym', shared: false, chosenAt: time(0)).toJson());
      await phone.open(fs);
      await phone.close();
      await cloud().doc('gym').update({
        'price': 120.0,
        'updatedAt': time(1).toUtc().toIso8601String(),
      });
      await phone.open(Offline(fs));
      await at(2, () async {
        await phone.app.updateSubscription(phone.gym, sharedWithAll: true);
      });
      await phone.close();
      await phone.open(fs);
      expect((await gymDoc())['price'], 120);
      expect(await isVisible(), isTrue);
    });
  });

  group('a choice for all subs', () {
    test('counts from when it was made, not from when it is uploaded',
        () async {
      for (final id in ['gym', 'tv']) {
        await cloud()
            .doc(id)
            .set(sub(id, shared: false, chosenAt: time(0)).toJson());
      }
      await phone.open(fs);
      // While the first one uploads, another device hides both.
      var hidden = false;
      _Phone.connect(
        WhileUploading(fs, () async {
          if (hidden) return;
          hidden = true;
          for (final id in ['gym', 'tv']) {
            await cloud()
                .doc(id)
                .set(sub(id, shared: false, chosenAt: time(11)).toJson());
          }
        }),
      );
      await at(10, () => phone.app.applyHouseholdVisibility(shareAll: true));
      await settle();
      expect(await isVisible(), isFalse);
      expect(await isVisible('tv'), isFalse);
    });

    test('also counts for a sub that arrives later from another device',
        () async {
      await tablet.open(Offline(fs));
      await at(1, () async {
        await tablet.app
            .addSubscription(sub('gym', chosenAt: time(1), createdAt: time(1)));
      });
      await tablet.close();
      await phone.open(fs);
      await at(5, () => phone.app.applyHouseholdVisibility(shareAll: false));
      await phone.close();
      await tablet.open(fs);
      expect(await isVisible(), isTrue);
      await tablet.close();
      await phone.open(fs);
      expect(await isVisible(), isFalse);
    });

    test('replaces an earlier one from another device that arrives late',
        () async {
      await cloud()
          .doc('gym')
          .set(sub('gym', shared: false, chosenAt: time(0)).toJson());
      await tablet.open(fs);
      await tablet.close();
      await tablet.open(Offline(fs));
      await at(1, () async {
        await tablet.app.updateSubscription(tablet.gym, sharedWithAll: true);
      });
      await tablet.close();
      await phone.open(fs);
      await at(2, () => phone.app.applyHouseholdVisibility(shareAll: false));
      await phone.close();
      await tablet.open(fs);
      expect(await isVisible(), isFalse);
      expect(tablet.gym.householdVisible, isFalse);
    });

    test('is on the server before a household is joined', () async {
      await cloud().doc('gym').set(sub('gym').toJson());
      await cloud().doc('tv').set(sub('tv', split: true).toJson());
      SyncService.debugFirestoreOverride = fs;
      await SyncService().confirmOnlySplitsVisible(_me);
      expect(await isVisible(), isFalse);
      expect(await isVisible('tv'), isTrue);
      final tv = (await cloud().doc('tv').get()).data()!;
      expect(tv['sharedWithAll'], isFalse);
    });
  });

  group('a split made before 1.1.0', () {
    Future<void> endSplit({required bool shareAll}) async {
      final old = sub('gym', split: true).toJson()
        ..remove('sharedWithAll')
        ..remove('sharingChosenAt');
      await cloud().doc('gym').set(old);
      await phone.open(fs, shareAll: shareAll);
      expect(await isVisible(), isTrue);
      await memberLeavesSplit();
      await settle();
    }

    test('leaves the sub private with "only the ones I split"', () async {
      await endSplit(shareAll: false);
      expect(await isVisible(), isFalse);
    });

    test('leaves it visible otherwise', () async {
      await endSplit(shareAll: true);
      expect(await isVisible(), isTrue);
    });
  });

  group('saving only who sees it', () {
    late Subscription inForm;

    setUp(() async {
      await cloud().doc('gym').set(sub('gym').toJson());
      await phone.open(fs);
      inForm = phone.gym;
    });

    Future<void> hide() => at(
          2,
          () => phone.app.updateSubscription(
            inForm.copyWith(),
            sharedWithAll: false,
            before: inForm,
          ),
        );

    test('keeps a price that arrived while the form was open', () async {
      await cloud()
          .doc('gym')
          .set(sub('gym', price: 120, updatedAt: time(1)).toJson());
      await settle();
      await hide();
      final doc = await gymDoc();
      expect((doc['price'], doc['sharedWithAll']), (120, false));
    });

    test('does not put back a sub deleted while the form was open', () async {
      await cloud().doc('gym').delete();
      await settle();
      await hide();
      expect(phone.subs.get('gym'), isNull);
      expect((await cloud().doc('gym').get()).exists, isFalse);
    });
  });

  group('when updating from an older version', () {
    Map<String, dynamic> old(Subscription sub) => {
          ...sub.toJson()
            ..remove('sharedWithAll')
            ..remove('sharingChosenAt'),
          'updatedAt': sub.updatedAt!.toIso8601String(),
        };

    test('a private sub stays private if its member declined before', () async {
      await phone.subs.put(
        'gym',
        Subscription.fromJson(old(sub('gym', split: true))),
      );
      await cloud().doc('gym').set({
        ...old(sub('gym', updatedAt: time(1))),
        'householdVisible': true,
      });
      await phone.open(fs, shareAll: false);
      expect(phone.gym.sharedWithAll, isFalse);
      expect(await isVisible(), isFalse);
    });

    test('also one restored from a backup while signed out', () async {
      await phone.subs.put(
        'gym',
        Subscription.fromJson(old(sub('gym', split: true)))..ownerUid = null,
      );
      await cloud().doc('gym').set({
        ...old(sub('gym', updatedAt: time(1))),
        'householdVisible': true,
      });
      await phone.open(fs, shareAll: false);
      expect(phone.gym.sharedWithAll, isFalse);
      expect(await isVisible(), isFalse);
    });

    for (final shown in [true, false]) {
      test('the later of two choices counts (${shown ? 'shown' : 'hidden'})',
          () async {
        final earlier = sub('gym', shared: !shown, updatedAt: time(0));
        final later = sub('gym', shared: shown, updatedAt: time(1));
        // The earlier one here, then the other way round.
        await phone.subs.put('gym', Subscription.fromJson(old(earlier)));
        await cloud().doc('gym').set(old(later));
        await phone.open(fs);
        expect((phone.gym.sharedWithAll, await isVisible()), (shown, shown));
        await phone.close();

        await tablet.subs.put('gym', Subscription.fromJson(old(later)));
        await cloud().doc('gym').set(old(earlier));
        await tablet.open(fs);
        expect((tablet.gym.sharedWithAll, await isVisible()), (shown, shown));
      });
    }

    test('a price changed since does not undo that it was hidden', () async {
      final shown = Subscription.fromJson(old(sub('gym', updatedAt: time(0))));
      await phone.subs.put(
        'gym',
        shown.copyWith(
          price: 120,
          updatedAt: time(5),
          priceHistory: [
            {'price': 100.0, 'currency': 'USD', 'date': '2026-12-09'},
          ],
        ),
      );
      await cloud()
          .doc('gym')
          .set(old(sub('gym', shared: false, updatedAt: time(1))));
      await phone.open(fs);
      expect((await gymDoc())['price'], 120);
      expect(await isVisible(), isFalse);
    });
  });
}
