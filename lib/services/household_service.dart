import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import '../models/household.dart';
import '../utils/constants.dart';
import '../utils/subscription_merge.dart';
import 'auth_service.dart';
import 'split_service.dart';
import 'sync_service.dart';

/// Service for managing household creation, invites, and membership
class HouseholdService {
  factory HouseholdService() => _instance;
  HouseholdService._internal() : _firestore = FirebaseFirestore.instance;

  @visibleForTesting
  HouseholdService.withFirestore(this._firestore);

  static final HouseholdService _instance = HouseholdService._internal();

  final FirebaseFirestore _firestore;

  /// Every remote op is capped so a flaky connection surfaces as an error
  /// instead of a spinner that hangs forever (same policy as SyncService).
  static const Duration _opTimeout = Duration(seconds: 10);

  Future<T> _timed<T>(Future<T> future) => future.timeout(_opTimeout);

  /// How the signed-in user is shown to the rest of the household.
  String _myName() {
    final user = FirebaseAuth.instance.currentUser;
    return memberNameFor(name: user?.displayName, email: user?.email);
  }

  /// The last name [updateMemberName] tried to write. A rejected write
  /// rolls the household snapshot back, which would otherwise trigger the
  /// same write again, endlessly.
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
    await _timed(_firestore.collection('households').doc(householdId).update({
      'memberNames.$uid': name,
    }),);
  }

  /// Households are an online feature (invite codes, partner membership).
  /// Without this pre-flight, Firestore's offline persistence QUEUES the
  /// writes and the UI instantly reads them back from the local cache —
  /// the household "succeeds" on screen while offline and only
  /// materializes server-side much later. Force a server round-trip first
  /// so offline attempts fail fast with a clear message instead.
  Future<void> _ensureOnline(String uid) async {
    try {
      await _timed(
        _firestore
            .collection('users')
            .doc(uid)
            .get(const GetOptions(source: Source.server)),
      );
    } catch (_) {
      throw Exception(
        'No internet connection — household changes need you online.',
      );
    }
  }

  /// Create a new household.
  ///
  /// The three writes (household doc, invite lookup, own profile) commit
  /// as one batch — all are self-authorized, and a partial failure would
  /// otherwise leave an orphaned household or invite.
  Future<Household> createHousehold(String uid, String name) async {
    await _ensureOnline(uid);
    // Both write householdId with update(), which needs the profile doc
    // (missing after an interrupted sign-up).
    await _timed(AuthService().ensureProfileFor(uid));
    final inviteCode = generateInviteCode();
    final householdId = _firestore.collection('households').doc().id;

    final household = Household(
      id: householdId,
      name: name,
      createdBy: uid,
      members: [uid],
      memberNames: {uid: _myName()},
      inviteCode: inviteCode,
      inviteExpiry: DateTime.now().add(
        const Duration(hours: AppConstants.inviteCodeExpiryHours),
      ),
      createdAt: DateTime.now(),
    );

    final batch = _firestore.batch()
      ..set(
        _firestore.collection('households').doc(householdId),
        household.toJson(),
      )
      ..set(_firestore.collection('invites').doc(inviteCode), {
        'householdId': householdId,
        'createdBy': uid,
        'expiry': household.inviteExpiry!.toUtc().toIso8601String(),
      })
      ..update(_firestore.collection('users').doc(uid), {
        'householdId': householdId,
      });
    await _timed(batch.commit());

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
    await _ensureOnline(uid);
    // Both write householdId with update(), which needs the profile doc
    // (missing after an interrupted sign-up).
    await _timed(AuthService().ensureProfileFor(uid));
    final codeUpper = code.toUpperCase().trim();

    // Look up invite code
    final inviteDoc =
        await _timed(_firestore.collection('invites').doc(codeUpper).get());
    if (!inviteDoc.exists) {
      throw Exception('Invalid invite code');
    }

    final inviteData = inviteDoc.data()!;
    final expiry = DateTime.parse(inviteData['expiry'] as String);
    if (DateTime.now().isAfter(expiry)) {
      throw Exception('Invite code has expired');
    }

    final householdId = inviteData['householdId'] as String;

    // Get household
    final householdDoc = await _timed(
        _firestore.collection('households').doc(householdId).get(),);
    if (!householdDoc.exists) {
      throw Exception('Household not found');
    }

    final household = Household.fromJson(
        {...householdDoc.data()!, 'id': householdId},);

    // Check max members
    if (household.members.length >= AppConstants.householdMaxMembers) {
      throw Exception('Household is full');
    }

    // Check not already a member
    if (household.members.contains(uid)) {
      throw Exception('You are already in this household');
    }

    // Add member
    final updatedMembers = [...household.members, uid];
    final myName = _myName();
    await _timed(_firestore.collection('households').doc(householdId).update({
      'members': updatedMembers,
      'memberNames.$uid': myName,
    }),);

    // Update user's householdId
    await _timed(_firestore.collection('users').doc(uid).update({
      'householdId': householdId,
    }),);

    return household.copyWith(
      members: updatedMembers,
      memberNames: {...household.memberNames, uid: myName},
    );
  }

  /// Rename the household. Creator-only — matches the "creator refresh"
  /// Firestore rule (members + createdBy unchanged, other fields free).
  /// The new name reaches the other member through the household stream.
  Future<void> renameHousehold(
    String uid,
    String householdId,
    String newName,
  ) async {
    await _ensureOnline(uid);
    final trimmed = newName.trim();
    if (trimmed.isEmpty) throw Exception('Household name cannot be empty');

    await _timed(_firestore.collection('households').doc(householdId).update({
      'name': trimmed,
    }),);
  }

  /// Leave a household (for non-creator members)
  Future<void> leaveHousehold(String uid) async {
    final userDoc =
        await _timed(_firestore.collection('users').doc(uid).get());
    final householdId = userDoc.data()?['householdId'] as String?;
    if (householdId == null) return;

    final householdDoc = await _timed(
        _firestore.collection('households').doc(householdId).get(),);
    if (!householdDoc.exists) return;

    final members = (householdDoc.data()?['members'] as List<dynamic>?)
            ?.cast<String>() ??
        [];

    await _leaveSplits(uid);
    // Clean up only the caller's own split data
    // Partner's device will self-cleanup via householdCleanupProvider
    await cleanupOwnSplitData(uid);

    members.remove(uid);

    await _timed(_firestore.collection('households').doc(householdId).update({
      'members': members,
      'memberNames.$uid': FieldValue.delete(),
    }),);

    await _timed(_firestore.collection('users').doc(uid).update({
      'householdId': FieldValue.delete(),
    }),);
  }

  /// Disband household (creator only)
  Future<void> disbandHousehold(String uid) async {
    final userDoc =
        await _timed(_firestore.collection('users').doc(uid).get());
    final householdId = userDoc.data()?['householdId'] as String?;
    if (householdId == null) return;

    final householdDoc = await _timed(
        _firestore.collection('households').doc(householdId).get(),);
    if (!householdDoc.exists) return;

    final data = householdDoc.data()!;
    if (data['createdBy'] != uid) {
      throw Exception('Only the creator can disband the household');
    }

    final members =
        (data['members'] as List<dynamic>?)?.cast<String>() ?? [];

    await _leaveSplits(uid);
    // Clean up only the caller's own split data (we can read our own collections)
    // Partner's device will self-cleanup via householdCleanupProvider
    await cleanupOwnSplitData(uid);

    // Clear householdId for OTHER members first (so isHouseholdMember check passes)
    for (final memberId in members) {
      if (memberId != uid) {
        await _timed(_firestore.collection('users').doc(memberId).update({
          'householdId': FieldValue.delete(),
        }),);
      }
    }

    // Clear creator's own householdId last
    await _timed(_firestore.collection('users').doc(uid).update({
      'householdId': FieldValue.delete(),
    }),);

    // Delete invite code
    final inviteCode = data['inviteCode'] as String?;
    if (inviteCode != null) {
      await _timed(
          _firestore.collection('invites').doc(inviteCode).delete(),);
    }

    // Delete household
    await _timed(
        _firestore.collection('households').doc(householdId).delete(),);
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
    await _ensureOnline(uid);
    final userDoc =
        await _timed(_firestore.collection('users').doc(uid).get());
    final householdId = userDoc.data()?['householdId'] as String?;
    if (householdId == null) throw Exception('Not in a household');

    final householdDoc = await _timed(
        _firestore.collection('households').doc(householdId).get(),);
    if (!householdDoc.exists) throw Exception('Household not found');
    if (householdDoc.data()?['createdBy'] != uid) {
      throw Exception('Only the creator can refresh the invite code');
    }

    // Delete old invite
    final oldCode = householdDoc.data()?['inviteCode'] as String?;
    if (oldCode != null) {
      await _timed(_firestore.collection('invites').doc(oldCode).delete());
    }

    // Generate new code
    final newCode = generateInviteCode();
    final newExpiry = DateTime.now().add(
      const Duration(hours: AppConstants.inviteCodeExpiryHours),
    );

    await _timed(_firestore.collection('households').doc(householdId).update({
      'inviteCode': newCode,
      'inviteExpiry': newExpiry.toUtc().toIso8601String(),
    }),);

    await _timed(_firestore.collection('invites').doc(newCode).set({
      'householdId': householdId,
      'createdBy': uid,
      'expiry': newExpiry.toUtc().toIso8601String(),
    }),);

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
