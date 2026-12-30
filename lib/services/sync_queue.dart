import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../utils/constants.dart';

/// A single queued sync write that hasn't reached Firestore yet.
class PendingSyncOp {
  PendingSyncOp({
    required this.subId,
    required this.uid,
    required this.op,
    required this.queuedAt,
    this.data,
    this.restored = false,
    required this.key,
  });

  final String subId;
  final String uid;

  /// [SyncQueue.opPush] or [SyncQueue.opDelete].
  final String op;
  final DateTime queuedAt;

  /// The sub itself, for a push whose local copy was removed because another
  /// account signed in on this device. Null otherwise: the local copy counts.
  final Map<String, dynamic>? data;

  /// Whether this puts back a sub on purpose, so that it counts even if the
  /// account's was permanently deleted.
  final bool restored;

  /// Where the op is stored.
  final dynamic key;
}

/// Persistent queue of sync writes that haven't reached Firestore yet.
///
/// Every write is noted here before it is tried and removed once it worked, so
/// none is lost when the device is offline, the app gets closed meanwhile, or
/// another account signs in.
///
/// Ops are keyed by account and subscription id so they coalesce: only the
/// latest op per sub survives, which matches last-write-wins sync semantics (a
/// "delete forever" queued after a soft-delete push replaces it, etc.).
/// Push ops don't store a payload — the current local sub is read from
/// Hive at drain time, so a replayed push can never resurrect stale data.
///
/// Each op is tagged with the uid it was queued under; [opsForUser] only
/// returns ops for the signed-in user, so an account switch can't replay
/// one user's writes into another user's collection.
class SyncQueue {
  /// Binds to the box opened by DatabaseService.initialize().
  factory SyncQueue() =>
      _instance ??= SyncQueue.withBox(Hive.box<dynamic>(AppConstants.syncQueueBox));

  /// Direct construction for tests (with an optional fake clock).
  SyncQueue.withBox(this._box, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  static SyncQueue? _instance;

  /// Test-only: replace (or clear) the singleton the `SyncQueue()` factory
  /// hands out, so services under test use a temp-dir box.
  @visibleForTesting
  // ignore: use_setters_to_change_properties
  static void debugSetInstance(SyncQueue? instance) {
    _instance = instance;
  }

  final Box<dynamic> _box;
  final DateTime Function() _clock;

  static const String opPush = 'push';
  static const String opDelete = 'delete';

  bool get isEmpty => _box.isEmpty;

  int get length => _box.length;

  /// Queue a push of the sub's current local state. [data] keeps that state
  /// for when the local copy may be gone by then. [restored]: see
  /// [PendingSyncOp.restored]; it also covers changes made before the upload.
  Future<PendingSyncOp> enqueuePush(
    String uid,
    String subId, {
    Map<String, dynamic>? data,
    bool restored = false,
  }) =>
      _enqueue(
        uid,
        subId,
        opPush,
        data: data,
        restored: restored || (opFor(uid, subId)?.restored ?? false),
      );

  /// Queue a remote hard-delete.
  Future<PendingSyncOp> enqueueDelete(String uid, String subId) =>
      _enqueue(uid, subId, opDelete);

  Future<PendingSyncOp> _enqueue(
    String uid,
    String subId,
    String op, {
    Map<String, dynamic>? data,
    bool restored = false,
  }) async {
    final key = '$uid/$subId';
    final queuedAt = _clock();
    // Before anything is awaited: callers rely on it being noted at once.
    final stored = _box.put(key, {
      'uid': uid,
      'subId': subId,
      'op': op,
      'queuedAt': queuedAt.toIso8601String(),
      if (data != null) 'data': data,
      if (restored) 'restored': true,
    });
    // Before 1.1.0 the key was the subscription id alone.
    final old = _box.get(subId);
    if (old is Map && old['uid'] == uid) await _box.delete(subId);
    await stored;
    return PendingSyncOp(
      key: key,
      uid: uid,
      subId: subId,
      op: op,
      queuedAt: queuedAt,
      data: data,
      restored: restored,
    );
  }

  /// Pending ops for [uid], oldest first.
  List<PendingSyncOp> opsForUser(String uid) =>
      _allOps().where((op) => op.uid == uid).toList();

  /// Remove [op] after it has been replayed. A newer op queued for the same
  /// sub in the meantime stays.
  Future<void> remove(PendingSyncOp op) async {
    if (isCurrent(op)) await _box.delete(op.key);
  }

  /// Whether [op] is still waiting, and not replaced by a newer one.
  bool isCurrent(PendingSyncOp op) {
    final raw = _box.get(op.key);
    return raw is Map &&
        raw['queuedAt'] == op.queuedAt.toIso8601String() &&
        raw['op'] == op.op;
  }

  /// Drop the uploads waiting for [uid], but not the deletes.
  Future<void> cancelPushes(String uid) async {
    for (final op in opsForUser(uid)) {
      if (op.op == opPush) await _box.delete(op.key);
    }
  }

  /// Drop everything queued for [uid].
  Future<void> removeAllFor(String uid) async {
    for (final op in opsForUser(uid)) {
      await _box.delete(op.key);
    }
  }

  /// Keep the current state of the subs that other accounts than [uid] still
  /// have to upload, before their local copies are removed. [dataOf] returns
  /// a sub's JSON, or null when it isn't on this device.
  Future<void> keepDataOfOthers(
    String uid,
    Map<String, dynamic>? Function(String subId) dataOf,
  ) async {
    for (final op in _allOps()) {
      if (op.uid == uid || op.op != opPush || op.data != null) continue;
      final data = dataOf(op.subId);
      final raw = _box.get(op.key);
      if (data == null || raw is! Map) continue;
      await _box.put(op.key, {...raw, 'data': data});
    }
  }

  /// The op waiting for [subId], or null.
  PendingSyncOp? opFor(String uid, String subId) =>
      opsForUser(uid).where((op) => op.subId == subId).lastOrNull;

  /// Forget the permanent deletes waiting for [subIds]: they were restored.
  Future<void> cancelDeletes(String uid, Set<String> subIds) async {
    for (final op in opsForUser(uid)) {
      if (op.op == opDelete && subIds.contains(op.subId)) {
        await _box.delete(op.key);
      }
    }
  }

  List<PendingSyncOp> _allOps() {
    final ops = <PendingSyncOp>[];
    for (final key in _box.keys) {
      final raw = _box.get(key);
      if (raw is! Map) continue;
      ops.add(
        PendingSyncOp(
          key: key,
          subId: raw['subId'] as String? ?? key as String,
          uid: raw['uid'] as String? ?? '',
          op: raw['op'] as String? ?? opPush,
          queuedAt:
              DateTime.tryParse(raw['queuedAt'] as String? ?? '') ?? _clock(),
          data: (raw['data'] as Map?)?.cast<String, dynamic>(),
          restored: raw['restored'] == true,
        ),
      );
    }
    ops.sort((a, b) => a.queuedAt.compareTo(b.queuedAt));
    return ops;
  }
}
