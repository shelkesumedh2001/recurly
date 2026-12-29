import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/split_proposal.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/services/account_ledger.dart';
import 'package:monthglass/services/database_service.dart';
import 'package:monthglass/services/household_service.dart';
import 'package:monthglass/services/split_service.dart';
import 'package:monthglass/services/sync_queue.dart';
import 'package:monthglass/services/sync_service.dart';
import 'package:monthglass/utils/split_copies.dart';

/// [_real], where uploading fails: always, or only the first time.
// ignore: avoid_implementing_value_types
class _NoUploads implements FirebaseFirestore {
  _NoUploads(this._real);

  final FirebaseFirestore _real;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _real.collection(path);

  @override
  WriteBatch batch() => _real.batch();

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async =>
      throw FirebaseException(plugin: 'firestore', code: 'unavailable');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

/// [_real], where [during] happens while an upload is under way.
class _WhileUploading extends _NoUploads {
  _WhileUploading(super.real, this.during);

  final Future<void> Function() during;

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    final result = await _real.runTransaction(transactionHandler);
    await during();
    return result;
  }
}

/// [_real], where the first [failures] reads of a collection fail.
class _FailFirstReads extends _NoUploads {
  _FailFirstReads(super.real, this.failures);

  int failures;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) {
    if (failures-- > 0) {
      throw FirebaseException(plugin: 'firestore', code: 'unavailable');
    }
    return _real.collection(path);
  }

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) =>
      _real.runTransaction(transactionHandler);
}

class _FailFirstUpload extends _NoUploads {
  _FailFirstUpload(super.real);

  bool _failed = false;

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    if (_failed) return _real.runTransaction(transactionHandler);
    _failed = true;
    throw FirebaseException(plugin: 'firestore', code: 'unavailable');
  }
}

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
    bool visible = true,
    bool splitMadeVisible = false,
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
        householdVisible: visible,
        splitMadeVisible: splitMadeVisible,
      );

  List<Map<String, dynamic>> half(String uid, {bool accepted = true}) => [
        {'uid': uid, 'sharePercent': 50.0, 'accepted': accepted},
      ];

  Future<void> signIn(String uid) async {
    await SyncService().initialize(uid);
    await pumpEventQueue();
  }

  Future<void> signOut() async {
    SyncService().dispose();
    await pumpEventQueue();
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('account_data');
    Hive.init(dir.path);
    DatabaseService.registerAdapters();
    subs = await Hive.openBox<Subscription>('subs');
    queue = await Hive.openBox<dynamic>('queue');
    ledgerBox = await Hive.openBox<dynamic>('ledger');
    DatabaseService().debugSetSubscriptionsBox(subs);
    SyncQueue.debugSetInstance(SyncQueue.withBox(queue));
    AccountLedger().debugSetBox(ledgerBox);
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
      SyncService.debugFirestoreOverride = _FailFirstUpload(fs);
      await signIn(a);
      expect(subs.get('s')!.price, 2);
      await SyncService().forceSync(a);
      expect(subs.get('s')!.price, 2);
      expect((await cloud(a).doc('s').get()).data()!['price'], 2);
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

  test('a late failure does not replace what was queued since', () async {
    SyncService.debugFirestoreOverride = _NoUploads(fs);
    final push = SyncService().pushSubscription(a, sub('s', owner: a));
    await SyncQueue().enqueueDelete(a, 's');
    await push;
    expect(SyncQueue().opsForUser(a).single.op, SyncQueue.opDelete);
  });

  test('a permanent delete that could not be sent yet stays deleted', () async {
    await cloud(a).doc('s').set(sub('s', owner: a).toJson());
    SyncService.debugFirestoreOverride = _NoUploads(fs);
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
    await pumpEventQueue();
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
          sub('mine', owner: a, split: half(b), splitMadeVisible: true).toJson(),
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
    await pumpEventQueue();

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
      await pumpEventQueue();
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
      await cloud(a).doc('gym').set(sub('gym', owner: a, visible: false).toJson());
      final edited = sub(
        'gym',
        owner: a,
        price: 120,
        updatedAt: DateTime(2026, 12, 9),
        split: half(b),
        splitMadeVisible: true,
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
      await SyncService().syncSplits(a, members: {'uid-c'});
      final entries = (await cloud(a).doc('gym').get()).data()!['splitWith'];
      expect((entries as List).single, half('uid-c').single);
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
      SyncService.debugFirestoreOverride = _NoUploads(fs);
      await SyncService().syncSplits(a, members: const {});
      expect(subs.get('gym')!.splitWith, isNotEmpty);
      SyncService.debugFirestoreOverride = fs;
      await SyncService().syncSplits(a, members: const {});
      expect(subs.get('gym')!.splitWith, isNull);
      expect((await cloud(a).doc('gym').get()).data()!['splitWith'], isNull);
    });

    test('choosing to share only splits holds after a decline', () async {
      // The last share was declined while this device was offline.
      await cloud(a).doc('gym').set(sub('gym', owner: a).toJson());
      final chosen = sub(
        'gym',
        owner: a,
        split: half(b, accepted: false),
        splitMadeVisible: true,
        updatedAt: DateTime(2026, 12, 9),
      );
      await subs.put('gym', chosen);
      SyncService.debugFirestoreOverride = _NoUploads(fs);
      await SyncService().pushSubscription(a, chosen, setsVisibility: true);
      // Another change before it is uploaded.
      await SyncService().pushSubscription(a, chosen);
      SyncService.debugFirestoreOverride = fs;
      await SyncService().drainPendingOps(a);
      final doc = (await cloud(a).doc('gym').get()).data()!;
      expect((doc['householdVisible'], doc['splitWith']), (false, null));
      expect(subs.get('gym')!.householdVisible, isFalse);
    });

    test('hiding a sub holds against a later decline', () async {
      // The decline is newer than the choice made offline.
      await cloud(a).doc('gym').set(
            sub('gym', owner: a, updatedAt: DateTime(2026, 12, 10)).toJson(),
          );
      final chosen = sub(
        'gym',
        owner: a,
        split: half(b, accepted: false),
        splitMadeVisible: true,
        updatedAt: DateTime(2026, 12, 9),
      );
      await subs.put('gym', chosen);
      await SyncService().pushSubscription(a, chosen, setsVisibility: true);
      final doc = (await cloud(a).doc('gym').get()).data()!;
      expect((doc['householdVisible'], doc['splitWith']), (false, null));
      expect(
        Subscription.fromJson(doc).updatedAt!.isAfter(DateTime(2026, 12, 10)),
        isTrue,
      );
      expect(subs.get('gym')!.householdVisible, isFalse);
    });

    test('hiding a sub holds once the account replaced the local copy',
        () async {
      final remote = sub('gym', owner: a, updatedAt: DateTime(2026, 12, 10));
      await cloud(a).doc('gym').set(remote.toJson());
      await subs.put('gym', remote);
      await SyncQueue().enqueuePush(a, 'gym', sharedWithAll: false);
      await SyncService().drainPendingOps(a);
      final doc = (await cloud(a).doc('gym').get()).data()!;
      expect(doc['householdVisible'], isFalse);
      expect(
        Subscription.fromJson(doc).updatedAt!.isAfter(DateTime(2026, 12, 10)),
        isTrue,
      );
    });

    test('an old choice to share does not show a sub hidden since', () async {
      final remote = sub('gym', owner: a, updatedAt: DateTime(2026, 12, 10))
        ..householdVisible = false;
      await cloud(a).doc('gym').set(remote.toJson());
      await subs.put('gym', remote);
      await SyncQueue().enqueuePush(a, 'gym', sharedWithAll: true);
      await SyncService().drainPendingOps(a);
      final doc = (await cloud(a).doc('gym').get()).data()!;
      expect(doc['householdVisible'], isFalse);
    });

    test('an offline edit does not show a sub hidden elsewhere', () async {
      await cloud(a).doc('gym').set(
            (sub('gym', owner: a)..householdVisible = false).toJson(),
          );
      final edited =
          sub('gym', owner: a, price: 9, updatedAt: DateTime(2026, 12, 9));
      await subs.put('gym', edited);
      await SyncService().pushSubscription(a, edited);
      final doc = (await cloud(a).doc('gym').get()).data()!;
      expect((doc['price'], doc['householdVisible']), (9, false));
      expect(subs.get('gym')!.householdVisible, isFalse);
    });

    test('the last of two sharing choices counts', () async {
      await cloud(a).doc('gym').set(sub('gym', owner: a).toJson());
      Subscription chosen({required bool visible, required int day}) =>
          sub('gym', owner: a, updatedAt: DateTime(2026, 12, day))
            ..householdVisible = visible;
      SyncService.debugFirestoreOverride = _NoUploads(fs);
      final hide = chosen(visible: false, day: 9);
      final show = chosen(visible: true, day: 10);
      await subs.put('gym', show);
      await Future.wait([
        SyncService().pushSubscription(a, hide, setsVisibility: true),
        SyncService().pushSubscription(a, show, setsVisibility: true),
      ]);
      SyncService.debugFirestoreOverride = fs;
      await SyncService().drainPendingOps(a);
      expect(
        (await cloud(a).doc('gym').get()).data()!['householdVisible'],
        isTrue,
      );
    });

    test('hiding a sub holds when the split partner leaves', () async {
      await cloud(a).doc('gym').set(sub('gym', owner: a, split: half(b)).toJson());
      await signIn(a);
      await subs.put(
        'gym',
        sub(
          'gym',
          owner: a,
          split: half(b),
          splitMadeVisible: true,
          updatedAt: DateTime(2026, 12, 9),
        ),
      );
      await SyncQueue().enqueuePush(a, 'gym', sharedWithAll: false);
      // The third member is still there.
      await SyncService().syncSplits(a, members: const {'uid-c'});
      final doc = (await cloud(a).doc('gym').get()).data()!;
      expect((doc['householdVisible'], doc['splitWith']), (false, null));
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
      SyncService.debugFirestoreOverride = _FailFirstReads(fs, 2);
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
          _WhileUploading(fs, () => subs.put('gym', edited));
      await SyncService().syncSplits(a, members: const {});
      SyncService.debugFirestoreOverride = fs;
      await SyncService().pushSubscription(a, edited);
      final doc = (await cloud(a).doc('gym').get()).data()!;
      expect((doc['price'], doc['splitWith']), (77, null));
      expect(subs.get('gym')!.price, 77);
      expect(subs.get('gym')!.splitWith, isNull);
    });

    test('an edit keeps that only the split made it visible', () async {
      await cloud(a).doc('gym').set(
            sub('gym', owner: a, split: half(b), splitMadeVisible: true)
                .toJson(),
          );
      final edited = sub(
        'gym',
        owner: a,
        price: 120,
        split: half(b),
        updatedAt: DateTime(2026, 12, 9),
      );
      await subs.put('gym', edited);
      await SyncService().pushSubscription(a, edited);
      expect(
        (await cloud(a).doc('gym').get()).data()!['splitMadeVisible'],
        isTrue,
      );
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

    test('a split the owner ended is no longer offered', () async {
      await cloud(a).doc('gym').set(sub('gym', owner: a).toJson());
      await inbox().set(proposal().toJson());
      await expectLater(
        SplitService().acceptSplit(partnerUid: b, proposal: proposal()),
        throwsA(isA<SplitNotAccepted>()),
      );
      await pumpEventQueue();
      expect((await inbox().get()).exists, isFalse);
      expect(subs.isEmpty, isTrue);
    });

    test('a private sub is hidden again when the member declines', () async {
      await signIn(a);
      await subs.put('gym', sub('gym', owner: a, visible: false));
      await SplitService()
          .proposeSplit(ownerUid: a, subId: 'gym', shares: {b: 50});
      expect(subs.get('gym')!.householdVisible, isTrue);

      await SplitService().rejectSplit(partnerUid: b, proposal: proposal());
      await pumpEventQueue(times: 50);
      expect(subs.get('gym')!.householdVisible, isFalse);
      expect(
        (await cloud(a).doc('gym').get()).data()!['householdVisible'],
        isFalse,
      );
    });

    test('a sub that was visible before stays visible', () async {
      await signIn(a);
      await subs.put('gym', sub('gym', owner: a));
      await SplitService()
          .proposeSplit(ownerUid: a, subId: 'gym', shares: {b: 50});
      await SplitService().removeSplit(ownerUid: a, subId: 'gym');
      await pumpEventQueue(times: 50);
      expect(subs.get('gym')!.householdVisible, isTrue);
      expect(subs.get('gym')!.splitWith, isNull);
    });

    test('hiding before joining a household also covers the server', () async {
      await cloud(a).doc('p').set(sub('p', owner: a).toJson());
      await cloud(a).doc('s').set(sub('s', owner: a, split: half(b)).toJson());
      await SyncService().confirmOnlySplitsVisible(a);
      Future<Object?> visible(String id) async =>
          (await cloud(a).doc(id).get()).data()!['householdVisible'];
      expect(await visible('p'), isFalse);
      expect(await visible('s'), isTrue);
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
}
