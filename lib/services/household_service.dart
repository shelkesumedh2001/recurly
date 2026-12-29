import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../models/household.dart';
import '../utils/atomically.dart';
import '../utils/constants.dart';
import '../utils/subscription_merge.dart';
import 'auth_service.dart';
import 'split_service.dart';
import 'sync_service.dart';

/// Service for managing household creation, invites, and membership
class HouseholdService {
  factory HouseholdService() => _instance;
  HouseholdService._internal()
      : _firestore = FirebaseFirestore.instance,
        _ensureProfile = ((uid) => AuthService().ensureProfileFor(uid));

  @visibleForTesting
  HouseholdService.withFirestore(
    this._firestore, {
    Future<void> Function(String uid)? ensureProfile,
  }) : _ensureProfile = ensureProfile ?? ((_) async {});

  static final HouseholdService _instance = HouseholdService._internal();

  final FirebaseFirestore _firestore;
  final Future<void> Function(String uid) _ensureProfile;

  /// Every remote op is capped so a flaky connection surfaces as an error
  /// instead of a spinner that hangs forever (same policy as SyncService).
  static const Duration _opTimeout = Duration(seconds: 10);

  Future<T> _timed<T>(Future<T> future) => future.timeout(_opTimeout);

  /// Make changes that belong together: all of them or none. In a
  /// transaction, as Firestore keeps other writes when there is no
  /// connection, and sends them whenever it is back.
  Future<T> _atomically<T>(TransactionHandler<T> change) =>
      atomically(_firestore, change, limit: _opTimeout);

  DocumentReference<Map<String, dynamic>> _profile(String uid) =>
      _firestore.collection('users').doc(uid);
  DocumentReference<Map<String, dynamic>> _household(String id) =>
      _firestore.collection('households').doc(id);
  DocumentReference<Map<String, dynamic>> _invite(String code) =>
      _firestore.collection('invites').doc(code);

  /// The household in the profile of [uid].
  Future<String?> _householdIdOf(String uid) async =>
      (await _timed(_profile(uid).get())).data()?['householdId'] as String?;

  static List<String> _membersIn(Map<String, dynamic>? household) =>
      (household?['members'] as List<dynamic>?)?.cast<String>() ?? const [];

  /// How [uid] is shown to the rest of the household. From their profile: the
  /// sign-in account can still have an older name.
  Future<String> _memberName(String uid) async {
    final profile = (await _timed(_profile(uid).get())).data();
    return memberNameFor(
      name: profile?['displayName'] as String?,
      email: profile?['email'] as String?,
    );
  }

  /// The name [updateMemberName] is writing, or failed to write. A rejected
  /// write rolls the household snapshot back, which would otherwise trigger
  /// the same write again, endlessly.
  String? _lastMemberNameWrite;

  /// Set [uid]'s own name in the household's member list.
  Future<void> updateMemberName(
    String uid,
    String householdId,
    String name,
  ) async {
    final key = '$householdId/$uid/$name';
    if (_lastMemberNameWrite == key) return;
    _lastMemberNameWrite = key;
    await _timed(_household(householdId).update({'memberNames.$uid': name}));
    // Written. It can be due again: joining enters a name, too.
    if (_lastMemberNameWrite == key) _lastMemberNameWrite = null;
  }

  /// Households are an online feature (invite codes, partner membership).
  /// Without this pre-flight, Firestore's offline persistence QUEUES the
  /// writes and the UI instantly reads them back from the local cache —
  /// the household "succeeds" on screen while offline and only
  /// materializes server-side much later. Force a server round-trip first
  /// so offline attempts fail fast, before anything has changed.
  Future<void> ensureOnline(String uid) async {
    // Fails at once when Firestore knows that it is offline.
    await _timed(_profile(uid).get(const GetOptions(source: Source.server)));
    // It can take a while to notice that, and answers from what it is
    // listening to until then. A transaction always asks the server.
    await _atomically((tx) => tx.get(_profile(uid)));
  }

  /// Create a new household.
  ///
  /// The three writes (household doc, invite lookup, own profile) go
  /// together: a partial failure would otherwise leave an orphaned household
  /// or invite.
  Future<Household> createHousehold(String uid, String name) async {
    await ensureOnline(uid);
    // Both write householdId with update(), which needs the profile doc
    // (missing after an interrupted sign-up).
    await _timed(_ensureProfile(uid));
    final inviteCode = generateInviteCode();
    final householdId = _firestore.collection('households').doc().id;

    final household = Household(
      id: householdId,
      name: name,
      createdBy: uid,
      members: [uid],
      memberNames: {uid: await _memberName(uid)},
      inviteCode: inviteCode,
      inviteExpiry: DateTime.now().add(
        const Duration(hours: AppConstants.inviteCodeExpiryHours),
      ),
      createdAt: DateTime.now(),
    );

    await _atomically((tx) async {
      tx
        ..set(_household(householdId), household.toJson())
        ..set(_invite(inviteCode), {
          'householdId': householdId,
          'createdBy': uid,
          'expiry': household.inviteExpiry!.toUtc().toIso8601String(),
        })
        ..update(_profile(uid), {'householdId': householdId});
    });

    return household;
  }

  /// Generate a 6-character invite code
  String generateInviteCode() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final random = Random.secure();
    return List.generate(
      AppConstants.inviteCodeLength,
      (_) => chars[random.nextInt(chars.length)],
    ).join();
  }

  /// Join a household with an invite code
  Future<Household> joinHousehold(String uid, String code) async {
    await ensureOnline(uid);
    // Both write householdId with update(), which needs the profile doc
    // (missing after an interrupted sign-up).
    await _timed(_ensureProfile(uid));
    final myName = await _memberName(uid);

    return _atomically((tx) async {
      final invite =
          (await tx.get(_invite(code.toUpperCase().trim()))).data();
      if (invite == null) throw Exception('Invalid invite code');
      final expiry = DateTime.parse(invite['expiry'] as String);
      if (DateTime.now().isAfter(expiry)) {
        throw Exception('Invite code has expired');
      }

      final householdId = invite['householdId'] as String;
      final data = (await tx.get(_household(householdId))).data();
      if (data == null) throw Exception('Household not found');
      final household = Household.fromJson({...data, 'id': householdId});

      // Listed, but not according to their profile: joining was cut short.
      final listed = household.members.contains(uid);
      if (!listed &&
          household.members.length >= AppConstants.householdMaxMembers) {
        throw Exception('Household is full');
      }

      final members = [...household.members, if (!listed) uid];
      tx
        ..update(_household(householdId), {
          if (!listed) 'members': members,
          'memberNames.$uid': myName,
        })
        ..update(_profile(uid), {'householdId': householdId});
      return household.copyWith(
        members: members,
        memberNames: {...household.memberNames, uid: myName},
      );
    });
  }

  /// Rename the household. Creator-only — matches the "creator refresh"
  /// Firestore rule (members + createdBy unchanged, other fields free).
  /// The new name reaches the other member through the household stream.
  Future<void> renameHousehold(
    String uid,
    String householdId,
    String newName,
  ) async {
    await ensureOnline(uid);
    final trimmed = newName.trim();
    if (trimmed.isEmpty) throw Exception('Household name cannot be empty');

    await _timed(_household(householdId).update({'name': trimmed}));
  }

  /// Leave a household (for non-creator members)
  Future<void> leaveHousehold(String uid) async {
    await ensureOnline(uid);
    final householdId = await _householdIdOf(uid);
    if (householdId == null) return;

    await _leaveSplits(uid);
    // Clean up only the caller's own split data
    // Partner's device will self-cleanup via householdCleanupProvider
    await cleanupOwnSplitData(uid);

    await _atomically((tx) async {
      final household = _household(householdId);
      final members = _membersIn((await tx.get(household)).data());
      tx.update(_profile(uid), {'householdId': FieldValue.delete()});
      if (!members.contains(uid)) return;
      tx.update(household, {
        'members': [
          for (final member in members)
            if (member != uid) member,
        ],
        'memberNames.$uid': FieldValue.delete(),
      });
    });
  }

  /// Take [householdId] off the profile of [uid] when the household is gone
  /// or no longer lists them. True when that was the case. The answer has to
  /// come from the server: without a connection a household can look as if it
  /// was gone.
  Future<bool> dropStaleMembership(String uid, String householdId) =>
      _atomically((tx) async {
        final profile = (await tx.get(_profile(uid))).data();
        if (profile?['householdId'] != householdId) return false;
        final household = (await tx.get(_household(householdId))).data();
        if (_membersIn(household).contains(uid)) return false;
        tx.update(_profile(uid), {'householdId': FieldValue.delete()});
        return true;
      });

  /// Disband household (creator only)
  Future<void> disbandHousehold(String uid) async {
    await ensureOnline(uid);
    final householdId = await _householdIdOf(uid);
    if (householdId == null) return;

    final household = (await _timed(_household(householdId).get())).data();
    if (household == null) return;
    if (household['createdBy'] != uid) {
      throw Exception('Only the creator can disband the household');
    }

    await _leaveSplits(uid);
    // Clean up only the caller's own split data (we can read our own collections)
    // Partner's device will self-cleanup via householdCleanupProvider
    await cleanupOwnSplitData(uid);

    // Clear householdId for OTHER members first, while the household that
    // allows it is there.
    for (final member in _membersIn(household)) {
      if (member == uid) continue;
      try {
        await _atomically((tx) async {
          tx.update(_profile(member), {'householdId': FieldValue.delete()});
        });
      } on FirebaseException catch (e) {
        // Refused for someone whose profile no longer names this household,
        // as after a disbanding that was cut short. If it still does, their
        // own app clears it once the household is gone.
        if (e.code != 'permission-denied' && e.code != 'not-found') rethrow;
      }
    }

    await _atomically((tx) async {
      final invite = await _findInvite(tx, household['inviteCode']);
      tx
        ..update(_profile(uid), {'householdId': FieldValue.delete()})
        ..delete(_household(householdId));
      if (invite != null) tx.delete(invite);
    });
  }

  /// The invite with this [code], if it is still there: deleting it would be
  /// refused otherwise, and everything that goes with it.
  Future<DocumentReference<Map<String, dynamic>>?> _findInvite(
    Transaction tx,
    Object? code,
  ) async {
    if (code is! String) return null;
    return (await tx.get(_invite(code))).exists ? _invite(code) : null;
  }

  /// Take [uid] off the splits of the others while they are still in reach:
  /// one that kept naming them would be back when they join again. Best
  /// effort, as the owners' devices do that too.
  Future<void> _leaveSplits(String uid) async {
    try {
      await SplitService().leaveAllSplits(uid);
    } catch (e) {
      debugPrint('Splits not left: $e');
    }
  }

  /// Clean up the caller's own split data (Firestore only).
  /// Each user can only read/list their own collections, so we only clean our own.
  /// The partner's device self-cleans via householdCleanupProvider.
  Future<void> cleanupOwnSplitData(String uid) async {
    try {
      final writes = <void Function(WriteBatch)>[];

      // 1. Delete all split_proposals
      final proposals = await _timed(_firestore
          .collection('users')
          .doc(uid)
          .collection('split_proposals')
          .get(),);
      for (final doc in proposals.docs) {
        writes.add((b) => b.delete(doc.reference));
      }

      // 2. Delete reference subscriptions (subs owned by someone else)
      // 3. Clear splitWith on own subscriptions
      final subs = await _timed(_firestore
          .collection('users')
          .doc(uid)
          .collection('subscriptions')
          .get(),);
      // While the others' inboxes are still open to me.
      await SyncService()
          .withdrawProposals(uid, subs.docs.map((d) => d.data()));
      for (final doc in subs.docs) {
        final data = doc.data();
        final ownerUid = data['ownerUid'] as String?;
        if (ownerUid != null && ownerUid != uid) {
          // Reference sub from a split — delete it
          writes.add((b) => b.delete(doc.reference));
        } else {
          // Own subscription — clear splitWith if present
          final splitWith = data['splitWith'] as List<dynamic>?;
          if (splitWith != null && splitWith.isNotEmpty) {
            writes.add((b) => b.update(doc.reference, withoutSplit(data)));
          }
        }
      }

      // Commit in chunks (all writes are to the caller's own docs, so
      // batching changes nothing rule-wise — just makes cleanup atomic
      // per chunk instead of dying halfway through a doc-by-doc loop).
      for (var i = 0; i < writes.length; i += 500) {
        final batch = _firestore.batch();
        for (final apply in writes.skip(i).take(500)) {
          apply(batch);
        }
        await _timed(batch.commit());
      }
    } catch (e) {
      debugPrint('cleanupOwnSplitData error: $e');
    }
  }

  /// Refresh invite code
  Future<String> refreshInviteCode(String uid) async {
    await ensureOnline(uid);
    final householdId = await _householdIdOf(uid);
    if (householdId == null) throw Exception('Not in a household');

    // Generate new code
    final newCode = generateInviteCode();
    final newExpiry = DateTime.now()
        .add(const Duration(hours: AppConstants.inviteCodeExpiryHours))
        .toUtc()
        .toIso8601String();

    await _atomically((tx) async {
      final household = (await tx.get(_household(householdId))).data();
      if (household == null) throw Exception('Household not found');
      if (household['createdBy'] != uid) {
        throw Exception('Only the creator can refresh the invite code');
      }
      final oldInvite = await _findInvite(tx, household['inviteCode']);
      tx
        ..update(_household(householdId), {
          'inviteCode': newCode,
          'inviteExpiry': newExpiry,
        })
        ..set(_invite(newCode), {
          'householdId': householdId,
          'createdBy': uid,
          'expiry': newExpiry,
        });
      if (oldInvite != null) tx.delete(oldInvite);
    });

    return newCode;
  }

  /// Stream household data
  Stream<Household?> listenToHousehold(String householdId) {
    return _firestore
        .collection('households')
        .doc(householdId)
        .snapshots()
        .map((doc) {
      if (!doc.exists) return null;
      return Household.fromJson({...doc.data()!, 'id': doc.id});
    });
  }

  /// Get household by ID
  Future<Household?> getHousehold(String householdId) async {
    final doc = await _timed(
        _firestore.collection('households').doc(householdId).get(),);
    if (!doc.exists) return null;
    return Household.fromJson({...doc.data()!, 'id': doc.id});
  }
}
