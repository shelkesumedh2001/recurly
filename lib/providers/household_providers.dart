import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/household.dart';
import '../services/household_service.dart';
import '../services/sync_service.dart';
import 'auth_providers.dart';
import 'preferences_providers.dart';
import 'subscription_providers.dart';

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
    if (pair && label != 'Partner') return label;
    final name = uid == null ? null : names[uid];
    if (name != null && name.trim().isNotEmpty) return name;
    return pair ? label : 'Member';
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
  if (uid == null || profile == null || household == null) return;
  if (profile.uid != uid || profile.householdId != household.id) return;
  if (!household.members.contains(uid)) return;

  final name = memberNameFor(name: profile.displayName, email: profile.email);
  if (household.memberNames[uid] == name) return;

  ref
      .read(householdServiceProvider)
      .updateMemberName(uid, household.id, name)
      .catchError((Object e) => debugPrint('Member name update failed: $e'));
});

/// Self-cleanup: if profile still has householdId but the household doc is gone,
/// clean up stale householdId, split data, and local references.
final householdCleanupProvider = Provider<void>((ref) {
  final profile = ref.watch(currentUserProfileProvider).value;
  final user = ref.watch(currentFirebaseUserProvider);
  final household = ref.watch(currentHouseholdProvider);

  if (user == null || profile == null || profile.householdId == null) return;

  // Profile has a householdId, but the household stream resolved to null (deleted)
  household.whenData((h) {
    if (h == null && profile.householdId != null) {
      debugPrint('Household cleanup: clearing stale householdId and split data');
      final uid = user.uid;

      // 1. Clear householdId from Firestore profile
      FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .update({'householdId': FieldValue.delete()});

      // 2. Clean up own Firestore split data (proposals, reference subs, splitWith)
      HouseholdService().cleanupOwnSplitData(uid);

      // 3. Clean up local split data (copies + splitWith, archived subs
      //    too) and push it with a bumped updatedAt.
      SyncService().syncSplits(uid, members: const {});

      // 4. Stop household sync listener
      SyncService().disposeHouseholdSync();

      // 5. Reload subscriptions to reflect changes
      ref.read(subscriptionProvider.notifier).loadSubscriptions();
    }
  });
});
