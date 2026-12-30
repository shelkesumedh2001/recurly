import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/custom_category.dart';
import '../models/subscription.dart';
import '../models/sync_status.dart';
import '../models/user_profile.dart';
import '../utils/split_copies.dart';
import '../utils/subscription_merge.dart';
import '../utils/sync_time.dart';
import 'account_ledger.dart';
import 'category_sync.dart';
import 'custom_category_service.dart';
import 'database_service.dart';
import 'sync_queue.dart';

/// What a run of [SyncService.syncSplits] goes by.
typedef _SplitSync = ({
  String uid,
  Set<String> members,
  Map<String, List<Subscription>> docs,
});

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
      unawaited(categorySync.start(uid).catchError(
            (Object e) => debugPrint('Category sync start failed: $e'),
          ),);

      // Replay writes queued while offline BEFORE merging: a queued
      // hard-delete must remove the remote doc first, or the merge below
      // would see it as remote-only and resurrect it locally.
      await drainPendingOps(uid);
      if (session != _session) return;

      await _mergeRemoteData(uid);
      if (session != _session) return;
      _accountReadyUid = uid;
      _runDeferredSplitSync();

      // Start listening for remote changes
      _startRemoteListener(uid);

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

  /// Uid whose data has been merged. [syncSplits] waits for that: the merge
  /// would bring back an outdated copy it removed.
  String? _accountReadyUid;
  _SplitSync? _deferredSplitSync;

  /// Make the local data [uid]'s: remove what another account left on this
  /// device, and put [uid] on what was added without an account.
  Future<void> _claimLocalData(String uid) async {
    final previous = _ledger.dataOwner;
    final local = _db.getAllSubscriptions();
    final foreign = switch (previous) {
      null => foreignSubIds(local, uid),
      _ when previous == uid => const <String>[],
      // Even a sub owned by [uid] is that account's copy of it, at that
      // account's share.
      _ => [
          for (final sub in local)
            if (sub.ownerUid != null) sub.id,
        ],
    };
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
      if (kept == null) continue;
      final local = _db.getSubscriptionById(op.subId);
      await _db.updateSubscription(
        mergeVersions(uid: uid, local: local, remote: kept).sub,
      );
    }
    await _ledger.setDataOwner(uid);
  }

  /// Bring together what the user chose to let their household see, for all
  /// subs at once, on this device and [inProfile]. The later choice counts.
  ///
  /// [chosenBefore] is one made before 1.1.0. It counts for new subs if there
  /// is no other, and changes none that are there.
  Future<void> settleSharingChoice(
    String uid,
    SharingChoice? inProfile, {
    bool? chosenBefore,
  }) async {
    final here = _ledger.sharingChoice(uid) ??
        (inProfile == null && chosenBefore != null
            ? (withAll: chosenBefore, at: neverChosen)
            : null);
    final hereAt = here?.at;
    final profileAt = inProfile?.at;
    if (profileAt != null && (hereAt == null || profileAt.isAfter(hereAt))) {
      await _ledger.setSharingChoice(uid, inProfile!);
    } else if (hereAt != null &&
        (profileAt == null || hereAt.isAfter(profileAt))) {
      await _ledger.setSharingChoice(uid, here!);
      unawaited(uploadSharingChoice(uid, here));
    }
  }

  /// The choice sent last. Sending a refused one again each time the profile
  /// comes back without it would never end.
  (String, SharingChoice)? _sentChoice;

  /// Put [choice] into [uid]'s profile. Offline, Firestore keeps it until there
  /// is a connection.
  Future<void> uploadSharingChoice(String uid, SharingChoice choice) async {
    if (_sentChoice == (uid, choice)) return;
    _sentChoice = (uid, choice);
    try {
      await _firestore
          .collection('users')
          .doc(uid)
          .update(UserProfile.withSharing(choice));
    } catch (e) {
      debugPrint('Sharing choice not saved to the profile: $e');
      // No profile yet: it is sent once there is one.
      if (e is FirebaseException && e.code == 'not-found') _sentChoice = null;
    }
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

  /// Bring this device's data and the account's together, see [mergeVersions].
  Future<void> _mergeRemoteData(String uid) async {
    final session = _session;
    _deletedDuringMerge.clear();
    var didWriteHive = false;
    // Before the read: a sub uploaded while it runs is missing from the
    // result, which must not look like a delete.
    final synced = _ledger.syncedIds(uid);
    final before = {for (final sub in _db.getAllSubscriptions()) sub.id: sub};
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

      // A copy that was made again since then is newer than what was read.
      final current = _db.getSubscriptionById(doc.id);
      if (current != null &&
          (current.ownerUid ?? uid) != uid &&
          !identical(current, before[doc.id])) {
        continue;
      }
      final merged = _mergeInto(uid, remoteSub, doc);
      if (merged.changesLocal) {
        await _db.updateSubscription(merged.sub);
        didWriteHive = true;
      }
      if (merged.changesRemote) await pushSubscription(uid, merged.sub);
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
      } else if (wasSynced &&
          !(SyncQueue().opFor(uid, id)?.restored ?? false)) {
        // Permanently deleted on another device while this one was closed.
        await _db.deleteSubscription(sub.id);
        didWriteHive = true;
      } else {
        await pushSubscription(uid, sub);
      }
      if (session != _session) return;
    }

    if (complete) {
      await _ledger.removeSynced(uid, synced.difference(remoteIds));
      await _ledger.addSynced(uid, remoteIds);
      // Every copy that passed for the user's own version is replaced by now.
      await _ledger.setUnverified(const {});
    }
    if (didWriteHive) remoteDataChangeTicker.value++;
  }

  /// What this device's version of a sub and [remote], just read from [doc],
  /// add up to.
  MergedSubscription _mergeInto(
    String uid,
    Subscription remote,
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final local = _db.getSubscriptionById(remote.id);
    return mergeVersions(
      uid: uid,
      local: local,
      remote: remote,
      remoteData: doc.data(),
      forAll: _ledger.sharingChoice(uid),
      // The offline cache can be behind what a transaction left here.
      keepSplit: local != null &&
          doc.metadata.isFromCache &&
          versionTime(local).isAfter(versionTime(remote)),
      mayBeCopy: _ledger.unverified.contains(remote.id),
    );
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

  /// Make sure the server shows the household nothing but split subs, as the
  /// user just chose for all of them. Throws when that can't be confirmed.
  /// Joining a household makes visible subs readable at once, so queued
  /// changes are not enough.
  Future<void> confirmOnlySplitsVisible(String uid) async {
    final visible = await _firestore
        .collection('users')
        .doc(uid)
        .collection('subscriptions')
        .where('householdVisible', isEqualTo: true)
        .get(const GetOptions(source: Source.server))
        .timeout(const Duration(seconds: 10));
    final now = _ledger.sharingChoice(uid)?.at;
    final batch = _firestore.batch();
    var count = 0;
    for (final doc in visible.docs) {
      final data = doc.data();
      final owner = data['ownerUid'];
      if (owner != null && owner != uid) continue;
      final previous = DateTime.tryParse('${data['sharingChosenAt']}');
      batch.update(doc.reference, {
        'householdVisible': (data['splitWith'] as List?)?.isNotEmpty ?? false,
        'sharedWithAll': false,
        'sharingChosenAt':
            userTime(previous: previous, now: now).toUtc().toIso8601String(),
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
        final outdated = <Subscription>[];
        var hasNewSplit = false;
        for (final change in snapshot.docChanges) {
          switch (change.type) {
            case DocumentChangeType.added:
            case DocumentChangeType.modified:
              if (!snapshot.metadata.isFromCache &&
                  !change.doc.metadata.hasPendingWrites) {
                onServer.add(change.doc.id);
              }
              if (deleting.contains(change.doc.id)) break;
              // Back again, so the next time it goes is not that delete.
              _locallyDeletedIds.remove(change.doc.id);
              final remoteSub = _parse(change.doc);
              if (remoteSub != null) {
                final before = _db.getSubscriptionById(change.doc.id);
                final merged = _mergeInto(uid, remoteSub, change.doc);
                if (merged.changesLocal) {
                  _db.updateSubscription(merged.sub);
                  didWriteHive = true;
                  hasNewSplit |= _hasNewSplit(merged.sub, before);
                }
                // Mostly a split that ended: the member who left can't hide
                // the sub again.
                if (merged.changesRemote &&
                    onServer.contains(change.doc.id) &&
                    SyncQueue().opFor(uid, change.doc.id) == null) {
                  outdated.add(merged.sub);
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
              // Restored here, which the account hasn't heard of yet.
              if (SyncQueue().opFor(uid, change.doc.id)?.restored ?? false) {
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
        if (didWriteHive) remoteDataChangeTicker.value++;
        for (final sub in outdated) {
          unawaited(pushSubscription(uid, sub));
        }
        if (hasNewSplit) _recheckSplits(uid);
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

  /// What is being uploaded or deleted right now, by [PendingSyncOp.key].
  final Set<dynamic> _sending = {};

  /// Push a single subscription to Firestore. It stays in the [SyncQueue]
  /// until that worked.
  Future<void> pushSubscription(String uid, Subscription sub) async {
    final op = await SyncQueue().enqueuePush(uid, sub.id);
    await _send(op, () async {
      // Deleted meanwhile, here or on another device.
      if (_db.getSubscriptionById(sub.id) == null) return;
      await _pushToRemote(uid, sub);
    });
  }

  /// Carry out [op], which was just queued, with [write]. On failure (usually
  /// offline) it is left to [drainPendingOps].
  Future<void> _send(PendingSyncOp op, Future<void> Function() write) async {
    final session = _session;
    _sending.add(op.key);
    try {
      await write();
      await SyncQueue().remove(op);
    } catch (e) {
      debugPrint('Sync write failed (${op.op} ${op.subId}): $e');
      if (session != _session) return;
      _handleSyncError(e);
      _scheduleDrainRetry(op.uid);
      return;
    } finally {
      _sending.remove(op.key);
    }
    if (session != _session) return;
    if (syncStatus.value == SyncStatus.offline) {
      syncStatus.value = SyncStatus.synced;
    }
    // This write got through — flush anything still queued.
    unawaited(drainPendingOps(op.uid));
  }

  /// Bring [sub] and the account's version together, see [mergeVersions], and
  /// leave the result in both places. When the account's was permanently
  /// deleted on another device, the local one goes as well.
  ///
  /// The people in [former] are taken off its split.
  ///
  /// A transaction, as it fails offline. A plain write would sit in
  /// Firestore's own queue and overwrite newer data later, unchecked.
  Future<void> _pushToRemote(
    String uid,
    Subscription sub, {
    Set<String> former = const {},
  }) async {
    // The stored object can change while this waits.
    final local = sub.copyWith(ownerUid: sub.ownerUid ?? uid);
    final wasSynced = _ledger.syncedIds(uid).contains(sub.id) &&
        !(SyncQueue().opFor(uid, sub.id)?.restored ?? false);
    final mayBeCopy = _ledger.unverified.contains(sub.id);
    final ref = _firestore
        .collection('users')
        .doc(uid)
        .collection('subscriptions')
        .doc(sub.id);

    // Null: deleted.
    final result = await _firestore.runTransaction<Subscription?>((tx) async {
      final doc = await tx.get(ref);
      if (!doc.exists && wasSynced) return null;
      final remote = doc.exists ? _parse(doc) : null;
      if (remote == null) {
        // Not in the account yet, so it can't be split. The household can see
        // it from here on: what was last chosen for all subs counts, even if
        // this device hasn't heard of it.
        var sharing = local.sharing;
        if (local.ownerUid == uid) {
          final user = await tx.get(_firestore.collection('users').doc(uid));
          for (final forAll in [
            _ledger.sharingChoice(uid),
            UserProfile.sharingIn(user.data()),
          ].nonNulls) {
            sharing = laterChoice(forAll, sharing);
          }
        }
        final first = local.copyWith(clearSplitWith: true, sharing: sharing);
        tx.set(ref, first.toJson(), SetOptions(merge: true));
        return first;
      }
      final merged = mergeVersions(
        uid: uid,
        local: local,
        remote: remote,
        remoteData: doc.data(),
        former: former,
        mayBeCopy: mayBeCopy,
      );
      if (!merged.changesRemote) return merged.sub;
      tx.set(ref, merged.upload.toJson(), SetOptions(merge: true));
      return merged.upload;
    }).timeout(const Duration(seconds: 10));

    if (_currentUid == null || _currentUid == uid) {
      if (result == null) {
        await _dropDeleted(local);
      } else {
        await takeOver(uid, result, since: local, mayBeCopy: mayBeCopy);
      }
    }
    if (result == null) {
      await _ledger.removeSynced(uid, [sub.id]);
    } else {
      await _ledger.addSynced(uid, [sub.id]);
    }
    if (mayBeCopy) {
      await _ledger.setUnverified(_ledger.unverified..remove(sub.id));
    }
  }

  /// Remove a sub that is gone from the account, unless it was changed here
  /// after [local] was sent.
  Future<void> _dropDeleted(Subscription local) async {
    final current = _db.getSubscriptionById(local.id);
    if (current == null || versionTime(current).isAfter(versionTime(local))) {
      return;
    }
    await _db.deleteSubscription(local.id);
    remoteDataChangeTicker.value++;
  }

  /// Bring this device up to date with [account], the version a transaction
  /// left in the account.
  ///
  /// [since]: this device's version when that began. If its split was replaced
  /// meanwhile, the listener has something newer already.
  Future<void> takeOver(
    String uid,
    Subscription account, {
    required Subscription since,
    bool mayBeCopy = false,
  }) async {
    final current = _db.getSubscriptionById(account.id);
    if (current == null) return;
    // A copy that was made again meanwhile.
    if ((current.ownerUid ?? uid) != uid && copyDiffers(current, since)) return;
    final merged = mergeVersions(
      uid: uid,
      local: current,
      remote: account,
      keepSplit: !sameSplit(current.splitWith, since.splitWith),
      mayBeCopy: mayBeCopy,
    );
    if (!merged.changesLocal) return;
    await _db.updateSubscription(merged.sub);
    if (_hasNewSplit(merged.sub, since)) _recheckSplits(uid);
    remoteDataChangeTicker.value++;
  }

  /// Whether [sub] is split in another way than [before], with someone who
  /// isn't in the household as far as this device knows.
  bool _hasNewSplit(Subscription sub, Subscription? before) =>
      sub.isSplit &&
      !sameSplit(sub.splitWith, before?.splitWith) &&
      sub.splitWith!.any((e) => !_members.contains(e['uid']));

  /// The household may have changed since a split was made elsewhere.
  void _recheckSplits(String uid) => unawaited(
        _membersKnown ? _resyncSplits(uid) : syncSplitsIfNotInHousehold(uid),
      );

  /// Delete a subscription from Firestore. That stays in the [SyncQueue] until
  /// it worked.
  Future<void> deleteRemoteSubscription(String uid, String subId) async =>
      _sendDelete(await _queueDelete(uid, subId));

  /// Note that [subId] has to go from the account. When this is called in the
  /// same step as the local delete, the listener can't bring it back between
  /// the two.
  Future<PendingSyncOp> _queueDelete(String uid, String subId) {
    _markLocallyDeleted(subId);
    return SyncQueue().enqueueDelete(uid, subId);
  }

  Future<void> _sendDelete(PendingSyncOp op) =>
      _send(op, () => _deleteFromRemote(op.uid, op.subId));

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
      if (onlyMissing && _db.getSubscriptionById(doc.id) != null) continue;
      final merged = _mergeInto(uid, remote, doc);
      if (merged.changesLocal) await _db.updateSubscription(merged.sub);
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
      final free = sub.isSplit
          ? sub.copyWith(clearSplitWith: true, updatedAt: DateTime.now())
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

  /// Asked for while the queue is being replayed: that run may have passed
  /// what was queued since.
  bool _drainAgain = false;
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
    if (queue.isEmpty) return;
    if (_drainingSession == session) {
      _drainAgain = true;
      return;
    }
    _drainingSession = session;
    try {
      do {
        _drainAgain = false;
        if (!await _replayQueue(uid, session)) return;
      } while (_drainAgain);
      _drainRetryTimer?.cancel();
      if (syncStatus.value == SyncStatus.offline) {
        syncStatus.value = SyncStatus.synced;
      }
    } finally {
      if (_drainingSession == session) _drainingSession = null;
    }
  }

  /// Replay what is queued right now. False when that was cut short.
  Future<bool> _replayQueue(String uid, int session) async {
    final queue = SyncQueue();
    for (final op in queue.opsForUser(uid)) {
      // The local data may be another account's by now.
      if (session != _session) return false;
      // Uploaded, deleted or changed again while others were replayed.
      if (!queue.isCurrent(op) || _sending.contains(op.key)) continue;
      try {
        if (op.op == SyncQueue.opDelete) {
          // Re-mark: the original mark may have been evicted from the
          // capped set while this op sat in the queue.
          _markLocallyDeleted(op.subId);
          await _deleteFromRemote(uid, op.subId);
        } else {
          final sub = _db.getSubscriptionById(op.subId) ?? _keptData(op);
          if (sub != null) await _pushToRemote(uid, sub);
        }
        await queue.remove(op);
      } catch (e) {
        debugPrint('Drain pending op failed (${op.op} ${op.subId}): $e');
        if (session != _session) return false;
        _handleSyncError(e);
        _scheduleDrainRetry(uid);
        return false;
      }
    }
    return session == _session;
  }

  /// Status at the end of a full sync: synced, unless changes are still
  /// waiting to upload. Offline, Firestore answers the reads from its cache,
  /// so getting this far doesn't mean the server was reached.
  void _finishSync(String uid) {
    final waiting = SyncQueue().opsForUser(uid);
    if (waiting.every((op) => _sending.contains(op.key))) {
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
    final run = ++_householdRun;
    _householdRetryTimer?.cancel();
    try {
      // Server read: the member list decides which splits get torn down,
      // so a stale cached member list must not be trusted.
      final householdDoc = await _firestore
          .collection('households')
          .doc(householdId)
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
      if (run != _householdRun || !householdDoc.exists) return;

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
      if (run != _householdRun) return;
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
            final all = [
              for (final doc in snapshot.docs)
                if (_parse(doc) case final sub?) sub,
            ];
            // Their own, live subs only: soft-deleted ones and their copies
            // of other people's subs don't belong in household views.
            _memberVisible[member] = [
              for (final sub in all)
                // One they hid: their app hasn't corrected the document yet.
                if (sub.deletedAt == null &&
                    sub.householdVisible &&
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
      // Offline: nothing else would start it once there is a connection.
      if (run != _householdRun) return;
      _householdRetryTimer = Timer(
        splitRetryDelay,
        () => initializeHouseholdSync(uid, householdId),
      );
    }
  }

  /// Goes up with every start and stop of the household sync. See [_session].
  int _householdRun = 0;
  Timer? _householdRetryTimer;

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
  _SplitSync? _pendingSplitSync;

  /// Bring my split data in line with the household (see [planSplitSync]):
  /// copies follow the owner's docs, splits with an ex-partner go.
  Future<void> syncSplits(
    String uid, {
    required Set<String> members,
    Map<String, List<Subscription>> ownerDocs = const {},
  }) async {
    if (_accountReadyUid != uid) {
      _deferredSplitSync = (uid: uid, members: members, docs: ownerDocs);
      return;
    }
    if (_syncingSplits) {
      // Coalesce: run once more with the latest input when this finishes.
      _pendingSplitSync = (uid: uid, members: members, docs: ownerDocs);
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

      // Without a pause in between: it can't end up among the data of an
      // account that signs in meanwhile, nor can the listener bring back what
      // is deleted.
      final deletes = [
        for (final id in plan.deleteCopyIds) _queueDelete(uid, id),
      ];
      await Future.wait([
        for (final copy in plan.upsertCopies) _db.addSubscription(copy),
        for (final id in plan.deleteCopyIds) _db.deleteSubscription(id),
        SyncQueue()
            .cancelDeletes(uid, {for (final c in plan.upsertCopies) c.id}),
        ...deletes,
      ]);
      if (session != _session) return;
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
        if (session != _session) return;
      }
      for (final op in await Future.wait(deletes)) {
        await _sendDelete(op);
        if (session != _session) return;
      }
      try {
        await _removeFormerMembers(uid, plan.updateOwn);
      } catch (e) {
        debugPrint('Former members not removed: $e');
        _scheduleSplitRetry(uid, session);
      }
    } catch (e) {
      debugPrint('Split sync error: $e');
    } finally {
      _syncingSplits = false;
      final next = _pendingSplitSync;
      _pendingSplitSync = null;
      if (next != null) {
        unawaited(
          syncSplits(next.uid, members: next.members, ownerDocs: next.docs),
        );
      }
    }
  }

  /// Take the people who left the household off the split of [subs]. Fails
  /// offline.
  ///
  /// Who that is, the server says: someone new here may have joined just now
  /// and been offered a share on another device. Reading it after the splits
  /// were made rules that out.
  Future<void> _removeFormerMembers(
    String uid,
    List<Subscription> subs,
  ) async {
    if (subs.isEmpty) return;
    const limit = Duration(seconds: 10);
    const server = GetOptions(source: Source.server);
    final me =
        await _firestore.collection('users').doc(uid).get(server).timeout(limit);
    final id = me.data()?['householdId'] as String?;
    final household = id == null
        ? null
        : await _firestore
            .collection('households')
            .doc(id)
            .get(server)
            .timeout(limit);
    final members = household?.data()?['members'] as List<dynamic>?;
    for (final sub in subs) {
      final former = {
        for (final e in sub.splitWith ?? const <Map<String, dynamic>>[])
          if (!(members ?? const <dynamic>[]).contains(e['uid']))
            e['uid'] as String,
      };
      if (former.isNotEmpty) await _pushToRemote(uid, sub, former: former);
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
    _householdRun++;
    _householdRetryTimer?.cancel();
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
    _sentChoice = null;
    _accountReadyUid = null;
    _deferredSplitSync = null;
    syncStatus.value = SyncStatus.idle;
    partnerSubscriptions.value = [];
    // Per-session state — clear so a later sign-in under a different uid
    // doesn't see IDs that were deleted by the previous user.
    _locallyDeletedIds.clear();
  }
}
