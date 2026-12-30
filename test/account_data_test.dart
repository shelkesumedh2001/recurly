import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/split_proposal.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/models/user_profile.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/household_providers.dart';
import 'package:monthglass/providers/preferences_providers.dart';
import 'package:monthglass/providers/subscription_providers.dart';
import 'package:monthglass/services/account_ledger.dart';
import 'package:monthglass/services/backup_service.dart';
import 'package:monthglass/services/credit_card_service.dart';
import 'package:monthglass/services/database_service.dart';
import 'package:monthglass/services/household_service.dart';
import 'package:monthglass/services/preferences_service.dart';
import 'package:monthglass/services/split_service.dart';
import 'package:monthglass/services/sync_queue.dart';
import 'package:monthglass/services/sync_service.dart';
import 'package:monthglass/utils/split_copies.dart';

import 'helpers/fakes.dart';

/// Whose data is whose: switching accounts on one device, deletes made on
/// another device, deleting the account, and splits between two people.
void main() {
  const a = 'uid-a';
  const b = 'uid-b';
  late Directory dir;
  late Box<Subscription> subs;
  late Box<dynamic> queue;
  late Box<dynamic> ledgerBox;
  late FakeFirebaseFirestore fs;

  CollectionReference<Map<String, dynamic>> cloud(String uid) =>
      fs.collection('users').doc(uid).collection('subscriptions');

  Subscription sub(
    String id, {
    String? owner,
    double price = 100,
    DateTime? updatedAt,
    List<Map<String, dynamic>>? split,
    bool shared = true,
    DateTime? chosenAt,
  }) =>
      Subscription(
        id: id,
        name: id,
        price: price,
        billingCycle: BillingCycle.monthly,
        firstBillDate: DateTime(2026, 6),
        category: SubscriptionCategory.other,
        createdAt: DateTime(2026),
        updatedAt: updatedAt ?? DateTime(2026, 12),
        ownerUid: owner,
        splitWith: split,
        sharedWithAll: shared,
        sharingChosenAt: chosenAt,
      );

  List<Map<String, dynamic>> half(String uid, {bool accepted = true}) => [
        {'uid': uid, 'sharePercent': 50.0, 'accepted': accepted},
      ];

  Future<void> household(Set<String> members) async {
    await fs.collection('households').doc('h').set({'members': [...members]});
    for (final uid in members) {
      await fs.collection('users').doc(uid).set({'householdId': 'h'});
    }
  }

  Future<void> signIn(String uid) async {
    await SyncService().initialize(uid);
    await settle();
  }

  Future<void> signOut() async {
    SyncService().dispose();
    await settle();
  }

  /// What the screens of the app use, with [uid] signed in.
  SubscriptionNotifier appFor(String uid) {
    final container = ProviderContainer(
      overrides: [
        currentFirebaseUserProvider.overrideWithValue(FakeUser(uid)),
        notificationServiceProvider.overrideWithValue(NoReminders()),
      ],
    );
    addTearDown(container.dispose);
    return container.read(subscriptionProvider.notifier);
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('account_data');
    Hive.init(dir.path);
    DatabaseService.registerAdapters();
    await PreferencesService().initialize();
    subs = await memoryBox<Subscription>('subs');
    queue = await memoryBox<dynamic>('queue');
    ledgerBox = await memoryBox<dynamic>('ledger');
    DatabaseService().debugSetSubscriptionsBox(SlowBox(subs));
    SyncQueue.debugSetInstance(SyncQueue.withBox(SlowBox(queue)));
    AccountLedger().debugSetBox(SlowBox(ledgerBox));
    fs = FakeFirebaseFirestore();
    SyncService.debugFirestoreOverride = fs;
    SplitService.debugFirestoreOverride = fs;
  });

  tearDown(() async {
    await signOut();
    SyncService.debugFirestoreOverride = null;
    SplitService.debugFirestoreOverride = null;
    SyncQueue.debugSetInstance(null);
    AccountLedger().debugSetBox(null);
    await Hive.close();
    await dir.delete(recursive: true);
  });

  group('switching accounts on one device', () {
    test("a partner's half-price copy never replaces the original", () async {
      await cloud(a).doc('gym').set(sub('gym', owner: a, split: half(b)).toJson());
      // B's copy: owned by A, newer than the original.
      await cloud(b).doc('gym').set(
            sub('gym', owner: a, price: 50, updatedAt: DateTime(2026, 12, 9))
                .toJson(),
          );
      await signIn(b);
      expect(subs.get('gym')!.price, 50);
      await signOut();

      await signIn(a);
      expect(subs.get('gym')!.price, 100);
      final original = (await cloud(a).doc('gym').get()).data()!;
      expect(original['price'], 100);
      expect(original['splitWith'], isNotEmpty);
    });

    test('also when the copy was left there by an older version', () async {
      await cloud(a).doc('gym').set(sub('gym', owner: a, split: half(b)).toJson());
      // Nothing notes whose data this is.
      await subs.put(
        'gym',
        sub('gym', owner: a, price: 50, updatedAt: DateTime(2026, 12, 9)),
      );
      await signIn(a);
      expect(subs.get('gym')!.price, 100);
      expect((await cloud(a).doc('gym').get()).data()!['price'], 100);
    });

    test("one account's subs don't end up in the other's cloud", () async {
      await signIn(a);
      await subs.put('mine', sub('mine', owner: a));
      await signOut();
      await signIn(b);
      expect(subs.isEmpty, isTrue);
      expect((await cloud(b).get()).docs, isEmpty);
    });

    test('unsent changes are kept until their account is back', () async {
      await signIn(a);
      await subs.put('offline', sub('offline', owner: a));
      await SyncQueue().enqueuePush(a, 'offline');
      await signOut();
      await signIn(b);
      expect(subs.isEmpty, isTrue);
      await signOut();
      await signIn(a);
      expect((await cloud(a).doc('offline').get()).exists, isTrue);
      expect(subs.get('offline'), isNotNull);
      expect(SyncQueue().isEmpty, isTrue);
    });

    test('a kept change wins over the older version in the cloud', () async {
      await cloud(a).doc('s').set(sub('s', owner: a, price: 1).toJson());
      await signIn(a);
      await signOut();
      await subs.put(
        's',
        sub('s', owner: a, price: 2, updatedAt: DateTime(2026, 12, 8)),
      );
      await SyncQueue().enqueuePush(a, 's');
      await signIn(b);
      expect(subs.isEmpty, isTrue);
      await signOut();

      // The first upload fails: the merge must not lose it either.
      SyncService.debugFirestoreOverride = FailFirstUpload(fs);
      await signIn(a);
      expect(subs.get('s')!.price, 2);
      await SyncService().forceSync(a);
      expect(subs.get('s')!.price, 2);
      expect((await cloud(a).doc('s').get()).data()!['price'], 2);
    });

    test('a change is kept when the app closes before it is uploaded', () async {
      await signIn(a);
      final edited = sub('s', owner: a, updatedAt: DateTime(2026, 12, 9));
      await subs.put('s', edited);
      SyncService.debugFirestoreOverride = Hanging(fs);
      unawaited(SyncService().pushSubscription(a, edited));
      await signOut();

      SyncService.debugFirestoreOverride = fs;
      await signIn(b);
      expect(subs.isEmpty, isTrue);
      await signOut();
      await signIn(a);
      expect((await cloud(a).doc('s').get()).exists, isTrue);
    });

    test('a kept change is not lost to one made after signing in', () async {
      await cloud(a).doc('s').set(sub('s', owner: a).toJson());
      await SyncQueue().enqueuePush(
        a,
        's',
        data: sub(
          's',
          owner: a,
          updatedAt: DateTime(2026, 12, 8),
          shared: false,
          chosenAt: DateTime(2026, 12, 8),
        ).toJson(),
      );
      await subs.put('s', sub('s', owner: a));
      await AccountLedger().setDataOwner(a);
      SyncService.debugFirestoreOverride = Offline(fs);
      await signIn(a);
      final edited =
          subs.get('s')!.copyWith(price: 7, updatedAt: DateTime(2026, 12, 9));
      await subs.put('s', edited);
      await SyncService().pushSubscription(a, edited);
      await signOut();
      SyncService.debugFirestoreOverride = fs;
      await signIn(a);
      final doc = (await cloud(a).doc('s').get()).data()!;
      expect((doc['price'], doc['householdVisible']), (7, false));
    });

    test('a kept change does not hide a newer version that has arrived',
        () async {
      await SyncQueue().enqueuePush(a, 's', data: sub('s', owner: a).toJson());
      await subs.put(
        's',
        sub('s', owner: a, price: 7, updatedAt: DateTime(2026, 12, 9)),
      );
      await AccountLedger().setDataOwner(a);
      SyncService.debugFirestoreOverride = Offline(fs);
      await signIn(a);
      expect(subs.get('s')!.price, 7);
    });

    test("a member's copies stay when the app starts again", () async {
      await cloud(b)
          .doc('gym')
          .set(sub('gym', owner: a, price: 50).toJson());
      await signIn(b);
      await signOut();
      SyncService.debugFirestoreOverride = Offline(fs);
      await signIn(b);
      expect(subs.get('gym')!.price, 50);
    });

    test('what was added without an account goes to the one signing in',
        () async {
      await subs.put('local', sub('local'));
      await signIn(a);
      expect(subs.get('local')!.ownerUid, a);
      expect((await cloud(a).doc('local').get()).exists, isTrue);
    });

    test('both accounts can have a change waiting for the same id', () async {
      await SyncQueue().enqueuePush(a, 'x');
      await SyncQueue().enqueueDelete(b, 'x');
      expect(SyncQueue().opsForUser(a).single.op, SyncQueue.opPush);
      expect(SyncQueue().opsForUser(b).single.op, SyncQueue.opDelete);
    });

    test('changes queued by an older version still upload', () async {
      await subs.put('old', sub('old', owner: a));
      await queue.put('old', {
        'uid': a,
        'op': 'push',
        'queuedAt': DateTime.now().toIso8601String(),
      });
      await SyncService().drainPendingOps(a);
      expect((await cloud(a).doc('old').get()).exists, isTrue);
      expect(SyncQueue().isEmpty, isTrue);
    });
  });

  group('permanently deleted on another device', () {
    test('stays deleted here, new local subs still upload', () async {
      await cloud(a).doc('gone').set(sub('gone', owner: a).toJson());
      await cloud(a).doc('kept').set(sub('kept', owner: a).toJson());
      await signIn(a);
      await signOut();
      await cloud(a).doc('gone').delete();
      await subs.put('new', sub('new', owner: a));

      await signIn(a);
      expect(subs.keys, unorderedEquals(['kept', 'new']));
      expect(
        (await cloud(a).get()).docs.map((d) => d.id),
        unorderedEquals(['kept', 'new']),
      );
    });

    test('also when everything was deleted', () async {
      await cloud(a).doc('one').set(sub('one', owner: a).toJson());
      await signIn(a);
      await signOut();
      await cloud(a).doc('one').delete();
      await signIn(a);
      expect(subs.isEmpty, isTrue);
      expect((await cloud(a).get()).docs, isEmpty);
    });

    test('an old local change does not bring it back', () async {
      await cloud(a).doc('one').set(sub('one', owner: a).toJson());
      await signIn(a);
      await signOut();
      await cloud(a).doc('one').delete();
      await SyncQueue().enqueuePush(a, 'one');
      await signIn(a);
      expect(subs.get('one'), isNull);
      expect((await cloud(a).doc('one').get()).exists, isFalse);
    });
  });

  test('a restored sub outlives its expired deletion in the cloud', () async {
    final now = DateTime.now();
    await cloud(a).doc('s').set(
          (sub('s', owner: a, updatedAt: now.subtract(const Duration(days: 40)))
                ..deletedAt = now.subtract(const Duration(days: 40)))
              .toJson(),
        );
    await cloud(a).doc('old').set(
          (sub('old', owner: a, updatedAt: now.subtract(const Duration(days: 40)))
                ..deletedAt = now.subtract(const Duration(days: 40)))
              .toJson(),
        );
    await subs.put('s', sub('s', owner: a, updatedAt: now));
    await signIn(a);
    await SyncService().forceSync(a);
    expect(subs.keys, ['s']);
    final docs = (await cloud(a).get()).docs;
    expect(docs.single.id, 's');
    expect(docs.single.data()['deletedAt'], isNull);
  });

  test('restoring a sub counts when its document expired meanwhile', () async {
    final deleted = sub('s', owner: a)
        .copyWith(deletedAt: DateTime.now().subtract(const Duration(days: 29)));
    await cloud(a).doc('s').set(deleted.toJson());
    await signIn(a);
    await signOut();
    SyncService.debugFirestoreOverride = Offline(fs);
    await appFor(a).restoreFromRecentlyDeleted('s');
    await settle();
    // Another device removes it for good, as its 30 days are over.
    await cloud(a).doc('s').delete();
    SyncService.debugFirestoreOverride = fs;
    await signIn(a);
    expect(subs.get('s')!.deletedAt, isNull);
    expect((await cloud(a).doc('s').get()).exists, isTrue);
  });

  test('removing its card or category does not bring back an old price',
      () async {
    final stale = sub('s', owner: a)
        .copyWith(cardId: 'amex', customCategoryId: 'pets');
    await subs.put('s', stale);
    await cloud(a).doc('s').set(
          stale
              .copyWith(price: 120, updatedAt: DateTime(2026, 12, 5))
              .toJson(),
        );
    SyncService.debugFirestoreOverride = Offline(fs);
    await CreditCardService().deleteCard('amex');
    await appFor(a).moveToOther('pets');
    expect(subs.get('s')!.cardId, isNull);
    expect(subs.get('s')!.customCategoryId, isNull);
    SyncService.debugFirestoreOverride = fs;
    await signIn(a);
    expect(subs.get('s')!.price, 120);
  });

  test('a split that arrives during an upload stays', () async {
    await household({a, b});
    await cloud(a).doc('s').set(sub('s', owner: a).toJson());
    await signIn(a);
    SyncService.debugFirestoreOverride = WhileUploading(fs, () async {
      if (subs.get('s')!.isSplit) return;
      await cloud(a).doc('s').update({
        'splitWith': half(b),
        'updatedAt': DateTime(2026, 12, 10).toUtc().toIso8601String(),
      });
      await settle();
    });
    final edited =
        sub('s', owner: a, price: 7, updatedAt: DateTime(2026, 12, 9));
    await subs.put('s', edited);
    await SyncService().pushSubscription(a, edited);
    await settle();
    expect(subs.get('s')!.splitWith, hasLength(1));
  });

  test('a change made while it turns out to be deleted elsewhere counts',
      () async {
    await AccountLedger().addSynced(a, ['s']);
    final sent = sub('s', owner: a);
    await subs.put('s', sent);
    SyncService.debugFirestoreOverride = WhileUploading(
      fs,
      () => subs.put(
        's',
        sub('s', owner: a, price: 7, updatedAt: DateTime(2026, 12, 9)),
      ),
    );
    await SyncService().pushSubscription(a, sent);
    expect(subs.get('s')!.price, 7);
  });

  test('syncing by hand uploads what was not queued', () async {
    await cloud(a)
        .doc('s')
        .set(sub('s', owner: a).copyWith(cardId: 'amex').toJson());
    await signIn(a);
    await CreditCardService().deleteCard('amex');
    await SyncService().forceSync(a);
    await settle();
    expect((await cloud(a).doc('s').get()).data()!['cardId'], isNull);
  });

  test('what was in a deleted category is moved in the account, too', () async {
    await cloud(a).doc('s').set(
          sub('s', owner: a)
              .copyWith(customCategoryId: 'pets', isArchived: true)
              .toJson(),
        );
    await signIn(a);
    await appFor(a).moveToOther('pets');
    await settle();
    final doc = (await cloud(a).doc('s').get()).data()!;
    expect(doc['customCategoryId'], isNull);
    expect(doc['price'], 100);
  });

  test('a deleted sub does not come back with a change made elsewhere',
      () async {
    await cloud(a).doc('s').set(sub('s', owner: a).toJson());
    await signIn(a);
    final deleting = appFor(a).deleteSubscription('s');
    await cloud(a).doc('s').set(
          sub('s', owner: a, price: 120, updatedAt: DateTime(2026, 12, 9))
              .toJson(),
        );
    await deleting;
    await settle();
    expect(subs.isEmpty, isTrue);
    expect((await cloud(a).doc('s').get()).exists, isFalse);
  });

  test('a sub that was deleted here before can be deleted elsewhere', () async {
    await signIn(a);
    // Was never uploaded, so nothing tells that the delete is done.
    await SyncService().deleteRemoteSubscription(a, 's');
    await cloud(a).doc('s').set(sub('s', owner: a).toJson());
    await settle();
    expect(subs.get('s'), isNotNull);
    await cloud(a).doc('s').delete();
    await settle();
    expect(subs.isEmpty, isTrue);
  });

  test('a late failure does not replace what was queued since', () async {
    SyncService.debugFirestoreOverride = NoUploads(fs);
    await subs.put('s', sub('s', owner: a));
    final push = SyncService().pushSubscription(a, sub('s', owner: a));
    await SyncQueue().enqueueDelete(a, 's');
    await push;
    expect(SyncQueue().opsForUser(a).single.op, SyncQueue.opDelete);
  });

  test('a permanent delete that could not be sent yet stays deleted', () async {
    await cloud(a).doc('s').set(sub('s', owner: a).toJson());
    SyncService.debugFirestoreOverride = NoUploads(fs);
    await SyncQueue().enqueuePush(a, 'first');
    await subs.put('first', sub('first', owner: a));
    await SyncQueue().enqueueDelete(a, 's');
    await signIn(a);
    expect(subs.get('s'), isNull);
  });

  test('a sub deleted while others upload is not put back', () async {
    for (var i = 0; i < 4; i++) {
      await subs.put('s$i', sub('s$i', owner: a));
    }
    final signingIn = SyncService().initialize(a);
    await subs.delete('s3');
    await signingIn;
    expect(subs.get('s3'), isNull);
  });

  test('a restored sub is not deleted by an old waiting delete', () async {
    await SyncQueue().enqueueDelete(a, 's');
    final restored = sub('s', owner: a);
    await subs.put('s', restored);
    await SyncService().pushSubscription(a, restored);
    await settle();
    expect(SyncQueue().isEmpty, isTrue);
    expect((await cloud(a).doc('s').get()).exists, isTrue);
  });

  test('an older change does not overwrite a newer one', () async {
    await cloud(a).doc('s').set(
          sub('s', owner: a, price: 7, updatedAt: DateTime(2026, 12, 5)).toJson(),
        );
    final old = sub('s', owner: a, price: 3, updatedAt: DateTime(2026, 12, 4));
    await subs.put('s', old);
    await SyncService().pushSubscription(a, old);
    expect((await cloud(a).doc('s').get()).data()!['price'], 7);
    expect(subs.get('s')!.price, 7);
  });

  test('change times are sent in UTC', () {
    final json = sub('s', updatedAt: DateTime(2026, 12, 5, 10)).toJson();
    expect(json['updatedAt'], endsWith('Z'));
    expect(Subscription.fromJson(json).updatedAt, DateTime(2026, 12, 5, 10));
    // Bill dates are calendar days and must not shift.
    expect(json['firstBillDate'], '2026-06-01T00:00:00.000');
  });

  test('a damaged document does not stop the others from syncing', () async {
    await cloud(a).doc('bad').set({'id': 'bad', 'name': 'Bad'});
    await cloud(a).doc('ok').set(sub('ok', owner: a).toJson());
    await signIn(a);
    expect(subs.keys, ['ok']);
    expect((await cloud(a).doc('bad').get()).exists, isTrue);
  });

  test('what only the cloud has is copied here before it is deleted', () async {
    await cloud(a).doc('far').set(sub('far', owner: a).toJson());
    await SyncService().deleteCloudData(a, forGood: true);
    expect(subs.get('far'), isNotNull);
    expect((await cloud(a).get()).docs, isEmpty);
  });

  test('deleting the account keeps an edit that was not uploaded', () async {
    await cloud(a).doc('s').set(sub('s', owner: a, price: 1).toJson());
    await subs.put(
      's',
      sub('s', owner: a, price: 2, updatedAt: DateTime(2026, 12, 8)),
    );
    await SyncService().importCloudData(a);
    // Leaving the household stamps the cloud's version.
    await cloud(a).doc('s').update({
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    });
    await SyncService().deleteCloudData(a, forGood: true);
    expect(subs.get('s')!.price, 2);
  });

  test('an unsent edit outlasts an account deletion that failed', () async {
    await cloud(a).doc('s').set(
          sub('s', owner: a, price: 1, split: half(b)).toJson(),
        );
    final edited = sub(
      's',
      owner: a,
      price: 2,
      split: half(b),
      updatedAt: DateTime(2026, 12, 8),
    );
    await subs.put('s', edited);
    await SyncService().importCloudData(a);
    await HouseholdService.withFirestore(fs).cleanupOwnSplitData(a);
    // Nothing more was deleted; syncing goes on.
    await SyncService().pushSubscription(a, edited);
    final doc = (await cloud(a).doc('s').get()).data()!;
    expect((doc['price'], doc['splitWith']), (2, null));
    expect(subs.get('s')!.price, 2);
  });

  test('a sub deleted while older changes upload stays deleted', () async {
    await cloud(a).doc('s').set(sub('s', owner: a).toJson());
    await SyncQueue().enqueuePush(a, 'first', data: sub('first').toJson());
    await SyncQueue().enqueuePush(
      a,
      's',
      data: sub('s', owner: a, updatedAt: DateTime(2026, 12, 9)).toJson(),
    );
    final draining = SyncService().drainPendingOps(a);
    await SyncService().deleteRemoteSubscription(a, 's');
    await draining;
    expect((await cloud(a).doc('s').get()).exists, isFalse);
  });

  test('deleting the account clears the cloud and keeps the local data',
      () async {
    await cloud(a).doc('mine').set(
          sub('mine', owner: a, split: half(b), shared: false).toJson(),
        );
    await cloud(a).doc('theirs').set(sub('theirs', owner: b).toJson());
    final categories = fs.collection('users').doc(a).collection('categories');
    await categories.doc('c').set({'id': 'c', 'name': 'Pets'});
    final inbox = fs.collection('users').doc(b).collection('split_proposals');
    await inbox.doc('mine').set({'subId': 'mine', 'ownerUid': a});
    await signIn(a);

    final sync = SyncService()..dispose();
    await sync.deleteCloudData(a, forGood: true);
    await sync.releaseLocalData(a);
    await settle();

    expect((await cloud(a).get()).docs, isEmpty);
    expect((await categories.get()).docs, isEmpty);
    expect((await inbox.get()).docs, isEmpty);
    expect(subs.keys, ['mine']);
    expect(subs.get('mine')!.ownerUid, isNull);
    expect(subs.get('mine')!.splitWith, isNull);
    expect(subs.get('mine')!.householdVisible, isFalse);
    expect(AccountLedger().dataOwner, isNull);
  });

  group('splits', () {
    SplitProposal proposal({double total = 100}) => SplitProposal(
          subId: 'gym',
          ownerUid: a,
          partnerUid: b,
          subscriptionName: 'gym',
          totalPrice: total,
          partnerSharePercent: 50,
          createdAt: DateTime(2026, 12),
        );
    DocumentReference<Map<String, dynamic>> inbox() => fs
        .collection('users')
        .doc(b)
        .collection('split_proposals')
        .doc('gym');

    test('accepting marks the owner and gives me my copy', () async {
      await cloud(a)
          .doc('gym')
          .set(sub('gym', owner: a, split: half(b, accepted: false)).toJson());
      await inbox().set(proposal().toJson());
      await SplitService().acceptSplit(partnerUid: b, proposal: proposal());
      final owners = (await cloud(a).doc('gym').get()).data()!;
      expect((owners['splitWith'] as List).single['accepted'], isTrue);
      expect(subs.get('gym')!.price, 50);
      expect((await cloud(b).doc('gym').get()).data()!['price'], 50);
      expect((await inbox().get()).data()!['accepted'], isTrue);
    });

    group('two members answer at the same moment', () {
      const c = 'uid-c';
      Future<List<Object?>> answers() async => [
            for (final e in ((await cloud(a).doc('gym').get())
                    .data()!['splitWith'] as List?) ??
                const <Object?>[])
              (e as Map)['uid'] + (e['accepted'] == true ? ' yes' : ' ?'),
          ];

      setUp(() async {
        await cloud(a).doc('gym').set(
              sub(
                'gym',
                owner: a,
                split: [
                  ...half(c, accepted: false),
                  ...half(b, accepted: false),
                ],
              ).toJson(),
            );
        await inbox().set(proposal().toJson());
      });

      test('both can accept', () async {
        SplitService.debugFirestoreOverride = Outrun(
          fs,
          () => cloud(a).doc('gym').update({
            'splitWith': [...half(c), ...half(b, accepted: false)],
          }),
        );
        await SplitService().acceptSplit(partnerUid: b, proposal: proposal());
        expect(await answers(), ['$c yes', '$b yes']);
        expect((await inbox().get()).data()!['accepted'], isTrue);
        expect((await cloud(b).doc('gym').get()).exists, isTrue);
        expect(subs.get('gym')!.price, 50);
      });

      test('declining counts as well', () async {
        SplitService.debugFirestoreOverride = Outrun(
          fs,
          () => cloud(a).doc('gym').update({
            'splitWith': [...half(c), ...half(b, accepted: false)],
          }),
        );
        await SplitService().rejectSplit(partnerUid: b, proposal: proposal());
        expect(await answers(), ['$c yes']);
        expect((await inbox().get()).exists, isFalse);
      });
    });

    test("accepting doesn't replace an own sub with the same id", () async {
      await cloud(a)
          .doc('gym')
          .set(sub('gym', owner: a, split: half(b, accepted: false)).toJson());
      await cloud(b).doc('gym').set(sub('gym', owner: b, price: 70).toJson());
      await inbox().set(proposal().toJson());
      await expectLater(
        SplitService().acceptSplit(partnerUid: b, proposal: proposal()),
        throwsA(isA<SplitNotAccepted>()),
      );
      expect((await cloud(b).doc('gym').get()).data()!['price'], 70);
      expect((await inbox().get()).exists, isTrue);
    });

    test('nor one that is not uploaded yet', () async {
      await cloud(a)
          .doc('gym')
          .set(sub('gym', owner: a, split: half(b, accepted: false)).toJson());
      await subs.put('gym', sub('gym', owner: b, price: 70));
      await inbox().set(proposal().toJson());
      await expectLater(
        SplitService().acceptSplit(partnerUid: b, proposal: proposal()),
        throwsA(isA<SplitNotAccepted>()),
      );
      expect(subs.get('gym')!.price, 70);
      expect((await cloud(b).doc('gym').get()).exists, isFalse);
    });

    test('an ended offer says so, not to delete an own sub for it', () async {
      await subs.put('gym', sub('gym', owner: b, price: 70));
      await inbox().set(proposal().toJson());
      await expectLater(
        SplitService().acceptSplit(partnerUid: b, proposal: proposal()),
        throwsA(
          isA<SplitNotAccepted>()
              .having((e) => e.message, 'message', contains('no longer')),
        ),
      );
      expect(subs.get('gym')!.price, 70);
    });

    test('a request for a damaged sub can be declined', () async {
      final doc =
          sub('gym', owner: a, split: half(b, accepted: false)).toJson();
      for (final (damaged, left) in [
        ({...doc}..remove('category'), null),
        (
          {
            ...doc,
            'splitWith': [
              {'uid': b, 'accepted': false},
            ],
          },
          null,
        ),
        (
          {
            ...doc,
            'splitWith': [null, ...half(b, accepted: false)],
          },
          [null],
        ),
      ]) {
        await cloud(a).doc('gym').set(damaged);
        await inbox().set(proposal().toJson());
        await SplitService().rejectSplit(partnerUid: b, proposal: proposal());
        expect((await inbox().get()).exists, isFalse);
        expect((await cloud(a).doc('gym').get()).data()!['splitWith'], left);
      }
    });

    test('an answer that keeps being refused leaves the request', () async {
      await cloud(a)
          .doc('gym')
          .set(sub('gym', owner: a, split: half(b, accepted: false)).toJson());
      await inbox().set(proposal().toJson());
      SplitService.debugFirestoreOverride = RefusesWrites(fs);
      await expectLater(
        SplitService().acceptSplit(partnerUid: b, proposal: proposal()),
        throwsA(isA<FirebaseException>()),
      );
      await expectLater(
        SplitService().rejectSplit(partnerUid: b, proposal: proposal()),
        throwsA(isA<FirebaseException>()),
      );
      expect((await inbox().get()).exists, isTrue);
    });

    test('declining does not decline a new offer', () async {
      await cloud(a)
          .doc('gym')
          .set(sub('gym', owner: a, split: half(b, accepted: false)).toJson());
      await inbox()
          .set({...proposal().toJson(), 'partnerSharePercent': 20.0});
      await expectLater(
        SplitService().rejectSplit(partnerUid: b, proposal: proposal()),
        throwsA(isA<SplitNotAccepted>()),
      );
      expect((await inbox().get()).exists, isTrue);
      expect(
        (await cloud(a).doc('gym').get()).data()!['splitWith'],
        hasLength(1),
      );
    });

    test('declining shows a price that has changed first', () async {
      // Version 1.0.8 can leave the owner out.
      await cloud(a).doc('gym').set(
            sub('gym', owner: a, price: 300, split: half(b, accepted: false))
                .toJson()
              ..['ownerUid'] = null,
          );
      await inbox().set(proposal().toJson());
      await expectLater(
        SplitService().rejectSplit(partnerUid: b, proposal: proposal()),
        throwsA(isA<SplitNotAccepted>()),
      );
      final offer = SplitProposal.fromJson((await inbox().get()).data()!);
      expect(offer.totalPrice, 300);
      await SplitService().rejectSplit(partnerUid: b, proposal: offer);
      expect((await inbox().get()).exists, isFalse);
      expect((await cloud(a).doc('gym').get()).data()!['splitWith'], isNull);
    });

    test("an answer keeps the time format of an older owner's app", () async {
      await cloud(a).doc('gym').set({
        ...sub('gym', owner: a, split: half(b, accepted: false)).toJson(),
        'updatedAt': '2026-12-01T10:00:00.000',
      });
      await inbox().set(proposal().toJson());
      await SplitService().acceptSplit(partnerUid: b, proposal: proposal());
      expect(
        (await cloud(a).doc('gym').get()).data()!['updatedAt'],
        '2026-12-01T10:00:00.001',
      );
    });

    test('a price changed since then has to be accepted again', () async {
      await cloud(a).doc('gym').set(
            sub('gym', owner: a, price: 300, split: half(b, accepted: false))
                .toJson(),
          );
      await inbox().set(proposal().toJson());
      await expectLater(
        SplitService().acceptSplit(partnerUid: b, proposal: proposal()),
        throwsA(
          isA<SplitNotAccepted>()
              .having((e) => e.message, 'message', contains(r'$150.00')),
        ),
      );
      await settle();
      expect(subs.isEmpty, isTrue);
      final offer = SplitProposal.fromJson((await inbox().get()).data()!);
      expect((offer.totalPrice, offer.accepted), (300, false));

      await SplitService().acceptSplit(partnerUid: b, proposal: offer);
      expect(subs.get('gym')!.price, 150);
    });

    test('an ended trial has to be accepted again', () async {
      await cloud(a)
          .doc('gym')
          .set(sub('gym', owner: a, split: half(b, accepted: false)).toJson());
      final shown = SplitProposal(
        subId: 'gym',
        ownerUid: a,
        partnerUid: b,
        subscriptionName: 'gym',
        totalPrice: 100,
        afterTrial: true,
        partnerSharePercent: 50,
        createdAt: DateTime(2026, 12),
      );
      await expectLater(
        SplitService().acceptSplit(partnerUid: b, proposal: shown),
        throwsA(isA<SplitNotAccepted>()),
      );
    });

    test('an edit made elsewhere does not bring an ended split back', () async {
      // This device still lists the split that ended in the account.
      await cloud(a).doc('gym').set(sub('gym', owner: a, shared: false).toJson());
      final edited = sub(
        'gym',
        owner: a,
        price: 120,
        updatedAt: DateTime(2026, 12, 9),
        split: half(b),
        shared: false,
      );
      await subs.put('gym', edited);
      await SyncService().pushSubscription(a, edited);
      final doc = (await cloud(a).doc('gym').get()).data()!;
      expect((doc['price'], doc['splitWith']), (120, null));
      expect(doc['householdVisible'], isFalse);
      expect(subs.get('gym')!.splitWith, isNull);
    });

    test('nor does it wipe a split made elsewhere', () async {
      await cloud(a).doc('gym').set(sub('gym', owner: a, split: half(b)).toJson());
      await fs.collection('users').doc(a).set({'householdId': 'h'});
      final edited =
          sub('gym', owner: a, price: 120, updatedAt: DateTime(2026, 12, 9));
      await subs.put('gym', edited);
      await SyncService().pushSubscription(a, edited);
      final doc = (await cloud(a).doc('gym').get()).data()!;
      expect((doc['price'], (doc['splitWith'] as List).length), (120, 1));
      expect(subs.get('gym')!.splitWith, hasLength(1));
    });

    test("an edit to exactly the member's share is an edit", () async {
      await cloud(a).doc('gym').set(sub('gym', owner: a, split: half(b)).toJson());
      await fs.collection('users').doc(a).set({'householdId': 'h'});
      final edited =
          sub('gym', owner: a, price: 50, updatedAt: DateTime(2026, 12, 9));
      await subs.put('gym', edited);
      await SyncService().pushSubscription(a, edited);
      expect((await cloud(a).doc('gym').get()).data()!['price'], 50);
    });

    test('taking a member off keeps what the others did meanwhile', () async {
      // C has accepted, which this device doesn't know yet.
      await cloud(a).doc('gym').set(
            sub('gym', owner: a, split: [...half(b), ...half('uid-c')]).toJson(),
          );
      await signIn(a);
      await subs.put(
        'gym',
        sub(
          'gym',
          owner: a,
          updatedAt: DateTime(2026, 12, 9),
          split: [...half(b), ...half('uid-c', accepted: false)],
        ),
      );
      await household({a, 'uid-c'});
      await SyncService().syncSplits(a, members: {'uid-c'});
      final entries = (await cloud(a).doc('gym').get()).data()!['splitWith'];
      expect((entries as List).single, half('uid-c').single);
    });

    test('someone who joined since the member list was read stays', () async {
      await cloud(a).doc('gym').set(
            sub('gym', owner: a, split: half('uid-c', accepted: false)).toJson(),
          );
      await signIn(a);
      await household({a, 'uid-c'});
      await SyncService().syncSplits(a, members: const {});
      expect(subs.get('gym')!.splitWith, hasLength(1));
      expect(
        (await cloud(a).doc('gym').get()).data()!['splitWith'],
        hasLength(1),
      );
    });

    test('a split made elsewhere with someone who has left is cleared',
        () async {
      await household({a, 'uid-c'});
      await cloud(a).doc('gym').set(sub('gym', owner: a).toJson());
      await signIn(a);
      await SyncService().initializeHouseholdSync(a, 'h');
      await cloud(a).doc('gym').set(
            sub(
              'gym',
              owner: a,
              split: half(b),
              updatedAt: DateTime(2026, 12, 9),
            ).toJson(),
          );
      await settle();
      expect(subs.get('gym')!.splitWith, isNull);
      expect((await cloud(a).doc('gym').get()).data()!['splitWith'], isNull);
    });

    test('leaving the household leaves the splits of the others, too',
        () async {
      await household({a, b});
      await cloud(a).doc('gym').set(sub('gym', owner: a, split: half(b)).toJson());
      await cloud(b).doc('gym').set(sub('gym', owner: a, price: 50).toJson());
      await HouseholdService.withFirestore(fs).leaveHousehold(b);
      expect((await cloud(a).doc('gym').get()).data()!['splitWith'], isNull);
      expect((await cloud(b).doc('gym').get()).exists, isFalse);
      final h = (await fs.collection('households').doc('h').get()).data()!;
      expect(h['members'], [a]);
    });

    group('a household left halfway', () {
      /// The home screen's clean-up, for [uid] with [network].
      Future<void> cleanUp(String uid, [FirebaseFirestore? network]) async {
        final container = ProviderContainer(
          overrides: [
            currentFirebaseUserProvider.overrideWithValue(FakeUser(uid)),
            notificationServiceProvider.overrideWithValue(NoReminders()),
            householdServiceProvider.overrideWithValue(
              HouseholdService.withFirestore(network ?? fs),
            ),
            householdRetryDelayProvider
                .overrideWithValue(const Duration(milliseconds: 20)),
            currentUserProfileProvider.overrideWith(
              (ref) => fs.collection('users').doc(uid).snapshots().map(
                    (doc) => UserProfile.fromJson({'uid': uid, ...doc.data()!}),
                  ),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.listen(householdCleanupProvider, (_, __) {});
        await settle();
      }

      Future<Object?> householdOf(String uid) async =>
          (await fs.collection('users').doc(uid).get()).data()!['householdId'];

      setUp(() async {
        // The household no longer lists A, but A's profile still names it.
        await household({a, b, 'uid-c'});
        await fs.collection('households').doc('h').update({
          'members': [b, 'uid-c'],
        });
        await cloud(a)
            .doc('gym')
            .set(sub('gym', owner: a, split: half(b)).toJson());
      });

      test('is left for good, with its splits', () async {
        await signIn(a);
        await cleanUp(a);
        expect(await householdOf(a), isNull);
        expect(await householdOf(b), 'h');
        expect((await cloud(a).doc('gym').get()).data()!['splitWith'], isNull);
        expect(subs.get('gym')!.splitWith, isNull);
      });

      test('is checked again when there was no connection', () async {
        await signIn(a);
        final network = Profiles(fs, onServerRead: 'unavailable');
        await cleanUp(a, network);
        expect(await householdOf(a), 'h');
        expect(subs.get('gym')!.splitWith, hasLength(1));

        network.onServerRead = null;
        await Future<void>.delayed(const Duration(milliseconds: 60));
        await settle();
        expect(await householdOf(a), isNull);
        expect(subs.get('gym')!.splitWith, isNull);
      });

      test('does not concern the others', () async {
        await cloud(b).doc('pool').set(
              sub('pool', owner: b, split: half('uid-c')).toJson(),
            );
        await signIn(b);
        await cleanUp(b);
        expect(await householdOf(b), 'h');
        expect(subs.get('pool')!.splitWith, hasLength(1));
      });
    });

    test('an outdated copy goes although the split changed long ago', () async {
      await household({a, b});
      // The new share waits to be accepted; the copy has the old one.
      await cloud(a)
          .doc('gym')
          .set(sub('gym', owner: a, split: half(b, accepted: false)).toJson());
      await cloud(b).doc('gym').set(sub('gym', owner: a, price: 25).toJson());
      unawaited(SyncService().initializeHouseholdSync(b, 'h'));
      await signIn(b);
      await settle();
      expect(subs.isEmpty, isTrue);
      expect((await cloud(b).doc('gym').get()).exists, isFalse);
    });

    test("a member's copy that wasn't uploaded yet stays a copy", () async {
      await signIn(b);
      await subs.put('gym', sub('gym', owner: a, price: 50));
      await SyncService().forceSync(b);
      expect(subs.get('gym')!.ownerUid, a);
      expect((await cloud(b).doc('gym').get()).data()!['ownerUid'], a);
    });

    test('the household is read again once there is a connection', () async {
      await household({a, b});
      await cloud(a).doc('gym').set(sub('gym', owner: a).toJson());
      SyncService().splitRetryDelay = const Duration(milliseconds: 20);
      addTearDown(
        () => SyncService().splitRetryDelay = const Duration(seconds: 45),
      );
      SyncService.debugFirestoreOverride = Offline(fs);
      await SyncService().initializeHouseholdSync(b, 'h');
      SyncService.debugFirestoreOverride = fs;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(SyncService().partnerSubscriptions.value, hasLength(1));
    });

    test('a member leaving does not bring back an old price', () async {
      // This device still has the price from before.
      await cloud(a).doc('gym').set(
            sub(
              'gym',
              owner: a,
              price: 120,
              split: half(b),
              updatedAt: DateTime(2026, 12, 5),
            ).toJson(),
          );
      await signIn(a);
      await subs.put('gym', sub('gym', owner: a, split: half(b)));
      await SyncService().syncSplits(a, members: const {});
      final doc = (await cloud(a).doc('gym').get()).data()!;
      expect((doc['price'], doc['splitWith']), (120, null));
      expect(subs.get('gym')!.price, 120);
      expect(subs.get('gym')!.splitWith, isNull);
    });

    test('a member who left offline is taken off at the next try', () async {
      await cloud(a).doc('gym').set(sub('gym', owner: a, split: half(b)).toJson());
      await signIn(a);
      SyncService.debugFirestoreOverride = NoUploads(fs);
      await SyncService().syncSplits(a, members: const {});
      expect(subs.get('gym')!.splitWith, isNotEmpty);
      SyncService.debugFirestoreOverride = fs;
      await SyncService().syncSplits(a, members: const {});
      expect(subs.get('gym')!.splitWith, isNull);
      expect((await cloud(a).doc('gym').get()).data()!['splitWith'], isNull);
    });

    test('splits of a disbanded household go once it can be confirmed',
        () async {
      await cloud(a).doc('gym').set(sub('gym', owner: a, split: half(b)).toJson());
      await signIn(a);
      await subs.put('gym', sub('gym', owner: a, split: half(b)));
      SyncService().splitRetryDelay = const Duration(milliseconds: 20);
      addTearDown(
        () => SyncService().splitRetryDelay = const Duration(seconds: 45),
      );
      // Offline for the first try and for the retry after it.
      SyncService.debugFirestoreOverride = FailFirstReads(fs, 2);
      await SyncService().syncSplitsIfNotInHousehold(a);
      expect(subs.get('gym')!.splitWith, isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(subs.get('gym')!.splitWith, isNull);
    });

    test('a price saved while a former member is taken off wins', () async {
      await cloud(a).doc('gym').set(sub('gym', owner: a, split: half(b)).toJson());
      await signIn(a);
      await subs.put('gym', sub('gym', owner: a, split: half(b)));
      final edited = sub(
        'gym',
        owner: a,
        price: 77,
        split: half(b),
        updatedAt: DateTime.now(),
      );
      SyncService.debugFirestoreOverride =
          WhileUploading(fs, () => subs.put('gym', edited));
      await SyncService().syncSplits(a, members: const {});
      SyncService.debugFirestoreOverride = fs;
      await SyncService().pushSubscription(a, edited);
      final doc = (await cloud(a).doc('gym').get()).data()!;
      expect((doc['price'], doc['splitWith']), (77, null));
      expect(subs.get('gym')!.price, 77);
      expect(subs.get('gym')!.splitWith, isNull);
    });

    test('ending a split removes the copy and proposal with it', () async {
      await cloud(a).doc('gym').set(sub('gym', owner: a, split: half(b)).toJson());
      await subs.put('gym', sub('gym', owner: a, split: half(b)));
      await cloud(b).doc('gym').set(sub('gym', owner: a, price: 50).toJson());
      await inbox().set(proposal().toJson());
      await SplitService().removeSplit(ownerUid: a, subId: 'gym');
      expect((await cloud(b).doc('gym').get()).exists, isFalse);
      expect((await inbox().get()).exists, isFalse);
      expect(subs.get('gym')!.splitWith, isNull);
    });

    test('leaving all splits tells the owners', () async {
      await cloud(a).doc('gym').set(
            sub('gym', owner: a, split: [...half(b), ...half('uid-c')]).toJson(),
          );
      await cloud(b).doc('gym').set(sub('gym', owner: a, price: 50).toJson());
      await cloud(b).doc('mine').set(sub('mine', owner: b).toJson());
      await SplitService().leaveAllSplits(b);
      final entries = (await cloud(a).doc('gym').get()).data()!['splitWith'];
      expect((entries as List).single['uid'], 'uid-c');
    });

    test('one that is refused does not keep the others from being left',
        () async {
      for (final id in ['gym', 'tv']) {
        await cloud(a).doc(id).set(sub(id, owner: a, split: half(b)).toJson());
        await cloud(b).doc(id).set(sub(id, owner: a, price: 50).toJson());
      }
      SplitService.debugFirestoreOverride = RefusesWrites(fs, times: 5);
      await expectLater(
        SplitService().leaveAllSplits(b),
        throwsA(isA<FirebaseException>()),
      );
      final left = [
        for (final id in ['gym', 'tv'])
          if ((await cloud(a).doc(id).get()).data()!['splitWith'] == null) id,
      ];
      expect(left, hasLength(1));
    });

    test('a deleted sub does not go on waiting to be accepted', () async {
      await cloud(a).doc('gym').set(
            sub('gym', owner: a, split: half(b, accepted: false))
                .copyWith(deletedAt: DateTime(2026, 12, 2))
                .toJson(),
          );
      await inbox().set(proposal().toJson());
      await expectLater(
        SplitService().acceptSplit(partnerUid: b, proposal: proposal()),
        throwsA(isA<SplitNotAccepted>()),
      );
      // It may be restored.
      expect((await cloud(a).doc('gym').get()).data()!['splitWith'], isNull);
      expect((await inbox().get()).exists, isFalse);
    });

    test('accepting does not undo a price that is still to be uploaded',
        () async {
      await cloud(a)
          .doc('gym')
          .set(sub('gym', owner: a, split: half(b, accepted: false)).toJson());
      final edited = sub(
        'gym',
        owner: a,
        price: 120,
        split: half(b, accepted: false),
        updatedAt: DateTime(2026, 12, 9),
      );
      await inbox().set(proposal().toJson());
      await SplitService().acceptSplit(partnerUid: b, proposal: proposal());
      await subs.put('gym', edited);
      await SyncService().pushSubscription(a, edited);
      final doc = (await cloud(a).doc('gym').get()).data()!;
      expect(doc['price'], 120);
      expect((doc['splitWith'] as List).single['accepted'], isTrue);
      expect(subs.get('gym')!.splitWith!.single['accepted'], isTrue);
    });

    test('a split the owner ended is no longer offered', () async {
      await cloud(a).doc('gym').set(sub('gym', owner: a).toJson());
      await inbox().set(proposal().toJson());
      await expectLater(
        SplitService().acceptSplit(partnerUid: b, proposal: proposal()),
        throwsA(isA<SplitNotAccepted>()),
      );
      await settle();
      expect((await inbox().get()).exists, isFalse);
      expect(subs.isEmpty, isTrue);
    });

    test('a restored backup does not revive a split that ended', () {
      final plan = planRestore(
        [sub('gym', owner: a, split: half(b))],
        backupOwner: a,
        myUid: a,
        existing: (_) => sub('gym', owner: a),
      );
      expect(plan.write.single.splitWith, isNull);
    });

    test('nor when the sub itself is gone from the account', () async {
      await signIn(a);
      await signOut();
      await subs.put('gym', sub('gym', owner: a, split: half(b)));
      await signIn(a);
      expect(subs.get('gym')!.splitWith, isNull);
      expect((await cloud(a).doc('gym').get()).data()!['splitWith'], isNull);
    });
  });

  String backup() => jsonEncode({
        'app': 'recurly',
        'formatVersion': 1,
        'ownerUid': a,
        'subscriptions': [sub('gym', owner: a).toJson()],
      });

  group('a backup restored while signed out', () {
    test('goes to the account the data here belongs to', () async {
      await signIn(b);
      await signOut();
      // Restored on another phone meanwhile, with that account signed in.
      await cloud(b).doc('gym').set(sub('gym', owner: b).toJson());
      await BackupService().restoreFromJsonString(backup());
      expect(subs.get('gym')!.ownerUid, b);
      await signIn(b);
      await SyncService().syncSplits(b, members: const {});
      await settle();
      expect(subs.get('gym'), isNotNull);
      expect((await cloud(b).doc('gym').get()).exists, isTrue);
    });

    test('goes to whoever signs in when no account was used here', () async {
      await BackupService().restoreFromJsonString(backup());
      await signIn(b);
      expect(subs.get('gym')!.ownerUid, b);
      expect((await cloud(b).doc('gym').get()).exists, isTrue);
    });
  });

  test('a restored backup is kept when another account signs in first',
      () async {
    await signIn(a);
    await signOut();
    await BackupService().restoreFromJsonString(backup());
    await signIn(b);
    expect(subs.isEmpty, isTrue);
    await signOut();
    await signIn(a);
    expect(subs.get('gym'), isNotNull);
    expect((await cloud(a).doc('gym').get()).exists, isTrue);
  });

  test("a restored backup of the owner doesn't replace the member's copy",
      () async {
    await cloud(b).doc('gym').set(sub('gym', owner: a, price: 25).toJson());
    await BackupService().restoreFromJsonString(backup());
    await signIn(b);
    expect((subs.get('gym')!.ownerUid, subs.get('gym')!.price), (a, 25));
    expect((await cloud(b).doc('gym').get()).data()!['price'], 25);
  });

  test("another account's sub never replaces the user's own", () async {
    await signIn(b);
    await cloud(b).doc('gym').set(sub('gym', owner: b).toJson());
    await subs.put(
      'gym',
      sub('gym', owner: a, price: 50, updatedAt: DateTime(2026, 12, 9)),
    );
    await SyncService().pushSubscription(b, subs.get('gym')!);
    await settle();
    expect(subs.get('gym')!.ownerUid, b);
    expect((await cloud(b).doc('gym').get()).data()!['price'], 100);
  });

  group('a version left here before 1.1.0', () {
    setUp(() => cloud(a).doc('gym').set(sub('gym', owner: a).toJson()));

    test('that is a copy does not count, even when the split has ended',
        () async {
      await subs.put(
        'gym',
        sub('gym', owner: a, price: 50, updatedAt: DateTime(2026, 12, 9)),
      );
      await signIn(a);
      expect(subs.get('gym')!.price, 100);
      expect((await cloud(a).doc('gym').get()).data()!['price'], 100);
    });

    test("with a price the user lowered is the user's own", () async {
      await subs.put(
        'gym',
        sub('gym', owner: a, price: 50, updatedAt: DateTime(2026, 12, 9))
            .copyWith(
          priceHistory: [
            {'price': 100.0, 'currency': 'USD', 'date': '2026-12-09'},
          ],
        ),
      );
      await signIn(a);
      expect((await cloud(a).doc('gym').get()).data()!['price'], 50);
    });
  });

  test("an outdated copy with a later time doesn't replace the account's",
      () async {
    await household({a, b});
    await cloud(b).doc('gym').set(sub('gym', owner: a, price: 60).toJson());
    await signIn(b);
    await signOut();
    // Made while the clock was a day ahead.
    await subs.put(
      'gym',
      sub('gym', owner: a, price: 50, updatedAt: DateTime(2026, 12, 9)),
    );
    await signIn(b);
    expect(subs.get('gym')!.price, 60);
    expect((await cloud(b).doc('gym').get()).data()!['price'], 60);
  });

  test('a sub deleted elsewhere is not put back by a change to all', () async {
    for (final id in ['gym', 'tv']) {
      await cloud(a).doc(id).set(sub(id, owner: a).toJson());
    }
    await signIn(a);
    final app = appFor(a);
    var deleted = false;
    SyncService.debugFirestoreOverride = WhileUploading(fs, () async {
      if (deleted) return;
      deleted = true;
      await cloud(a).doc('tv').delete();
      await settle();
    });
    await app.applyHouseholdVisibility(shareAll: false);
    await settle();
    expect(subs.get('tv'), isNull);
    expect((await cloud(a).doc('tv').get()).exists, isFalse);
    expect(subs.get('gym'), isNotNull);
  });

  test('a sub restored offline outlasts its removal from the account',
      () async {
    await cloud(a).doc('gym').set(
          sub('gym', owner: a)
              .copyWith(deletedAt: DateTime.now())
              .toJson(),
        );
    await signIn(a);
    final app = appFor(a);
    SyncService.debugFirestoreOverride = NoUploads(fs);
    await app.restoreFromRecentlyDeleted('gym');
    await settle();
    await cloud(a).doc('gym').delete();
    await settle();
    SyncService.debugFirestoreOverride = fs;
    await SyncService().drainPendingOps(a);
    await settle();
    expect(subs.get('gym')!.deletedAt, isNull);
    expect((await cloud(a).doc('gym').get()).exists, isTrue);
  });

  test('what is queued during a replay of the queue is sent, too', () async {
    for (final id in ['gym', 'tv']) {
      await cloud(a).doc(id).set(sub(id, owner: a).toJson());
    }
    await signIn(a);
    await SyncQueue().enqueuePush(a, 'gym');
    var queued = false;
    SyncService.debugFirestoreOverride = WhileUploading(fs, () async {
      if (queued) return;
      queued = true;
      await subs.put(
        'tv',
        sub('tv', owner: a, price: 120, updatedAt: DateTime(2026, 12, 9)),
      );
      await SyncQueue().enqueuePush(a, 'tv');
      await SyncService().drainPendingOps(a);
    });
    await SyncService().drainPendingOps(a);
    expect(SyncQueue().isEmpty, isTrue);
    expect((await cloud(a).doc('tv').get()).data()!['price'], 120);
  });

  test('prices set at the same moment end up the same everywhere', () async {
    final moment = DateTime(2026, 12, 9);
    await cloud(a)
        .doc('gym')
        .set(sub('gym', owner: a, price: 110, updatedAt: moment).toJson());
    await signIn(a);
    await signOut();
    await subs.put('gym', sub('gym', owner: a, price: 120, updatedAt: moment));
    await signIn(a);
    expect(subs.get('gym')!.price, 110);
  });

  test('an edit does not outlast a permanent delete made elsewhere', () async {
    await cloud(a).doc('gym').set(sub('gym', owner: a).toJson());
    await signIn(a);
    // As on the first start after updating from a version without a ledger.
    await AccountLedger().forgetSynced(a);
    SyncService.debugFirestoreOverride = NoUploads(fs);
    await appFor(a).updateSubscription(subs.get('gym')!.copyWith(price: 120));
    await cloud(a).doc('gym').delete();
    await settle();
    expect(subs.get('gym'), isNull);
  });

  test('a sub is restored even if it is removed at that very moment',
      () async {
    await cloud(a).doc('gym').set(
          sub('gym', owner: a).copyWith(deletedAt: DateTime.now()).toJson(),
        );
    await signIn(a);
    final restored = appFor(a).restoreFromRecentlyDeleted('gym');
    await cloud(a).doc('gym').delete();
    await restored;
    await settle();
    expect(subs.get('gym')!.deletedAt, isNull);
    expect((await cloud(a).doc('gym').get()).exists, isTrue);
  });

  test('a copy made again during a sync stays', () async {
    await household({a, b});
    await cloud(b).doc('book').set(sub('book', owner: b).toJson());
    await cloud(b).doc('gym').set(sub('gym', owner: a, price: 50).toJson());
    await signIn(b);
    await signOut();
    await subs.put(
      'book',
      sub('book', owner: b, price: 9, updatedAt: DateTime(2026, 12, 8)),
    );
    // While the book uploads, after everything was read.
    SyncService.debugFirestoreOverride = WhileUploading(
      fs,
      () => subs.put('gym', sub('gym', owner: a, price: 60)),
    );
    await SyncService().initialize(b);
    expect(subs.get('gym')!.price, 60);
  });
}
