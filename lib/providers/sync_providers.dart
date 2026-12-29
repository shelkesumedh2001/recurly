import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/sync_status.dart';
import '../services/account_ledger.dart';
import '../services/currency_service.dart';
import '../services/sync_service.dart';
import 'auth_providers.dart';
import 'currency_providers.dart';
import 'household_providers.dart';
import 'preferences_providers.dart';
import 'subscription_providers.dart';

/// Provider for the sync service singleton
final syncServiceProvider = Provider<SyncService>((ref) {
  return SyncService();
});

/// Provider for sync status — reactive via stream from ValueNotifier
final syncStatusProvider = StreamProvider<SyncStatus>((ref) {
  final syncService = ref.watch(syncServiceProvider);
  // Convert ValueNotifier to Stream for reactivity
  final controller = StreamController<SyncStatus>()
    ..add(syncService.syncStatus.value);
  void listener() {
    if (!controller.isClosed) {
      controller.add(syncService.syncStatus.value);
    }
  }
  syncService.syncStatus.addListener(listener);
  ref.onDispose(() {
    syncService.syncStatus.removeListener(listener);
    controller.close();
  });
  return controller.stream;
});

/// Provider for whether sync is enabled (signed in)
final isSyncEnabledProvider = Provider<bool>((ref) {
  return ref.watch(isSignedInProvider);
});

/// Whether a sync has brought in the account's data since the app started.
final firstSyncDoneProvider = StateProvider<bool>((ref) => false);

/// Reactive sync initialization — auto-initializes sync when user signs in
final syncInitProvider = Provider<void>((ref) {
  final user = ref.watch(currentFirebaseUserProvider);
  final syncService = ref.watch(syncServiceProvider);

  if (user == null) return;

  // A sign-up that lost the network can leave no users/{uid} doc;
  // repair it on every auth change, retrying until the connection is back.
  unawaited(ref.read(authServiceProvider).ensureProfileWithRetry(user));

  // Changes the data in memory at once, so before the sync reads it.
  unawaited(
    ref.read(subscriptionProvider.notifier).settleOldSplits(upload: false),
  );

  // Initialize sync (pulls data from Firestore into Hive)
  syncService.initialize(user.uid).then((_) async {
    // Force reload subscriptions after sync completes
    final subscriptions = ref.read(subscriptionProvider.notifier)
      ..rebuildReminders();
    await subscriptions.settleOldSplits();
    await subscriptions.loadSubscriptions();
    ref.read(firstSyncDoneProvider.notifier).state = true;
    debugPrint('Sync initialized reactively for ${user.uid}');

    ref.read(displayCurrencyProvider.notifier).detectFromSubscriptions();

    // Fetch exchange rates so currency conversion works
    await CurrencyService().getRates();
    // Invalidate to trigger UI rebuild with rates
    ref.invalidate(exchangeRatesProvider);
  });
});

/// Keeps what the user lets their household see the same on all their devices:
/// new subs start with it.
final sharingChoiceSyncProvider = Provider<void>((ref) {
  final uid = ref.watch(currentFirebaseUserProvider)?.uid;
  final profile = ref.watch(currentUserProfileProvider).value;
  if (uid == null || profile == null || profile.uid != uid) return;

  final syncService = ref.watch(syncServiceProvider);
  final preferences = ref.read(preferencesProvider.notifier);
  final subscriptions = ref.read(subscriptionProvider.notifier);
  final setting = ref.read(preferencesProvider).householdShareAll;
  bool sharesAll() => AccountLedger().sharesAll(uid, setting: setting);

  Future<void> settle() async {
    await syncService.settleSharingChoice(
      uid,
      profile.sharing,
      // Versions before 1.1.0 kept it on the device only. As it starts with
      // "all", anything else was chosen, if maybe by another account.
      chosenBefore: profile.householdId != null &&
              !AccountLedger().othersChoseSharing(uid) &&
              !sharesAll()
          ? false
          : null,
    );
    if (syncService.currentUid != uid) return;
    final shareAll = sharesAll();
    if (shareAll != setting) await preferences.setHouseholdShareAll(shareAll);
    // Splits from older versions depend on it, and may be here already.
    if (!shareAll) await subscriptions.settleOldSplits();
  }

  unawaited(settle());
});

/// Reactive household sync provider — (re)initializes when my householdId
/// changes AND when the household's member list changes, so the creator
/// starts seeing a partner the moment they join and the one who
/// stays is cleaned up the moment the other leaves.
final householdSyncProvider = Provider<void>((ref) {
  // Nothing else of the profile: starting again clears what the others share,
  // and without a connection it wouldn't come back.
  final (hasProfile, householdId) = ref.watch(
    currentUserProfileProvider
        .select((p) => (p.value != null, p.value?.householdId)),
  );
  final user = ref.watch(currentFirebaseUserProvider);
  final syncService = ref.watch(syncServiceProvider);
  final members = ref.watch(
    currentHouseholdProvider.select((h) => h.value?.members.join(',')),
  );

  if (user == null || !hasProfile) {
    syncService.disposeHouseholdSync();
    return;
  }

  if (householdId == null) {
    syncService.disposeHouseholdSync();
    // Not in a household (left, disbanded, or never joined): no split can
    // stand. Idempotent — a no-op when there's nothing to clean.
    unawaited(syncService.syncSplitsIfNotInHousehold(user.uid));
    return;
  }

  final uid = user.uid;
  debugPrint('Household sync init (members: $members)');

  // Initialize household sync
  syncService.initializeHouseholdSync(uid, householdId);

  ref.onDispose(syncService.disposeHouseholdSync);
});
