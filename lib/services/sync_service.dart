import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/custom_category.dart';
import '../models/subscription.dart';
import '../models/sync_status.dart';
import '../utils/split_copies.dart';
import '../utils/sync_time.dart';
import 'account_ledger.dart';
import 'category_sync.dart';
import 'custom_category_service.dart';
import 'database_service.dart';
import 'sync_queue.dart';

/// Service for syncing Hive data with Firestore
class SyncService {
  factory SyncService() => _instance;
  SyncService._internal();
  static final SyncService _instance = SyncService._internal();

  /// Injectable for tests (fake_cloud_firestore); production always
  /// resolves the default instance. A getter (not a field) so merely
  /// constructing the singleton doesn't demand a live Firebase app.
  @visibleForTesting
  static FirebaseFirestore? debugFirestoreOverride;
  FirebaseFirestore get _firestore =>
      debugFirestoreOverride ?? FirebaseFirestore.instance;

  final DatabaseService _db = DatabaseService();
  final AccountLedger _ledger = AccountLedger();

  /// Custom categories across the account's devices (1.0.6).
  late final CategorySync categorySync =
      CategorySync(() => _firestore, CustomCategoryService());

  /// Signed-in uid sync is running for, or null.
  String? get currentUid => _currentUid;

  StreamSubscription<QuerySnapshot>? _syncListener;

  /// One listener per other household member: their visible subs, and
  /// their custom categories (to label shared subs).
  final Map<String, StreamSubscription<QuerySnapshot>> _memberListeners = {};
  final Map<String, StreamSubscription<QuerySnapshot>> _memberCategoryListeners =
      {};

  /// Other members right now, and each one's last server-confirmed docs.
  Set<String> _members = {};

  /// Whether [_members] has been read from the server. Empty then means that
  /// nobody else is in the household.
  bool _membersKnown = false;
  final Map<String, List<Subscription>> _memberDocs = {};
  final Map<String, List<Subscription>> _memberVisible = {};
  final Map<String, Map<String, CustomCategory>> _memberCats = {};

  /// Custom categories of the other members, by id (shared subs filed
  /// under them resolve here when this device doesn't have them).
  final ValueNotifier<Map<String, CustomCategory>> memberCategories =
      ValueNotifier({});

  final ValueNotifier<SyncStatus> syncStatus =
      ValueNotifier(SyncStatus.idle);

  /// Other members' own subscriptions (in-memory, not persisted to Hive).
  /// Their copies of other people's subs are left out — the owner's doc
  /// stands for those — and `ownerUid` is always set.
  final ValueNotifier<List<Subscription>> partnerSubscriptions =
      ValueNotifier([]);

  String? _currentUid;
  bool _initialized = false;

  /// Goes up with every sign-in and sign-out. Work that finds it changed
  /// after an await belongs to an earlier session and stops.
  int _session = 0;

  Timer? _startRetryTimer;

  /// Track IDs we deleted locally so the remote listener doesn't re-delete
  /// from Hive. Normally an ID is removed when its matching remote `removed`
  /// event arrives; [_markLocallyDeleted] caps the set (evicting oldest) so a
  /// delete that never round-trips (e.g. offline) can't grow it unbounded.
  /// Insertion-ordered (Set literal is a LinkedHashSet), so `first` is oldest.
  final Set<String> _locallyDeletedIds = {};
  static const int _maxLocallyDeletedIds = 500;

  /// Deleted here since the last merge began. What that merge read may still
  /// list them.
  final Set<String> _deletedDuringMerge = {};

  /// Record a locally-initiated delete, evicting the oldest tracked IDs if the
  /// set has grown past [_maxLocallyDeletedIds].
  void _markLocallyDeleted(String subId) {
    _deletedDuringMerge.add(subId);
    _locallyDeletedIds.add(subId);
    while (_locallyDeletedIds.length > _maxLocallyDeletedIds) {
      _locallyDeletedIds.remove(_locallyDeletedIds.first);
    }
  }

  /// Initialize sync for a user
  Future<void> initialize(String uid) async {
    if (_initialized && _currentUid == uid) return;
    _currentUid = uid;
    _initialized = true;
    final session = ++_session;
    _startRetryTimer?.cancel();

    syncStatus.value = SyncStatus.syncing;

    try {
      // Another account's data left on this device (sign-out keeps local
      // data) must not be merged into — or deleted from — this account.
      await _claimLocalData(uid);
      if (session != _session) return;
      _accountReadyUid = uid;
      unawaited(categorySync.start(uid).catchError(
            (Object e) => debugPrint('Category sync start failed: $e'),
          ),);
      _runDeferredSplitSync();

      // Replay writes queued while offline BEFORE merging: a queued
      // hard-delete must remove the remote doc first, or the merge below
      // would see it as remote-only and resurrect it locally.
      await drainPendingOps(uid);
      if (session != _session) return;

      await _mergeRemoteData(uid);
      if (session != _session) return;

      // Start listening for remote changes
      _startRemoteListener(uid);

      // Backfill householdVisible on existing docs
      await _backfillHouseholdVisible(uid);
      if (session != _session) return;

      _finishSync(uid);
    } catch (e) {
      debugPrint('Sync initialization error: $e');
      if (session != _session) return;
      // Without the listener nothing would arrive until the next app start:
      // allow another start, and make one.
      _initialized = false;
      _handleSyncError(e);
      _startRetryTimer = Timer(
        const Duration(seconds: 45),
        () => initialize(uid),
      );
    }
  }

  /// Uid whose local data has been checked by [_claimLocalData];
  /// [syncSplits] waits for it so it can't race the merge.
  String? _accountReadyUid;
  ({String uid, Set<String> members, Map<String, List<Subscription>> docs})?
      _deferredSplitSync;

  /// Make the local data [uid]'s: remove what another account left on this
  /// device, and put [uid] on what was added without an account.
  Future<void> _claimLocalData(String uid) async {
    final previous = _ledger.dataOwner;
    final local = _db.getAllSubscriptions();
    // When the data was another account's, even a sub owned by [uid] is that
    // account's copy of it, at that account's share.
    final foreign = previous != null && previous != uid
        ? [
            for (final sub in local)
              if (sub.ownerUid != null) sub.id,
          ]
        : foreignSubIds(local, uid);
    if (previous == null) {
      await _ledger.setUnverified({
        for (final sub in local)
          if (sub.ownerUid == uid) sub.id,
      });
    }
    if (foreign.isNotEmpty) {
      debugPrint('Sign-in: removing ${foreign.length} subs of another account '
          'from this device');
      // Their unsent changes go up when that account signs in again.
      await SyncQueue().keepDataOfOthers(
        uid,
        (id) => _db.getSubscriptionById(id)?.toJson(),
      );
      for (final id in foreign) {
        await _db.deleteSubscription(id);
      }
      remoteDataChangeTicker.value++;
    }
    for (final sub in _db.getAllSubscriptions()) {
      if (sub.ownerUid == null) {
        await _db.updateSubscription(sub..ownerUid = uid);
      }
    }
    // What this account changed before another one signed in here.
    for (final op in SyncQueue().opsForUser(uid)) {
      final kept = _keptData(op);
      if (kept != null && _db.getSubscriptionById(op.subId) == null) {
        await _db.addSubscription(kept);
      }
    }
    await _ledger.setDataOwner(uid);
  }

  /// The sub stored with [op], or null.
  Subscription? _keptData(PendingSyncOp op) {
    final data = op.data;
    if (data == null) return null;
    try {
      return Subscription.fromJson(data);
    } catch (e) {
      debugPrint('Unreadable queued change (${op.subId}): $e');
      return null;
    }
  }

  void _runDeferredSplitSync() {
    final d = _deferredSplitSync;
    _deferredSplitSync = null;
    if (d != null && d.uid == _accountReadyUid) {
      unawaited(syncSplits(d.uid, members: d.members, ownerDocs: d.docs));
    }
  }

  /// Merge remote data with local (last-write-wins on updatedAt)
  Future<void> _mergeRemoteData(String uid) async {
    final session = _session;
    _deletedDuringMerge.clear();
    var didWriteHive = false;
    // Before the read: a sub uploaded while it runs is missing from the
    // result, which must not look like a delete.
    final synced = _ledger.syncedIds(uid);
    final remoteSnapshot = await _firestore
        .collection('users')
        .doc(uid)
        .collection('subscriptions')
        .get();
    if (session != _session) return;
    // Offline, Firestore answers from its cache, which may lack anything.
    final complete = !remoteSnapshot.metadata.isFromCache;

    final purgeCutoff = DateTime.now().subtract(const Duration(days: 30));
    final deleting = {
      for (final op in SyncQueue().opsForUser(uid))
        if (op.op == SyncQueue.opDelete) op.subId,
    };
    final remoteIds = <String>{};

    for (final doc in remoteSnapshot.docs) {
      remoteIds.add(doc.id);
      // Deleted here, and still waiting to be deleted there.
      if (deleting.contains(doc.id)) continue;
      if (_deletedDuringMerge.contains(doc.id)) continue;
      final remoteSub = _parse(doc);
      if (remoteSub == null) continue;

      // Purge soft-deletes that have aged past the 30-day Recently Deleted
      // window: hard-delete from remote and drop any local copy. This stops
      // long-dead subs from resurrecting onto other devices and keeps the
      // remote collection from accumulating tombstones forever.
      bool expired(Subscription? sub) =>
          sub?.deletedAt != null && sub!.deletedAt!.isBefore(purgeCutoff);
      final mine = _db.getSubscriptionById(doc.id);
      final changedSince = mine != null &&
          (mine.updatedAt ?? mine.createdAt)
              .isAfter(remoteSub.updatedAt ?? remoteSub.createdAt);
      if (expired(remoteSub) && !(changedSince && !expired(mine))) {
        if (!complete) continue;
        // Checked again as it is deleted: another device may just have
        // restored it.
        try {
          final purged = await _firestore.runTransaction((tx) async {
            final now = await tx.get(doc.reference);
            if (now.exists && !expired(_parse(now))) return false;
            tx.delete(doc.reference);
            return true;
          }).timeout(const Duration(seconds: 10));
          if (purged) {
            remoteIds.remove(doc.id);
            if (_db.getSubscriptionById(doc.id) != null) {
              await _db.deleteSubscription(doc.id);
              didWriteHive = true;
            }
          }
        } catch (e) {
          debugPrint('Expired soft-delete remote purge failed: $e');
        }
        if (session != _session) return;
        continue;
      }

      final localSub = _db.getSubscriptionById(doc.id);

      if (localSub == null) {
        // Remote-only: save locally
        await _db.addSubscription(remoteSub);
        didWriteHive = true;
      } else {
        // Both exist: keep the newer one
        final remoteUpdated = remoteSub.updatedAt ?? remoteSub.createdAt;
        final localUpdated = localSub.updatedAt ?? localSub.createdAt;

        if (remoteUpdated.isAfter(localUpdated)) {
          await _db.updateSubscription(remoteSub);
          didWriteHive = true;
        } else if (localUpdated.isAfter(remoteUpdated)) {
          // Push local to remote
          await pushSubscription(uid, localSub);
        }
      }
      if (session != _session) return;
    }

    // By id: uploading takes a while, and a sub may be changed or deleted
    // before its turn comes.
    final localIds = [for (final sub in _db.getAllSubscriptions()) sub.id];
    for (final id in localIds) {
      final sub = _db.getSubscriptionById(id);
      if (sub == null || remoteIds.contains(id)) continue;
      final wasSynced = synced.contains(sub.id);
      if (!complete) {
        // Can't tell what the account has: try again when online.
        if (!wasSynced) {
          await SyncQueue().enqueuePush(uid, sub.id);
          _scheduleDrainRetry(uid);
        }
      } else if (wasSynced) {
        // Permanently deleted on another device while this one was closed.
        await _db.deleteSubscription(sub.id);
        didWriteHive = true;
      } else {
        await _db.updateSubscription(sub..ownerUid = uid);
        await pushSubscription(uid, sub);
      }
      if (session != _session) return;
    }

    if (complete) {
      await _ledger.removeSynced(uid, synced.difference(remoteIds));
      await _ledger.addSynced(uid, remoteIds);
    }
    if (didWriteHive) remoteDataChangeTicker.value++;
    await _hideEndedSplits(uid);
  }

  /// The sub in [doc], or null when it can't be read: one damaged document
  /// must not stop the sync of all others.
  Subscription? _parse(DocumentSnapshot<Map<String, dynamic>> doc) {
    try {
      final data = doc.data();
      return data == null ? null : Subscription.fromJson(data);
    } catch (e) {
      debugPrint('Unreadable subscription document: $e');
      return null;
    }
  }

  /// Hide my subs again whose split has ended, when only the split had made
  /// them visible to the household. A member who declines or leaves can't do
  /// that in my document.
  Future<void> _hideEndedSplits(String uid) async {
    final ids = [for (final sub in _db.getAllSubscriptions()) sub.id];
    for (final id in ids) {
      // As it is by now: uploading the ones before can take a while.
      final sub = _db.getSubscriptionById(id);
      if (sub == null) continue;
      if (!sub.splitMadeVisible || sub.ownerUid != uid) continue;
      if (sub.splitWith?.isNotEmpty ?? false) continue;
      final hidden = sub.withoutSplit(updatedAt: justAfter(_timeOf(sub)));
      await _db.updateSubscription(hidden);
      remoteDataChangeTicker.value++;
      await pushSubscription(uid, hidden, setsVisibility: true);
    }
  }

  /// Make sure the server shows the household nothing but split subs.
  /// Throws when that can't be confirmed. Joining a household makes visible
  /// subs readable at once, so queued changes are not enough.
  Future<void> confirmOnlySplitsVisible(String uid) async {
    final visible = await _firestore
        .collection('users')
        .doc(uid)
        .collection('subscriptions')
        .where('householdVisible', isEqualTo: true)
        .get(const GetOptions(source: Source.server))
        .timeout(const Duration(seconds: 10));
    final batch = _firestore.batch();
    var count = 0;
    for (final doc in visible.docs) {
      final data = doc.data();
      if ((data['splitWith'] as List?)?.isNotEmpty ?? false) continue;
      final owner = data['ownerUid'];
      if (owner != null && owner != uid) continue;
      batch.update(doc.reference, {
        'householdVisible': false,
        'updatedAt': justAfterDoc(data).toUtc().toIso8601String(),
      });
      count++;
    }
    if (count > 0) {
      await batch.commit().timeout(const Duration(seconds: 10));
    }
  }

  /// Listen for remote Firestore changes.
  ///
  /// Critical: only tick the [remoteDataChangeTicker] when an actual
  /// local-Hive write happened. Firestore fires multiple snapshot events
  /// for one logical change (cache → server confirm → metadata), and
  /// without filtering, the user's own delete bounces back as 4–5 ticks,
  /// each one cascading into a `loadSubscriptions()` and a home_screen
  /// rebuild. That rebuild storm thrashes any visible snackbar's
  /// animation controller and stalls its auto-dismiss timer.
  void _startRemoteListener(String uid) {
    final session = _session;
    _syncListener?.cancel();
    _syncListener = _firestore
        .collection('users')
        .doc(uid)
        .collection('subscriptions')
        .snapshots()
        .listen(
      (snapshot) {
        if (session != _session) return;
        var didWriteHive = false;
        final deleting = {
          for (final op in SyncQueue().opsForUser(uid))
            if (op.op == SyncQueue.opDelete) op.subId,
        };
        final onServer = <String>{};
        final gone = <String>{};
        for (final change in snapshot.docChanges) {
          switch (change.type) {
            case DocumentChangeType.added:
            case DocumentChangeType.modified:
              if (!snapshot.metadata.isFromCache &&
                  !change.doc.metadata.hasPendingWrites) {
                onServer.add(change.doc.id);
              }
              final remoteSub = _parse(change.doc);
              if (remoteSub != null && !deleting.contains(change.doc.id)) {
                final localSub = _db.getSubscriptionById(change.doc.id);
                final remoteUpdated =
                    remoteSub.updatedAt ?? remoteSub.createdAt;
                final localUpdated =
                    localSub?.updatedAt ?? localSub?.createdAt;

                if (localSub == null ||
                    localUpdated == null ||
                    remoteUpdated.isAfter(localUpdated)) {
                  _db.addSubscription(remoteSub);
                  didWriteHive = true;
                }
              }
              break;
            case DocumentChangeType.removed:
              gone.add(change.doc.id);
              // Skip if we initiated this delete locally (already in
              // recently deleted or hard-deleted) — no Hive write needed.
              if (_locallyDeletedIds.remove(change.doc.id)) {
                break;
              }
              _db.deleteSubscription(change.doc.id);
              didWriteHive = true;
              break;
          }
        }
        unawaited(
          _ledger
              .addSynced(uid, onServer)
              .then((_) => _ledger.removeSynced(uid, gone)),
        );
        if (didWriteHive) {
          remoteDataChangeTicker.value++;
          unawaited(_hideEndedSplits(uid));
        }
        // A server-confirmed (non-cache) snapshot means Firestore is
        // reachable — replay any writes queued while offline. Runs after
        // the docChanges above so last-write-wins has already reconciled
        // local state with whatever the server just delivered.
        if (!snapshot.metadata.isFromCache) {
          unawaited(drainPendingOps(uid));
        }
      },
      onError: (e) {
        debugPrint('Sync listener error: $e');
        _handleSyncError(e);
      },
    );
  }

  /// Ticker that increments whenever the remote listener processes a change.
  /// Subscribe via `addListener` to react to remote-driven updates. Supports
  /// any number of concurrent subscribers (replaces the prior single-callback
  /// field that silently overwrote earlier listeners on re-assignment).
  final ValueNotifier<int> remoteDataChangeTicker = ValueNotifier(0);

  /// The user's last choice of who sees a sub, for the uploads that carry one.
  /// Several can be under way at once and fail in any order.
  final Map<String, bool> _lastSharingChoice = {};

  /// Push a single subscription to Firestore.
  ///
  /// On failure (usually offline) the push is queued in [SyncQueue] and
  /// replayed by [drainPendingOps] once Firestore is reachable again.
  ///
  /// [setsVisibility]: this is the user's choice of who sees the sub.
  Future<void> pushSubscription(
    String uid,
    Subscription sub, {
    bool setsVisibility = false,
  }) async {
    final session = _session;
    final queue = SyncQueue();
    final waiting = queue.opFor(uid, sub.id);
    final choiceKey = '$uid/${sub.id}';
    if (setsVisibility) _lastSharingChoice[choiceKey] = sub.sharedWithAll;
    final sharedWithAll =
        setsVisibility ? sub.sharedWithAll : waiting?.sharedWithAll;
    try {
      await _pushToRemote(uid, sub, sharedWithAll: sharedWithAll);
      // Replaces whatever was waiting for this sub.
      if (waiting != null) await queue.remove(waiting);
      if (session != _session) return;
      if (syncStatus.value == SyncStatus.offline) {
        syncStatus.value = SyncStatus.synced;
      }
      // This write got through — flush anything still queued.
      unawaited(drainPendingOps(uid));
    } catch (e) {
      debugPrint('Push subscription error: $e');
      final lastChoice = setsVisibility ? _lastSharingChoice[choiceKey] : null;
      if (_supersededSince(uid, sub.id, waiting)) {
        if (lastChoice != null) {
          await queue.setSharingChoice(
            uid,
            sub.id,
            sharedWithAll: lastChoice,
          );
        }
        return;
      }
      await queue.enqueuePush(
        uid,
        sub.id,
        // Signed out meanwhile: another account may take over this device.
        data: session == _session ? null : sub.toJson(),
        sharedWithAll: lastChoice ?? sharedWithAll,
      );
      if (session != _session) return;
      _handleSyncError(e);
      _scheduleDrainRetry(uid);
    }
  }

  /// Take everyone who isn't in [members] off the split of my sub [id].
  ///
  /// Only the split changes, on the newest version there is: this device's
  /// may be out of date. A choice of who sees the sub that is still waiting
  /// to be uploaded counts as well. Fails when offline; the local copy then keeps the
  /// split too, so the next split sync tries again.
  Future<void> _removeFormerMembers(
    String uid,
    String id,
    Set<String> members,
  ) async {
    final local = _db.getSubscriptionById(id);
    if (local == null) return;
    final ref = _firestore
        .collection('users')
        .doc(uid)
        .collection('subscriptions')
        .doc(id);
    final unverified = _ledger.unverified.contains(id);

    final result =
        await _firestore.runTransaction<Subscription?>((tx) async {
      final doc = await tx.get(ref);
      final remote = doc.exists ? _parse(doc) : null;
      if (remote == null) return null;
      final remoteIsNewer = _timeOf(remote).isAfter(_timeOf(local));
      final newest = remoteIsNewer || unverified && isCopyAtShare(local, remote)
          ? remote
          : local;
      final kept = [
        for (final e in remote.splitWith ?? const <Map<String, dynamic>>[])
          if (members.contains(e['uid'])) e,
      ];
      final time = justAfter(_timeOf(remoteIsNewer ? remote : local));
      final split = newest.copyWith(
        splitWith: kept,
        splitMadeVisible: remote.splitMadeVisible,
        householdVisible: remote.householdVisible,
        updatedAt: time,
      );
      final changed = _withSharingChoice(
        kept.isEmpty ? split.withoutSplit(updatedAt: time) : split,
        _validChoice(SyncQueue().opFor(uid, id)?.sharedWithAll, newest),
      );
      tx.set(ref, changed.toJson(), SetOptions(merge: true));
      return changed;
    }).timeout(const Duration(seconds: 10));

    final current = _db.getSubscriptionById(id);
    // Changed or deleted here meanwhile: uploading that sorts it out.
    if (current == null || _timeOf(current) != _timeOf(local)) return;
    if (result != null) {
      await _db.updateSubscription(result);
    } else {
      // Not in the account (any more): the merge decides what becomes of it.
      await _db.updateSubscription(
        current.withoutSplit(updatedAt: _timeOf(current)),
      );
    }
    remoteDataChangeTicker.value++;
  }

  static DateTime _timeOf(Subscription sub) => sub.updatedAt ?? sub.createdAt;

  /// [choice] of who sees the sub, if it still counts for [newest]. Hiding
  /// always does; showing it to everyone doesn't once [newest] is private.
  static bool? _validChoice(bool? choice, Subscription newest) =>
      choice == true && !newest.sharedWithAll ? null : choice;

  /// [sub] shown to the whole household or not, as the user chose. A split
  /// sub stays visible for its split. Returns [sub] itself when that is so.
  static Subscription _withSharingChoice(Subscription sub, bool? sharedWithAll) {
    if (sharedWithAll == null) return sub;
    final isSplit = sub.splitWith?.isNotEmpty ?? false;
    final visible = sharedWithAll || isSplit;
    final forSplit = !sharedWithAll && isSplit;
    return sub.householdVisible == visible && sub.splitMadeVisible == forSplit
        ? sub
        : sub.copyWith(householdVisible: visible, splitMadeVisible: forSplit);
  }

  /// Whether something newer was queued for the sub than [waiting], which was
  /// there before.
  bool _supersededSince(String uid, String subId, PendingSyncOp? waiting) {
    final now = SyncQueue().opFor(uid, subId);
    return now != null &&
        (waiting == null || now.queuedAt.isAfter(waiting.queuedAt));
  }

  /// Write [sub] unless the account has something newer: a change made on
  /// another device later on, or its permanent deletion. That then replaces
  /// the local copy instead.
  ///
  /// Who shares a sub is decided in the account, by the split service: a
  /// device that hasn't heard of a change there must not undo it, so the
  /// account's split is kept. A sub the account doesn't have yet can't be
  /// split.
  ///
  /// That only the split made it visible is kept as well, unless the user
  /// chose who sees it ([sharedWithAll]). A choice to hide it applies to
  /// something newer in the account too, which may only be a declined split.
  /// Without a choice, a sub hidden in the account stays hidden.
  ///
  /// A transaction, as it fails offline. A plain write would sit in
  /// Firestore's own queue and overwrite newer data later, unchecked.
  Future<void> _pushToRemote(
    String uid,
    Subscription sub, {
    bool? sharedWithAll,
  }) async {
    sub.ownerUid ??= uid;
    final updated = sub.updatedAt ?? sub.createdAt;
    final wasSynced = _ledger.syncedIds(uid).contains(sub.id);
    final unverified = _ledger.unverified;
    final ref = _firestore
        .collection('users')
        .doc(uid)
        .collection('subscriptions')
        .doc(sub.id);

    final newer = await _firestore
        .runTransaction<({bool deleted, Subscription? sub})?>((tx) async {
      final doc = await tx.get(ref);
      if (!doc.exists && wasSynced) return (deleted: true, sub: null);
      final remote = doc.exists ? _parse(doc) : null;
      if (remote != null &&
          ((remote.updatedAt ?? remote.createdAt).isAfter(updated) ||
              unverified.contains(sub.id) && isCopyAtShare(sub, remote))) {
        final mine = remote.ownerUid == null || remote.ownerUid == uid;
        final hidden = mine && sharedWithAll == false
            ? _withSharingChoice(remote, false)
            : remote;
        if (identical(hidden, remote)) return (deleted: false, sub: remote);
        final changed =
            hidden.copyWith(updatedAt: justAfter(_timeOf(remote)));
        tx.set(ref, changed.toJson(), SetOptions(merge: true));
        return (deleted: false, sub: changed);
      }
      final withSplit =
          _withAccountSplit(sub, remote, sharedWithAll: sharedWithAll);
      var merged =
          _withSharingChoice(withSplit, _validChoice(sharedWithAll, sub));
      if (!identical(merged, withSplit) &&
          remote != null &&
          !updated.isAfter(_timeOf(remote))) {
        // For other devices, this must be newer than what they have.
        merged = merged.copyWith(updatedAt: justAfter(updated));
      }
      tx.set(ref, merged.toJson(), SetOptions(merge: true));
      return identical(merged, sub) ? null : (deleted: false, sub: merged);
    }).timeout(const Duration(seconds: 10));
    if (unverified.contains(sub.id)) {
      await _ledger.setUnverified(_ledger.unverified..remove(sub.id));
    }

    if (newer == null || !newer.deleted) {
      await _ledger.addSynced(uid, [sub.id]);
    } else {
      await _ledger.removeSynced(uid, [sub.id]);
    }
    if (newer == null || _currentUid != null && _currentUid != uid) return;

    // Only if it wasn't changed again in the meantime.
    final local = _db.getSubscriptionById(sub.id);
    if (local == null || (local.updatedAt ?? local.createdAt).isAfter(updated)) {
      return;
    }
    if (newer.sub case final remote?) {
      await _db.updateSubscription(remote);
      // The household may have changed since that split was made.
      if (!sameSplit(sub.splitWith, remote.splitWith)) {
        unawaited(
          _membersKnown
              ? _resyncSplits(uid)
              : syncSplitsIfNotInHousehold(uid),
        );
      }
    } else {
      await _db.deleteSubscription(sub.id);
    }
    remoteDataChangeTicker.value++;
  }

  /// [sub] with the split of [remote], the account's version. Returns [sub]
  /// itself when nothing differs. See [_pushToRemote].
  Subscription _withAccountSplit(
    Subscription sub,
    Subscription? remote, {
    required bool? sharedWithAll,
  }) {
    if (remote == null) {
      return sub.splitWith?.isNotEmpty ?? false
          ? sub.withoutSplit(updatedAt: _timeOf(sub))
          : sub;
    }
    final split = remote.splitWith ?? const <Map<String, dynamic>>[];
    if (!sameSplit(sub.splitWith, split)) {
      return sub.copyWith(
        splitWith: split,
        clearSplitWith: split.isEmpty,
        splitMadeVisible: remote.splitMadeVisible,
        householdVisible: remote.householdVisible,
      );
    }
    // Hidden on another device meanwhile: only a choice may show it again.
    if (sharedWithAll == null && sub.sharedWithAll && !remote.sharedWithAll) {
      return sub.copyWith(
        householdVisible: remote.householdVisible,
        splitMadeVisible: remote.splitMadeVisible,
      );
    }
    return sub;
  }

  /// Delete a subscription from Firestore.
  ///
  /// On failure (usually offline) the delete is queued in [SyncQueue] and
  /// replayed by [drainPendingOps] once Firestore is reachable again.
  Future<void> deleteRemoteSubscription(String uid, String subId) async {
    _markLocallyDeleted(subId);
    final session = _session;
    final waiting = SyncQueue().opFor(uid, subId);
    try {
      await _deleteFromRemote(uid, subId);
      if (waiting != null) await SyncQueue().remove(waiting);
    } catch (e) {
      debugPrint('Delete remote subscription error: $e');
      if (_supersededSince(uid, subId, waiting)) return;
      await SyncQueue().enqueueDelete(uid, subId);
      if (session != _session) return;
      _handleSyncError(e);
      _scheduleDrainRetry(uid);
    }
  }

  Future<void> _deleteFromRemote(String uid, String subId) async {
    await _firestore
        .collection('users')
        .doc(uid)
        .collection('subscriptions')
        .doc(subId)
        .delete()
        .timeout(const Duration(seconds: 10));
    await _ledger.removeSynced(uid, [subId]);
  }

  /// Bring this device up to date with the cloud before an account deletion
  /// changes anything there.
  Future<void> importCloudData(String uid) async {
    const limit = Duration(seconds: 15);
    const server = GetOptions(source: Source.server);
    final user = _firestore.collection('users').doc(uid);
    final subs = await user.collection('subscriptions').get(server).timeout(limit);
    final categories =
        await user.collection('categories').get(server).timeout(limit);
    await _importDocs(uid, subs: subs.docs, categories: categories.docs);
  }

  /// Copy what only the cloud has to this device, before it is deleted there:
  /// if the deletion fails halfway, everything can be uploaded again.
  Future<void> _importDocs(
    String uid, {
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> subs,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> categories,
    bool onlyMissing = false,
  }) async {
    final deleting = {
      for (final op in SyncQueue().opsForUser(uid))
        if (op.op == SyncQueue.opDelete) op.subId,
    };
    for (final doc in subs) {
      final remote = deleting.contains(doc.id) ? null : _parse(doc);
      if (remote == null) continue;
      final local = _db.getSubscriptionById(doc.id);
      if (local == null ||
          !onlyMissing &&
              (remote.updatedAt ?? remote.createdAt)
                  .isAfter(local.updatedAt ?? local.createdAt)) {
        await _db.addSubscription(remote);
      }
    }
    final service = CustomCategoryService();
    final known = {
      for (final category in service.getAllCustomCategories()) category.id,
    };
    for (final doc in categories) {
      final category = parseCategoryDoc(doc.id, doc.data()).category;
      if (category != null && !known.contains(category.id)) {
        await service.putFromSync(category);
      }
    }
  }

  /// Delete everything [uid] has in the cloud except the profile: subs,
  /// split proposals (also those sent to others) and custom categories.
  ///
  /// [forGood] is for an account that goes away: what only the cloud has is
  /// copied to this device first, and categories go outright. Otherwise they
  /// leave a marker, so the account's other devices remove them too instead of
  /// uploading them again.
  ///
  /// Stop the sync first, or its listener deletes the local data as well.
  Future<void> deleteCloudData(String uid, {required bool forGood}) async {
    const limit = Duration(seconds: 15);
    const server = GetOptions(source: Source.server);
    final user = _firestore.collection('users').doc(uid);
    final subs = await user.collection('subscriptions').get(server).timeout(limit);
    final proposals =
        await user.collection('split_proposals').get(server).timeout(limit);
    final categories =
        await user.collection('categories').get(server).timeout(limit);

    if (forGood) {
      // Leaving the household has touched the cloud's versions since
      // [importCloudData], so what is here already stays as it is.
      await _importDocs(
        uid,
        subs: subs.docs,
        categories: categories.docs,
        onlyMissing: true,
      );
    }
    await withdrawProposals(uid, subs.docs.map((d) => d.data()));

    final now = DateTime.now().toUtc().toIso8601String();
    final writes = <void Function(WriteBatch)>[
      for (final doc in [...subs.docs, ...proposals.docs])
        (b) => b.delete(doc.reference),
      for (final doc in categories.docs)
        (b) => forGood
            ? b.delete(doc.reference)
            : b.set(
                doc.reference,
                {'id': doc.id, 'deleted': true, 'updatedAt': now},
              ),
    ];
    for (var i = 0; i < writes.length; i += 400) {
      final batch = _firestore.batch();
      for (final write in writes.skip(i).take(400)) {
        write(batch);
      }
      await batch.commit().timeout(limit);
    }
  }

  /// Take back the proposals [uid] sent for [subs] (their documents). Best
  /// effort: the other member's app also drops what no longer stands.
  Future<void> withdrawProposals(
    String uid,
    Iterable<Map<String, dynamic>> subs,
  ) async {
    await Future.wait([
      for (final sub in subs)
        if (sub['ownerUid'] == null || sub['ownerUid'] == uid)
          for (final entry in (sub['splitWith'] as List?) ?? const <dynamic>[])
            if (entry is Map && entry['uid'] is String)
              _firestore
                  .collection('users')
                  .doc(entry['uid'] as String)
                  .collection('split_proposals')
                  .doc(sub['id'] as String)
                  .delete()
                  .timeout(const Duration(seconds: 10))
                  .catchError(
                    (Object e) => debugPrint('Proposal not withdrawn: $e'),
                  ),
    ]);
  }

  /// Keep the local data of a deleted account as data without an account:
  /// no owner, no splits, and no copies of what others shared with it.
  Future<void> releaseLocalData(String uid) async {
    for (final sub in _db.getAllSubscriptions()) {
      if (sub.ownerUid != null && sub.ownerUid != uid) {
        await _db.deleteSubscription(sub.id);
        continue;
      }
      final free = (sub.splitWith?.isNotEmpty ?? false) || sub.splitMadeVisible
          ? sub.withoutSplit(updatedAt: DateTime.now())
          : sub;
      await _db.updateSubscription(free..ownerUid = null);
    }
    final categories = CustomCategoryService();
    for (final category in categories.getAllCustomCategories()) {
      if (category.ownerUid == uid) {
        await categories.putFromSync(category..ownerUid = null);
      }
    }
    await SyncQueue().removeAllFor(uid);
    await _ledger.forgetSynced(uid);
    await _ledger.setDataOwner(null);
    remoteDataChangeTicker.value++;
  }

  /// The session whose queue is being replayed, or null.
  int? _drainingSession;
  Timer? _drainRetryTimer;

  /// Keep retrying the drain while ops sit queued. The remote listener's
  /// reconnect signal can't be relied on alone: when the only post-reconnect
  /// change is our own (SDK-queued) writes, Firestore fires no new snapshot,
  /// so without this the queue — and the "offline" status — stick around
  /// until the next app launch or manual sync.
  void _scheduleDrainRetry(String uid) {
    // Left over from an account that has signed out.
    if (_currentUid != null && _currentUid != uid) return;
    _drainRetryTimer?.cancel();
    _drainRetryTimer =
        Timer(const Duration(seconds: 45), () => drainPendingOps(uid));
  }

  /// Replay queued offline writes (oldest first) for [uid].
  ///
  /// Push ops send the sub's *current* local state — if the local copy was
  /// updated (or merged from remote) since the op was queued, the fresher
  /// state is what gets pushed, so a replay can't clobber newer data with
  /// stale data. A push op whose sub no longer exists locally is dropped
  /// (a queued delete op has superseded it or the sub was purged).
  ///
  /// Stops at the first failure — the remaining ops stay queued for the
  /// next drain trigger (startup, force sync, successful push, or the
  /// first server-confirmed snapshot after reconnect).
  Future<void> drainPendingOps(String uid) async {
    final queue = SyncQueue();
    final session = _session;
    if (_drainingSession == session || queue.isEmpty) return;
    _drainingSession = session;
    try {
      for (final op in queue.opsForUser(uid)) {
        // The local data may be another account's by now.
        if (session != _session) return;
        // Uploaded, deleted or changed again while others were replayed.
        if (!queue.isCurrent(op)) continue;
        try {
          if (op.op == SyncQueue.opDelete) {
            // Re-mark: the original mark may have been evicted from the
            // capped set while this op sat in the queue.
            _markLocallyDeleted(op.subId);
            await _deleteFromRemote(uid, op.subId);
          } else {
            final kept = _keptData(op);
            final local = _db.getSubscriptionById(op.subId);
            final sub = local == null ||
                    kept != null &&
                        (kept.updatedAt ?? kept.createdAt)
                            .isAfter(local.updatedAt ?? local.createdAt)
                ? kept
                : local;
            if (sub != null) {
              await _pushToRemote(uid, sub, sharedWithAll: op.sharedWithAll);
            }
          }
          await queue.remove(op);
        } catch (e) {
          debugPrint('Drain pending op failed (${op.op} ${op.subId}): $e');
          if (session != _session) return;
          _handleSyncError(e);
          _scheduleDrainRetry(uid);
          return;
        }
      }
      if (session != _session) return;
      _drainRetryTimer?.cancel();
      if (syncStatus.value == SyncStatus.offline) {
        syncStatus.value = SyncStatus.synced;
      }
    } finally {
      if (_drainingSession == session) _drainingSession = null;
    }
  }

  /// Status at the end of a full sync: synced, unless changes are still
  /// waiting to upload. Offline, Firestore answers the reads from its cache,
  /// so getting this far doesn't mean the server was reached.
  void _finishSync(String uid) {
    if (SyncQueue().opsForUser(uid).isEmpty) {
      syncStatus.value = SyncStatus.synced;
    } else if (syncStatus.value == SyncStatus.syncing) {
      syncStatus.value = SyncStatus.offline;
    }
    // Otherwise the failed upload has already set offline or error.
  }

  /// Determine if error is a connectivity issue and update status accordingly
  void _handleSyncError(Object e) {
    final errorStr = e.toString().toLowerCase();
    if (errorStr.contains('unavailable') ||
        errorStr.contains('unable to resolve') ||
        errorStr.contains('timeout') ||
        errorStr.contains('network')) {
      syncStatus.value = SyncStatus.offline;
    } else {
      syncStatus.value = SyncStatus.error;
    }
  }

  /// Initialize household sync — listen to every other member's visible
  /// subscriptions and keep my split copies of them in line with the
  /// owners' docs.
  ///
  /// Re-run whenever the household's member list changes (someone joins
  /// or leaves), not only when my own profile changes.
  Future<void> initializeHouseholdSync(
      String uid, String householdId,) async {
    try {
      // Server read: the member list decides which splits get torn down,
      // so a stale cached member list must not be trusted.
      final householdDoc = await _firestore
          .collection('households')
          .doc(householdId)
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
      if (!householdDoc.exists) return;

      final members = ((householdDoc.data()?['members'] as List<dynamic>?)
                  ?.cast<String>() ??
              const <String>[])
          .where((m) => m != uid)
          .toSet();
      _members = members;
      _membersKnown = true;

      // Drop listeners and data of members who left.
      for (final gone in _memberListeners.keys
          .where((m) => !members.contains(m))
          .toList()) {
        await _memberListeners.remove(gone)?.cancel();
        await _memberCategoryListeners.remove(gone)?.cancel();
        _memberDocs.remove(gone);
        _memberVisible.remove(gone);
        _memberCats.remove(gone);
      }
      _publishMemberData();

      if (members.isEmpty) {
        // Alone in the household (everyone left, or nobody joined yet): no
        // split can stand — drop copies and clear names from mine.
        await syncSplits(uid, members: const {});
        return;
      }
      // Someone left: their splits/copies go now, without waiting for the
      // others' snapshots (members still pending keep theirs).
      unawaited(_resyncSplits(uid));

      for (final member in members) {
        if (_memberListeners.containsKey(member)) continue;
        // Query must match Firestore rules: only householdVisible == true
        // docs are readable.
        _memberListeners[member] = _firestore
            .collection('users')
            .doc(member)
            .collection('subscriptions')
            .where('householdVisible', isEqualTo: true)
            .snapshots(includeMetadataChanges: true)
            .listen(
          (snapshot) {
            final all = snapshot.docs
                .map((doc) => Subscription.fromJson(doc.data()))
                .toList();
            // Their own, live subs only: soft-deleted ones and their copies
            // of other people's subs don't belong in household views.
            _memberVisible[member] = [
              for (final sub in all)
                if (sub.deletedAt == null &&
                    (sub.ownerUid == null || sub.ownerUid == member))
                  sub..ownerUid = member,
            ];
            _publishMemberData();
            // Only a server-confirmed snapshot is the owner's real state.
            if (!snapshot.metadata.isFromCache) {
              _memberDocs[member] = all;
              unawaited(_resyncSplits(uid));
            }
          },
          onError: (Object e) => debugPrint('Household sync error ($member): $e'),
        );
        _memberCategoryListeners[member] = _firestore
            .collection('users')
            .doc(member)
            .collection('categories')
            .snapshots()
            .listen(
          (snapshot) {
            _memberCats[member] = {
              for (final doc in snapshot.docs)
                if (parseCategoryDoc(doc.id, doc.data()).category
                    case final c?)
                  c.id: c,
            };
            _publishMemberData();
          },
          onError: (Object e) =>
              debugPrint('Household categories error ($member): $e'),
        );
      }
    } catch (e) {
      debugPrint('Household sync init error: $e');
    }
  }

  void _publishMemberData() {
    partnerSubscriptions.value = [
      for (final m in _members) ...?_memberVisible[m],
    ];
    memberCategories.value = {
      for (final m in _members) ...?_memberCats[m],
    };
  }

  Future<void> _resyncSplits(String uid) => syncSplits(
        uid,
        members: _members,
        ownerDocs: {
          for (final m in _members)
            if (_memberDocs[m] case final docs?) m: docs,
        },
      );

  /// Fires after [syncSplits] changed local data: ids of copies written
  /// and removed, so reminders can be rescheduled / cancelled.
  final ValueNotifier<({Set<String> upserted, Set<String> deleted})>
      splitCopiesChanged =
      ValueNotifier((upserted: <String>{}, deleted: <String>{}));

  bool _syncingSplits = false;
  ({Set<String> members, Map<String, List<Subscription>> docs})?
      _pendingSplitSync;

  /// Bring my split data in line with the household (see [planSplitSync]):
  /// copies follow the owner's docs, splits with an ex-partner go.
  /// Writes Hive and my own Firestore docs, always bumping `updatedAt` so
  /// my other devices' last-write-wins listener takes the change.
  Future<void> syncSplits(
    String uid, {
    required Set<String> members,
    Map<String, List<Subscription>> ownerDocs = const {},
  }) async {
    if (_accountReadyUid != uid) {
      // Sign-in still checking this device's data for another account's
      // subs; run once it's done.
      _deferredSplitSync = (uid: uid, members: members, docs: ownerDocs);
      return;
    }
    if (_syncingSplits) {
      // Coalesce: run once more with the latest input when this finishes.
      _pendingSplitSync = (members: members, docs: ownerDocs);
      return;
    }
    _syncingSplits = true;
    final session = _session;
    try {
      final plan = planSplitSync(
        myUid: uid,
        members: members,
        local: _db.getAllSubscriptions(),
        ownerDocs: ownerDocs,
      );
      if (plan.isEmpty) return;
      debugPrint('Split sync: ${plan.upsertCopies.length} copies written, '
          '${plan.deleteCopyIds.length} removed, '
          '${plan.updateOwn.length} own subs cleared');

      for (final copy in plan.upsertCopies) {
        await _db.addSubscription(copy);
      }
      for (final id in plan.deleteCopyIds) {
        await _db.deleteSubscription(id);
      }
      remoteDataChangeTicker.value++;
      splitCopiesChanged.value = (
        upserted: plan.upsertCopies.map((s) => s.id).toSet(),
        deleted: plan.deleteCopyIds.toSet(),
      );

      // Remote: my own collection only. Copies are pushed whole (`set`
      // without merge) so a field the owner cleared doesn't linger.
      final col =
          _firestore.collection('users').doc(uid).collection('subscriptions');
      for (final copy in plan.upsertCopies) {
        try {
          await col
              .doc(copy.id)
              .set(copy.toJson())
              .timeout(const Duration(seconds: 10));
          await _ledger.addSynced(uid, [copy.id]);
        } catch (e) {
          debugPrint('Split sync push failed (${copy.id}): $e');
        }
      }
      for (final id in plan.deleteCopyIds) {
        await deleteRemoteSubscription(uid, id);
      }
      for (final sub in plan.updateOwn) {
        try {
          await _removeFormerMembers(uid, sub.id, members);
        } catch (e) {
          debugPrint('Former members not removed (${sub.id}): $e');
          _scheduleSplitRetry(uid, session);
        }
      }
    } catch (e) {
      debugPrint('Split sync error: $e');
    } finally {
      _syncingSplits = false;
      final next = _pendingSplitSync;
      _pendingSplitSync = null;
      if (next != null) {
        unawaited(
          syncSplits(uid, members: next.members, ownerDocs: next.docs),
        );
      }
    }
  }

  Timer? _splitRetryTimer;

  @visibleForTesting
  Duration splitRetryDelay = const Duration(seconds: 45);

  void _scheduleSplitRetry(String uid, int session) {
    if (session != _session) return;
    _splitRetryTimer?.cancel();
    _splitRetryTimer = Timer(splitRetryDelay, () {
      if (session != _session) return;
      unawaited(
        _membersKnown ? _resyncSplits(uid) : syncSplitsIfNotInHousehold(uid),
      );
    });
  }

  /// [syncSplits] with no partner, but only after the server confirms I'm
  /// not in a household: a cached profile without `householdId` (fresh
  /// sign-in, stale cache) must not tear down real splits.
  Future<void> syncSplitsIfNotInHousehold(String uid) async {
    final session = _session;
    try {
      final me = await _firestore
          .collection('users')
          .doc(uid)
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
      if (me.data()?['householdId'] != null) return;
    } catch (e) {
      debugPrint('Split cleanup put off (offline?): $e');
      _scheduleSplitRetry(uid, session);
      return;
    }
    await syncSplits(uid, members: const {});
  }

  /// Dispose household sync — cancel listeners and clear members' data
  void disposeHouseholdSync() {
    for (final l in [
      ..._memberListeners.values,
      ..._memberCategoryListeners.values,
    ]) {
      unawaited(l.cancel());
    }
    _memberListeners.clear();
    _memberCategoryListeners.clear();
    _members = {};
    _membersKnown = false;
    _splitRetryTimer?.cancel();
    _memberDocs.clear();
    _memberVisible.clear();
    _memberCats.clear();
    partnerSubscriptions.value = [];
    memberCategories.value = {};
  }

  /// Backfill householdVisible on existing Firestore docs that may lack the field
  Future<void> _backfillHouseholdVisible(String uid) async {
    try {
      final snapshot = await _firestore
          .collection('users')
          .doc(uid)
          .collection('subscriptions')
          .get();

      final batch = _firestore.batch();
      var count = 0;
      for (final doc in snapshot.docs) {
        if (!doc.data().containsKey('householdVisible')) {
          batch.update(doc.reference, {'householdVisible': true});
          count++;
        }
      }
      if (count > 0) {
        await batch.commit();
        debugPrint('Backfilled householdVisible on $count docs');
      }
    } catch (e) {
      debugPrint('Backfill householdVisible error: $e');
    }
  }

  /// Force re-sync
  Future<void> forceSync(String uid) async {
    // The start failed: a merge alone would leave out the listener.
    if (!_initialized && _currentUid == uid) return initialize(uid);
    syncStatus.value = SyncStatus.syncing;
    try {
      await drainPendingOps(uid);
      await _mergeRemoteData(uid);
      _finishSync(uid);
    } catch (e) {
      debugPrint('Force sync error: $e');
      syncStatus.value = SyncStatus.error;
    }
  }

  /// Dispose listeners on sign-out. Safe to call repeatedly — all operations
  /// are idempotent.
  void dispose() {
    _session++;
    _startRetryTimer?.cancel();
    _startRetryTimer = null;
    unawaited(categorySync.stop());
    _drainRetryTimer?.cancel();
    _drainRetryTimer = null;
    _syncListener?.cancel();
    _syncListener = null;
    disposeHouseholdSync();
    _initialized = false;
    _currentUid = null;
    _accountReadyUid = null;
    _deferredSplitSync = null;
    syncStatus.value = SyncStatus.idle;
    partnerSubscriptions.value = [];
    // Per-session state — clear so a later sign-in under a different uid
    // doesn't see IDs that were deleted by the previous user.
    _locallyDeletedIds.clear();
  }
}
