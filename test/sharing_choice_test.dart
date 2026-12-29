import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/household.dart';
import 'package:monthglass/models/split_proposal.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/models/user_profile.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/household_providers.dart';
import 'package:monthglass/providers/preferences_providers.dart';
import 'package:monthglass/providers/subscription_providers.dart';
import 'package:monthglass/providers/sync_providers.dart';
import 'package:monthglass/services/account_ledger.dart';
import 'package:monthglass/services/budget_service.dart';
import 'package:monthglass/services/credit_card_service.dart';
import 'package:monthglass/services/currency_service.dart';
import 'package:monthglass/services/custom_category_service.dart';
import 'package:monthglass/services/database_service.dart';
import 'package:monthglass/services/household_service.dart';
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

  /// What new subs start with here.
  bool get shareAll => _app!.read(preferencesProvider).householdShareAll;

  /// Start the app, with [shareAll] as the setting it has on this phone.
  /// [cachedProfile] is what the phone still has of the user's profile. The
  /// current one follows, if [profileArrives].
  Future<void> open(
    FirebaseFirestore network, {
    bool shareAll = true,
    String uid = _me,
    Map<String, dynamic>? cachedProfile,
    bool profileArrives = true,
  }) async {
    Stream<UserProfile?> profile() async* {
      if (cachedProfile != null) {
        yield UserProfile.fromJson({...cachedProfile, 'uid': uid});
      }
      if (network is Offline || !profileArrives) return;
      yield* network.collection('users').doc(uid).snapshots().map(
            (doc) => UserProfile.fromJson({...?doc.data(), 'uid': uid}),
          );
    }

    DatabaseService().debugSetSubscriptionsBox(SlowBox(subs));
    SyncQueue.debugSetInstance(SyncQueue.withBox(SlowBox(_queue)));
    AccountLedger().debugSetBox(SlowBox(_ledger));
    connect(network);
    final app = _app = ProviderContainer(
      overrides: [
        currentFirebaseUserProvider.overrideWithValue(FakeUser(uid)),
        currentUserProfileProvider.overrideWith((ref) => profile()),
        notificationServiceProvider.overrideWithValue(NoReminders()),
      ],
    );
    await app
        .read(preferencesProvider.notifier)
        .setHouseholdShareAll(shareAll);
    app.listen(sharingChoiceSyncProvider, (_, __) {});
    unawaited(this.app.settleOldSplits(upload: false));
    await SyncService().initialize(uid);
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

/// Counts how often the household is loaded.
class _Households extends Fake implements HouseholdService {
  _Households(this._network);

  final FirebaseFirestore _network;
  int loaded = 0;

  @override
  Stream<Household?> listenToHousehold(String householdId) {
    loaded++;
    return HouseholdService.withFirestore(_network)
        .listenToHousehold(householdId);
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
      // From a version that doesn't know of the choice.
      await cloud().doc('tv').set(
            sub('tv', createdAt: time(1)).toJson()..remove('sharedWithAll'),
          );
      await settle();
      expect(await isVisible('tv'), isFalse);
      await phone.close();
      await tablet.open(fs);
      expect(await isVisible(), isFalse);
      expect(tablet.gym.householdVisible, isFalse);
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

    group('on another device', () {
      DocumentReference<Map<String, dynamic>> profile([String uid = _me]) =>
          fs.collection('users').doc(uid);
      Future<SharingChoice?> inProfile([String uid = _me]) async =>
          UserProfile.sharingIn((await profile(uid).get()).data());

      /// Choose on [device] at 12:[minute], and close the app.
      Future<void> choose(
        _Phone device,
        int minute, {
        required bool shareAll,
        bool offline = false,
      }) async {
        await device.open(offline ? Offline(fs) : fs);
        await at(
          minute,
          () => device.app.applyHouseholdVisibility(shareAll: shareAll),
        );
        await device.close();
      }

      /// Add a sub on [device], as its form does if the user chooses nothing
      /// about who sees it, or else [chosen].
      Future<void> addGym(_Phone device, int minute, {bool? chosen}) =>
          at(minute, () async {
            final sharing = device.app.sharingOfNew(chosen: chosen);
            await device.app.addSubscription(
              sub(
                'gym',
                createdAt: time(minute),
                shared: sharing.withAll,
                chosenAt: sharing.at,
              ),
            );
          });

      test('is what new subs start with', () async {
        for (final (minute, shareAll) in [(1, false), (2, true)]) {
          await choose(phone, minute, shareAll: shareAll);
          await tablet.open(fs, shareAll: !shareAll);
          expect(tablet.shareAll, shareAll);
          expect(tablet.app.sharingOfNew().withAll, shareAll);
          await tablet.close();
        }
      });

      test('gives way to a later one, whichever arrives first', () async {
        await choose(tablet, 5, shareAll: true);
        await choose(phone, 3, shareAll: false, offline: true);
        await profile().update(
          UserProfile.withSharing((withAll: false, at: time(3))),
        );
        expect(await inProfile(), (withAll: true, at: time(5)));
        await phone.open(fs, shareAll: false);
        expect(phone.shareAll, isTrue);
      });

      test('is sent once there is a connection', () async {
        await choose(phone, 3, shareAll: false, offline: true);
        expect(await inProfile(), isNull);
        await phone.open(fs);
        expect(await inProfile(), (withAll: false, at: time(3)));
        expect(phone.shareAll, isFalse);
      });

      test('is not sent again and again when it is refused', () async {
        final refused = {_me: 'permission-denied'};
        await phone.open(Profiles(fs, onWrite: refused));
        await at(5, () => phone.app.applyHouseholdVisibility(shareAll: false));
        refused.clear();
        await profile().update({'displayName': 'Sam'});
        await settle();
        expect(await inProfile(), isNull);
        await phone.close();
        await phone.open(fs);
        expect(await inProfile(), (withAll: false, at: time(5)));
      });

      test('made before 1.1.0 counts for new subs if there is no other',
          () async {
        await cloud().doc('gym').set(sub('gym', chosenAt: time(0)).toJson());
        await phone.open(fs, shareAll: false);
        await phone.close();
        await tablet.open(fs);
        expect(tablet.shareAll, isFalse);
        expect(await isVisible(), isTrue);
        await tablet.close();

        await choose(phone, 5, shareAll: true);
        final third = await _Phone.create('third');
        // It has the profile from before the choice was made.
        await third.open(
          fs,
          shareAll: false,
          cachedProfile: {'householdId': 'h'},
        );
        expect(third.shareAll, isTrue);
        expect(await inProfile(), (withAll: true, at: time(5)));
        await third.close();
      });

      test('is not one left from a former household', () async {
        await profile().set({'uid': _me});
        await phone.open(fs, shareAll: false);
        expect(await inProfile(), isNull);
      });

      test('belongs to the account that made it', () async {
        await cloud(_member).doc('tv').set(
              (sub('tv', split: true)..ownerUid = _member).toJson()
                ..remove('sharedWithAll'),
            );
        await choose(phone, 5, shareAll: false);
        // The phone has one setting for all accounts.
        await phone.open(
          fs,
          uid: _member,
          shareAll: false,
          profileArrives: false,
        );
        expect(phone.subs.get('tv')!.sharedWithAll, isTrue);
        await phone.close();
        await phone.open(fs, uid: _member, shareAll: false);
        expect(phone.shareAll, isTrue);
        expect(await inProfile(_member), isNull);
        await phone.close();
        await phone.open(fs);
        expect(phone.shareAll, isFalse);
      });

      test('made before 1.1.0 was one for all accounts on the phone', () async {
        for (final uid in [_me, _member]) {
          await profile(uid).set({'householdId': 'h'});
        }
        await cloud(_member).doc('tv').set(
              (sub('tv', split: true)..ownerUid = _member).toJson()
                ..remove('sharedWithAll'),
            );
        await phone.open(fs, shareAll: false);
        await at(5, () => phone.app.applyHouseholdVisibility(shareAll: true));
        await phone.close();
        await phone.open(fs, uid: _member);
        expect(phone.shareAll, isFalse);
        expect(phone.subs.get('tv')!.sharedWithAll, isFalse);
        // Who of them had chosen it is unknown: only for this phone.
        expect(await inProfile(_member), isNull);
        await phone.close();

        // Also while the setting on the phone is still the other one's.
        await phone.open(Offline(fs), uid: _member);
        expect(phone.app.sharesNewSubs, isFalse);
        expect(phone.app.sharingOfNew().withAll, isFalse);
      });

      test('is not noted as the setting of all accounts', () async {
        final ledger = AccountLedger()
          ..debugSetBox(await memoryBox<dynamic>('ledger'));
        await ledger.setSharingChoice(_me, (withAll: false, at: time(5)));
        await ledger.noteSharedSetting(setting: false);
        expect(ledger.sharesAll(_member, setting: false), isTrue);
      });

      test('does not outdo one for a new sub when a clock was ahead', () async {
        await choose(phone, 50, shareAll: true);
        for (final (chosen, shown) in [(false, true), (null, false)]) {
          await tablet.open(fs);
          await at(10, () async {
            final sharing =
                tablet.app.sharingOfNew(chosen: chosen, shown: shown);
            await tablet.app.addSubscription(
              sub('gym', shared: sharing.withAll, chosenAt: sharing.at),
            );
          });
          expect(await isVisible(), isFalse);
          await tablet.app.deleteSubscription('gym');
          await settle();
          await tablet.close();
        }
      });

      test('keeps the others\' subs when made without a connection', () async {
        final profiles = StreamController<UserProfile?>();
        addTearDown(profiles.close);
        UserProfile mine({SharingChoice? sharing}) => UserProfile(
              uid: _me,
              displayName: 'Sam',
              email: '',
              householdId: 'h',
              sharing: sharing,
              createdAt: time(0),
              updatedAt: time(0),
            );
        await fs.collection('households').doc('h').set({
          'name': 'Flat',
          'createdBy': _me,
          'members': [_me, _member],
          'createdAt': time(0).toIso8601String(),
        });
        for (final uid in [_me, _member]) {
          await profile(uid).set({'uid': uid, 'householdId': 'h'});
        }
        await cloud(_member)
            .doc('tv')
            .set((sub('tv')..ownerUid = _member).toJson());
        _Phone.connect(fs);
        final households = _Households(fs);
        final container = ProviderContainer(
          overrides: [
            currentFirebaseUserProvider.overrideWithValue(FakeUser(_me)),
            currentUserProfileProvider.overrideWith((ref) => profiles.stream),
            householdServiceProvider.overrideWithValue(households),
          ],
        );
        addTearDown(container.dispose);
        container.listen(householdSyncProvider, (_, __) {});
        profiles.add(mine());
        await settle();
        await settle();
        expect(SyncService().partnerSubscriptions.value, hasLength(1));

        _Phone.connect(Offline(fs));
        profiles.add(mine(sharing: (withAll: false, at: time(5))));
        await settle();
        expect(SyncService().partnerSubscriptions.value, hasLength(1));
        expect(households.loaded, 1);
      });

      test('counts for a sub added before signing in', () async {
        await choose(phone, 5, shareAll: false);
        await tablet.subs
            .put('gym', sub('gym', chosenAt: neverChosen)..ownerUid = null);
        await tablet.open(Offline(fs));
        await tablet.close();
        await tablet.open(fs, profileArrives: false);
        expect(tablet.gym.ownerUid, _me);
        expect(tablet.gym.householdVisible, isFalse);
        expect(await isVisible(), isFalse);
      });

      test('counts for a sub from an older backup', () async {
        await choose(phone, 5, shareAll: false, offline: true);
        for (final network in [
          // Still waiting to be sent.
          Profiles(fs, onWrite: {_me: 'unavailable'}),
          fs,
        ]) {
          await phone.open(network);
          await phone.app.addSubscription(sub('gym', chosenAt: time(1)));
          await settle();
          expect(await isVisible(), isFalse);
          expect(phone.gym.householdVisible, isFalse);
          await phone.app.deleteSubscription('gym');
          await settle();
          await phone.close();
        }
      });

      test('says nothing of what someone else splits with me', () async {
        await choose(tablet, 5, shareAll: false);
        final copy = sub('gym')..ownerUid = _member;
        await tablet.subs.put('gym', copy);
        await tablet.open(fs);
        expect((await gymDoc())['sharedWithAll'], isTrue);
      });

      test('leaves alone what was chosen later for a single sub', () async {
        await choose(phone, 5, shareAll: false);
        final shown = sub('gym', chosenAt: time(7));
        await cloud().doc('gym').set(shown.toJson());
        // From a backup restored before signing in.
        await tablet.subs.put('gym', shown..ownerUid = null);
        await tablet.open(fs);
        expect(tablet.gym.householdVisible, isTrue);
        expect(await isVisible(), isTrue);
      });

      test('counts for a sub added where it had not arrived yet', () async {
        await choose(tablet, 1, shareAll: true);
        await choose(phone, 5, shareAll: false);
        await tablet.open(Offline(fs));
        await addGym(tablet, 6);
        expect(tablet.gym.householdVisible, isTrue);
        await tablet.close();
        await tablet.open(fs, profileArrives: false);
        expect(await isVisible(), isFalse);
        expect(tablet.gym.householdVisible, isFalse);
      });

      test('counts for a sub added before it was sent', () async {
        await choose(tablet, 1, shareAll: true);
        await choose(phone, 5, shareAll: false, offline: true);
        await tablet.open(fs);
        await addGym(tablet, 6);
        expect(await isVisible(), isTrue);
        await tablet.close();
        await phone.open(fs);
        expect(await isVisible(), isFalse);
      });

      test('leaves a new sub as the user chose or saw it', () async {
        for (final (chosen, forAll, visible) in [
          (true, false, true),
          (false, true, false),
          // The form said that only they can see it.
          (null, true, false),
        ]) {
          await choose(tablet, 1, shareAll: !forAll);
          await choose(phone, 5, shareAll: forAll);
          await tablet.open(Offline(fs), shareAll: !forAll);
          await addGym(tablet, 6, chosen: chosen);
          await tablet.close();
          await tablet.open(fs);
          expect(await isVisible(), visible, reason: '$chosen $forAll');
          await tablet.app.deleteSubscription('gym');
          await settle();
          await tablet.close();
          await profile().set({'householdId': 'h'});
          phone = await _Phone.create('phone $chosen $forAll');
          tablet = await _Phone.create('tablet $chosen $forAll');
        }
      });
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

    test('also when it arrives later', () async {
      await phone.open(fs, shareAll: false);
      final old = sub('gym', split: true).toJson()
        ..remove('sharedWithAll')
        ..remove('sharingChosenAt');
      await cloud().doc('gym').set(old);
      await settle();
      await settle();
      expect(phone.gym.sharedWithAll, isFalse);
      expect((await gymDoc())['sharedWithAll'], isFalse);
    });

    test('also when the choice arrives later', () async {
      await cloud().doc('gym').set(
            sub('gym', split: true).toJson()
              ..remove('sharedWithAll')
              ..remove('sharingChosenAt'),
          );
      final profile = fs.collection('users').doc(_me);
      await phone.open(fs);
      expect(phone.gym.sharedWithAll, isTrue);
      await profile.update(
        UserProfile.withSharing((withAll: false, at: time(5))),
      );
      await settle();
      await settle();
      expect(phone.gym.sharedWithAll, isFalse);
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
