import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/split_proposal.dart';
import '../models/subscription.dart';
import '../utils/atomically.dart';
import '../utils/split_copies.dart';
import '../utils/subscription_merge.dart';
import '../utils/sync_time.dart';
import 'account_ledger.dart';
import 'database_service.dart';
import 'sync_service.dart';

/// Why a proposal couldn't be accepted; [toString] is shown to the user.
class SplitNotAccepted implements Exception {
  const SplitNotAccepted(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Service for managing per-subscription splitting
class SplitService {
  factory SplitService() => _instance;
  SplitService._internal();
  static final SplitService _instance = SplitService._internal();

  /// Injectable for tests (fake_cloud_firestore).
  @visibleForTesting
  static FirebaseFirestore? debugFirestoreOverride;
  FirebaseFirestore get _firestore =>
      debugFirestoreOverride ?? FirebaseFirestore.instance;
  final DatabaseService _db = DatabaseService();

  /// Every remote op is capped so a flaky connection surfaces as an error
  /// instead of a spinner that hangs forever (same policy as SyncService).
  static const Duration _opTimeout = Duration(seconds: 10);

  Future<T> _timed<T>(Future<T> future) => future.timeout(_opTimeout);

  /// The proposal sent to the partner for [sub]. A running trial is split
  /// at what it will charge, not its $0 trial price; once the trial has
  /// ended the two are the same.
  static SplitProposal buildProposal(
    Subscription sub, {
    required String ownerUid,
    required String partnerUid,
    required double sharePercent,
    required DateTime now,
  }) =>
      SplitProposal(
        subId: sub.id,
        ownerUid: ownerUid,
        partnerUid: partnerUid,
        subscriptionName: sub.name,
        totalPrice: sub.chargePerRenewal,
        afterTrial: sub.isFreeTrial && !sub.isTrialExpiredAt(now),
        partnerSharePercent: sharePercent,
        currency: sub.currency,
        createdAt: now,
      );

  /// Propose (or change) how [subId] is split: [shares] maps each member
  /// to their share in percent; the owner pays the rest.
  ///
  /// Members whose share is unchanged and already accepted keep their
  /// acceptance; everyone else gets a fresh proposal. Members dropped from
  /// the split lose their proposal and copy. A split sub is always visible
  /// to the household — members must be able to read it to follow it.
  Future<void> proposeSplit({
    required String ownerUid,
    required String subId,
    required Map<String, double> shares,
  }) async {
    final local = _db.getSubscriptionById(subId);
    if (local == null) throw Exception('Subscription not found');
    final wasSynced = AccountLedger().syncedIds(ownerUid).contains(subId);
    final users = _firestore.collection('users');
    final ref = users.doc(ownerUid).collection('subscriptions').doc(subId);

    // The sub and the proposals together: a proposal is useless while the
    // member can't read the sub, and a sub shouldn't become visible without
    // one. Fails offline instead of being sent, out of date, later.
    final updated =
        await _splitTransaction<Subscription>(ownerUid, (tx, canReach) async {
      final data = (await tx.get(ref)).data();
      if (data == null && wasSynced) {
        throw Exception('It was deleted on another device');
      }
      final merged = data == null
          ? null
          : mergeVersions(
              uid: ownerUid,
              local: local,
              remote: Subscription.fromJson(data),
            );
      final plan =
          planSplitChange((merged?.sub ?? local).splitWith, shares);
      final updated = (merged?.upload ?? local)
          .copyWith(ownerUid: ownerUid, splitWith: plan.entries);
      tx.set(ref, updated.toJson(), SetOptions(merge: true));
      for (final partnerUid in plan.propose) {
        tx.set(
          users.doc(partnerUid).collection('split_proposals').doc(subId),
          buildProposal(
            updated,
            ownerUid: ownerUid,
            partnerUid: partnerUid,
            sharePercent: shares[partnerUid]!,
            now: DateTime.now(),
          ).toJson(),
        );
      }
      for (final partnerUid in plan.removed.where(canReach)) {
        _dropMember(tx, partnerUid, subId);
      }
      return updated;
    });

    await SyncService().takeOver(ownerUid, updated, since: local);
    await AccountLedger().addSynced(ownerUid, [subId]);
  }

  /// Run [change], which also deletes the copies and proposals of the members
  /// taken off the split, if `canReach` them. Only household members may be
  /// reached that way: if that is refused, once more with only those the
  /// household lists. The device of someone who left drops both itself.
  Future<T> _splitTransaction<T>(
    String ownerUid,
    Future<T> Function(Transaction tx, bool Function(String uid) canReach)
        change,
  ) async {
    try {
      return await _timed(
        _firestore.runTransaction((tx) => change(tx, (_) => true)),
      );
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      final members = await _householdMembers(ownerUid);
      return _timed(
        _firestore.runTransaction((tx) => change(tx, members.contains)),
      );
    }
  }

  Future<Set<String>> _householdMembers(String uid) async {
    const server = GetOptions(source: Source.server);
    final me =
        await _timed(_firestore.collection('users').doc(uid).get(server));
    final id = me.data()?['householdId'] as String?;
    if (id == null) return const {};
    final household =
        await _timed(_firestore.collection('households').doc(id).get(server));
    return ((household.data()?['members'] as List<dynamic>?) ?? const [])
        .cast<String>()
        .toSet();
  }

  void _dropMember(Transaction tx, String partnerUid, String subId) {
    final user = _firestore.collection('users').doc(partnerUid);
    tx
      ..delete(user.collection('subscriptions').doc(subId))
      ..delete(user.collection('split_proposals').doc(subId));
  }

  /// Change this member's entry in the owner's list. Others may do the same
  /// right now, and the list is written as a whole.
  Future<T> _answer<T>(TransactionHandler<T> change) =>
      atomically(_firestore, change, limit: _opTimeout);

  /// Accept a split proposal, at the terms the member was shown.
  ///
  /// Everything is written together or not at all. Throws [SplitNotAccepted]
  /// when the owner ended the split, or changed the price or the share since:
  /// the proposal then shows the new terms, to be accepted again.
  Future<void> acceptSplit({
    required String partnerUid,
    required SplitProposal proposal,
  }) async {
    final me = _firestore.collection('users').doc(partnerUid);
    final proposalRef = me.collection('split_proposals').doc(proposal.subId);
    final copyRef = me.collection('subscriptions').doc(proposal.subId);
    final ownerSubRef = _firestore
        .collection('users')
        .doc(proposal.ownerUid)
        .collection('subscriptions')
        .doc(proposal.subId);

    bool isOwn(String? ownerUid) => ownerUid == null || ownerUid == partnerUid;
    // From a backup of the owner that was restored into this account.
    final haveOwn = SplitNotAccepted(
      'You have your own ${proposal.subscriptionName} from a restored backup. '
      'Delete it permanently, then accept.',
    );

    const ended = SplitNotAccepted('This split is no longer offered.');
    final ({Subscription? copy, SplitProposal? changed}) result;
    try {
      result = await _answer((tx) async {
        final data = (await tx.get(ownerSubRef)).data();
        final sub = data == null ? null : Subscription.fromJson(data);
        final entries = sub?.splitWith ?? const <Map<String, dynamic>>[];
        final mine = entries.where((e) => e['uid'] == partnerUid).firstOrNull;
        if (sub == null || sub.deletedAt != null || mine == null) {
          // The owner can restore a deleted one; it must not wait for me then.
          if (data != null) _takeOff(tx, ownerSubRef, data, partnerUid);
          tx.delete(proposalRef);
          return (copy: null, changed: null);
        }

        final current = buildProposal(
          sub,
          ownerUid: proposal.ownerUid,
          partnerUid: partnerUid,
          sharePercent: (mine['sharePercent'] as num).toDouble(),
          now: DateTime.now(),
        );
        if (!current.sameTermsAs(proposal)) {
          tx.set(proposalRef, current.toJson());
          return (copy: null, changed: current);
        }

        final splitWith = [
          for (final e in entries)
            if (e['uid'] == partnerUid) {...e, 'accepted': true} else e,
        ];
        final here = (await tx.get(copyRef)).data();
        // Or only on this device, not uploaded yet.
        final local = _db.getSubscriptionById(proposal.subId);
        if ((here != null && isOwn(here['ownerUid'] as String?)) ||
            (local != null && isOwn(local.ownerUid))) {
          throw haveOwn;
        }

        // My copy of the owner's sub at my share: the same derivation the
        // household listener uses to keep it in sync (split_copies.dart).
        final copy = partnerCopyFor(
          sub.copyWith(splitWith: splitWith),
          ownerUid: proposal.ownerUid,
          myUid: partnerUid,
        )!;
        tx
          // updatedAt so the owner's listener picks up the change.
          ..update(ownerSubRef, {
            'splitWith': splitWith,
            'updatedAt': justAfterInDoc(data!),
          })
          ..set(proposalRef, {'accepted': true}, SetOptions(merge: true))
          ..set(copyRef, copy.toJson());
        return (copy: copy, changed: null);
      });
    } on FirebaseException catch (e) {
      // The owner's sub is gone, or not shared with me any more.
      if (e.code != 'permission-denied' || e is WriteRefused) rethrow;
      await _timed(proposalRef.delete());
      throw ended;
    }

    if (result.changed case final now?) {
      throw SplitNotAccepted(
        '${now.subscriptionName} changed: your share is now '
        '${now.formatAmount(now.partnerShareAmount)}. '
        'Check it and accept again.',
      );
    }
    final copy = result.copy;
    if (copy == null) throw ended;

    // Local copy so it shows up right away.
    await _db.addSubscription(copy);
    await AccountLedger().addSynced(partnerUid, [copy.id]);
  }

  /// Reject a split proposal. Throws [SplitNotAccepted] when the owner offers
  /// other terms by now: those are to be answered on their own.
  Future<void> rejectSplit({
    required String partnerUid,
    required SplitProposal proposal,
  }) async {
    await _leaveSplit(
      partnerUid,
      ownerUid: proposal.ownerUid,
      subId: proposal.subId,
      shown: proposal,
    );
  }

  /// Decline every split others offer [uid], and leave those accepted. One that
  /// keeps being refused doesn't stop the rest, and is reported at the end.
  Future<void> leaveAllSplits(String uid) async {
    const server = GetOptions(source: Source.server);
    final me = _firestore.collection('users').doc(uid);
    final docs = [
      ...(await _timed(me.collection('split_proposals').get(server))).docs,
      ...(await _timed(me.collection('subscriptions').get(server))).docs,
    ];
    final ownerOf = {
      for (final doc in docs)
        if (doc.data()['ownerUid'] case final String owner when owner != uid)
          doc.id: owner,
    };
    WriteRefused? refused;
    for (final MapEntry(key: subId, value: owner) in ownerOf.entries) {
      try {
        await _leaveSplit(uid, ownerUid: owner, subId: subId);
      } on WriteRefused catch (e) {
        refused = e;
      }
    }
    if (refused != null) throw refused;
  }

  /// Take [partnerUid] off the owner's split, and drop the proposal; only if
  /// the owner still offers what is in [shown], when given. Otherwise the
  /// proposal then shows the new terms.
  Future<void> _leaveSplit(
    String partnerUid, {
    required String ownerUid,
    required String subId,
    SplitProposal? shown,
  }) async {
    final users = _firestore.collection('users');
    final proposalRef =
        users.doc(partnerUid).collection('split_proposals').doc(subId);
    final ownerSubRef =
        users.doc(ownerUid).collection('subscriptions').doc(subId);

    final bool changed;
    try {
      changed = await _answer((tx) async {
        final offered =
            shown == null ? null : (await tx.get(proposalRef)).data();
        if (offered != null &&
            !SplitProposal.fromJson(offered).sameTermsAs(shown!)) {
          return true;
        }
        final data = (await tx.get(ownerSubRef)).data();
        final current =
            offered == null || data == null
                ? null
                : _offerIn(data, ownerUid: ownerUid, uid: partnerUid);
        if (current != null && !current.sameTermsAs(shown!)) {
          tx.set(proposalRef, current.toJson());
          return true;
        }
        if (data != null) _takeOff(tx, ownerSubRef, data, partnerUid);
        tx.delete(proposalRef);
        return false;
      });
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied' || e is WriteRefused) rethrow;
      // The owner deleted the sub or stopped sharing it: nothing to leave.
      await _timed(proposalRef.delete());
      return;
    }
    if (changed) {
      throw SplitNotAccepted(
        '${shown!.subscriptionName} changed. Check the new terms first.',
      );
    }
  }

  /// What [ownerUid]'s document [data] offers [uid], if anything. One that is
  /// damaged offers nothing.
  SplitProposal? _offerIn(
    Map<String, dynamic> data, {
    required String ownerUid,
    required String uid,
  }) {
    final Subscription sub;
    try {
      sub = Subscription.fromJson(data);
    } catch (e) {
      debugPrint('Split offer not readable: $e');
      return null;
    }
    final entry = sub.splitWith?.where((e) => e['uid'] == uid).firstOrNull;
    final share = entry?['sharePercent'];
    if (sub.deletedAt != null || share is! num || !share.isFinite) return null;
    return buildProposal(
      sub,
      ownerUid: ownerUid,
      partnerUid: uid,
      sharePercent: share.toDouble(),
      now: DateTime.now(),
    );
  }

  /// Take [uid] off the split in [data], the owner's document at [ref].
  void _takeOff(
    Transaction tx,
    DocumentReference<Map<String, dynamic>> ref,
    Map<String, dynamic> data,
    String uid,
  ) {
    final entries = data['splitWith'];
    final before = entries is List ? entries : const <dynamic>[];
    final after = [
      for (final e in before)
        if (e is! Map || e['uid'] != uid) e,
    ];
    if (after.length == before.length) return;
    tx.update(ref, {
      'splitWith': after.isEmpty ? FieldValue.delete() : after,
      // For the owner's other versions of it to be older.
      'updatedAt': justAfterInDoc(data),
    });
  }

  /// Stop splitting [subId] with everyone.
  Future<void> removeSplit({
    required String ownerUid,
    required String subId,
  }) async {
    final ownerSubRef = _firestore
        .collection('users')
        .doc(ownerUid)
        .collection('subscriptions')
        .doc(subId);
    final local = _db.getSubscriptionById(subId);
    final members = <String>{
      for (final e in local?.splitWith ?? const <Map<String, dynamic>>[])
        if (e['uid'] is String) e['uid'] as String,
    };

    await _splitTransaction<void>(ownerUid, (tx, canReach) async {
      final data = (await tx.get(ownerSubRef)).data();
      for (final e in (data?['splitWith'] as List<dynamic>?) ?? const []) {
        if ((e as Map)['uid'] case final String uid) members.add(uid);
      }
      for (final uid in members.where(canReach)) {
        _dropMember(tx, uid, subId);
      }
      if (data != null) tx.update(ownerSubRef, withoutSplit(data));
    });

    // The rest of the account's version arrives through the listener.
    final current = _db.getSubscriptionById(subId);
    if (current != null && sameSplit(current.splitWith, local?.splitWith)) {
      await _db.updateSubscription(current.copyWith(clearSplitWith: true));
    }
  }

  /// Listen to incoming split proposals for a user
  Stream<List<SplitProposal>> listenToSplitProposals(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('split_proposals')
        .where('accepted', isEqualTo: false)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        return SplitProposal.fromJson(doc.data());
      }).toList();
    });
  }

  /// Get all pending split proposals
  Future<List<SplitProposal>> getPendingProposals(String uid) async {
    final snapshot = await _timed(_firestore
        .collection('users')
        .doc(uid)
        .collection('split_proposals')
        .where('accepted', isEqualTo: false)
        .get(),);

    return snapshot.docs.map((doc) {
      return SplitProposal.fromJson(doc.data());
    }).toList();
  }
}

/// How a split changes when the owner picks new [shares] (member uid →
/// percent) for a sub whose split is [current].
({List<Map<String, dynamic>> entries, List<String> propose, List<String> removed})
    planSplitChange(
  List<Map<String, dynamic>>? current,
  Map<String, double> shares,
) {
  final before = {
    for (final e in current ?? const <Map<String, dynamic>>[])
      if (e['uid'] is String) e['uid'] as String: e,
  };
  final entries = <Map<String, dynamic>>[];
  final propose = <String>[];
  for (final MapEntry(key: uid, value: pct) in shares.entries) {
    final old = before[uid];
    final oldPct = old?['sharePercent'];
    final keep = old != null &&
        old['accepted'] == true &&
        oldPct is num &&
        (oldPct - pct).abs() < 1e-9;
    entries.add({'uid': uid, 'sharePercent': pct, 'accepted': keep});
    if (!keep) propose.add(uid);
  }
  return (
    entries: entries,
    propose: propose,
    removed: [
      for (final uid in before.keys)
        if (!shares.containsKey(uid)) uid,
    ],
  );
}
