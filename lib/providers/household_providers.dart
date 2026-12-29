import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/household.dart';
import '../services/account_ledger.dart';
import '../services/household_service.dart';
import '../services/sync_service.dart';
import 'auth_providers.dart';
import 'preferences_providers.dart';

/// Provider for the household service singleton
final householdServiceProvider = Provider<HouseholdService>((ref) {
  return HouseholdService();
});

/// Stream provider for the current household
final currentHouseholdProvider = StreamProvider<Household?>((ref) {
  final profile = ref.watch(currentUserProfileProvider).value;
  if (profile == null || profile.householdId == null) {
    return Stream.value(null);
  }
  final householdService = ref.watch(householdServiceProvider);
  return householdService.listenToHousehold(profile.householdId!);
});

/// Provider for household members list
final householdMembersProvider = Provider<List<String>>((ref) {
  final household = ref.watch(currentHouseholdProvider).value;
  return household?.members ?? [];
});

/// How a household member is named in the UI: in a two-person household
/// the user's own label for their partner wins when they set one (the
/// pre-1.0.6 "Partner" rename); otherwise the name the member gave on
/// joining, else "Partner" / "Member".
final memberNameProvider = Provider<String Function(String? uid)>((ref) {
  final household = ref.watch(currentHouseholdProvider).value;
  final label = ref.watch(partnerLabelProvider);
  final names = household?.memberNames ?? const <String, String>{};
  final pair = (household?.members.length ?? 2) <= 2;
  return (uid) {
    final named = AccountLedger().namedMember;
    final isTheirs =
        named == null || uid == named || (uid == null && named.isNotEmpty);
    if (pair && isTheirs && label != 'Partner') return label;
    final name = uid == null ? null : names[uid];
    if (name != null && name.trim().isNotEmpty) return name;
    return pair ? 'Partner' : 'Member';
  };
});

/// The other members, as one label: their name when there's one other
/// person, "Others" when there are more.
final othersLabelProvider = Provider<String>((ref) {
  final members = ref.watch(householdMembersProvider);
  final me = ref.watch(currentFirebaseUserProvider)?.uid;
  final others = members.where((m) => m != me).toList();
  if (others.length > 1) return 'Others';
  return ref.watch(memberNameProvider)(others.isEmpty ? null : others.first);
});

/// Provider for whether user is in a household
final isInHouseholdProvider = Provider<bool>((ref) {
  final profile = ref.watch(currentUserProfileProvider).value;
  return profile?.householdId != null;
});

/// Provider for whether user is the household creator
final isHouseholdCreatorProvider = Provider<bool>((ref) {
  final household = ref.watch(currentHouseholdProvider).value;
  final user = ref.watch(currentFirebaseUserProvider);
  if (household == null || user == null) return false;
  return household.createdBy == user.uid;
});

/// Keeps the user's name in the household's member list in line with their
/// profile. Names are written when someone creates or joins a household, so
/// one set or changed later has to be passed on.
final memberNameSyncProvider = Provider<void>((ref) {
  final uid = ref.watch(currentFirebaseUserProvider)?.uid;
  final profile = ref.watch(currentUserProfileProvider).value;
  final household = ref.watch(currentHouseholdProvider).value;
  if (uid == null || profile == null) return;
  // A name from a version that didn't note whom it is for, and whoever that
  // was has gone: not for the next one who joins.
  final alone = profile.householdId == null ||
      (household != null &&
          household.id == profile.householdId &&
          household.members.length == 1 &&
          household.members.single == uid);
  if (profile.uid == uid &&
      alone &&
      ref.read(partnerLabelProvider) != 'Partner' &&
      AccountLedger().namedMember == null) {
    unawaited(AccountLedger().setNamedMember(''));
  }
  if (household == null) return;
  if (profile.uid != uid || profile.householdId != household.id) return;
  if (!household.members.contains(uid)) return;

  // The user's own name for the other one, from a version that didn't note
  // whom it is for: the one who is here now.
  if (household.members.length == 2 &&
      ref.read(partnerLabelProvider) != 'Partner' &&
      AccountLedger().namedMember == null) {
    final other = household.members.firstWhere((member) => member != uid);
    unawaited(AccountLedger().setNamedMember(other));
  }

  final name = memberNameFor(name: profile.displayName, email: profile.email);
  if (household.memberNames[uid] == name) return;

  ref
      .read(householdServiceProvider)
      .updateMemberName(uid, household.id, name)
      .catchError((Object e) => debugPrint('Member name update failed: $e'));
});

/// How long to wait before looking again whether a household still stands.
@visibleForTesting
final householdRetryDelayProvider =
    Provider<Duration>((ref) => const Duration(seconds: 45));

/// Self-cleanup: when the profile names a household that is gone, or that
/// doesn't list the user any more, take it off the profile and end the splits.
/// The change to the profile also stops the household sync.
final householdCleanupProvider = Provider<void>((ref) {
  final uid = ref.watch(currentFirebaseUserProvider)?.uid;
  final householdId =
      ref.watch(currentUserProfileProvider).valueOrNull?.householdId;
  final household = ref.watch(currentHouseholdProvider);
  if (uid == null || householdId == null) return;
  if (household case AsyncData(value: final h)
      when h == null || !h.members.contains(uid)) {
    final service = ref.watch(householdServiceProvider);
    final retryDelay = ref.watch(householdRetryDelayProvider);
    var active = true;
    Timer? retry;
    ref.onDispose(() {
      active = false;
      retry?.cancel();
    });

    Future<void> cleanUp() async {
      try {
        if (!await service.dropStaleMembership(uid, householdId)) return;
      } catch (e) {
        // Most likely offline, and nothing else would trigger this again.
        debugPrint('Household cleanup put off: $e');
        if (active) retry = Timer(retryDelay, ref.invalidateSelf);
        return;
      }
      debugPrint('Household cleanup: not in $householdId any more');
      // The cloud's split data (proposals, copies, splitWith), then this
      // device's.
      await service.cleanupOwnSplitData(uid);
      await SyncService().syncSplits(uid, members: const {});
    }

    unawaited(cleanUp());
  }
});
