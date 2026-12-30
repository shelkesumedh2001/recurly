import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/enums.dart';
import '../models/subscription.dart';
import '../models/sync_status.dart';
import '../services/account_ledger.dart';
import '../services/database_service.dart';
import '../services/home_widget_service.dart';
import '../services/notification_service.dart';
import '../services/sync_queue.dart';
import '../services/sync_service.dart';
import '../utils/constants.dart';
import '../utils/split_copies.dart';
import '../utils/subscription_merge.dart';
import '../utils/sync_time.dart';
import 'auth_providers.dart';
import 'currency_providers.dart';
import 'preferences_providers.dart';
import 'sync_providers.dart';
import 'today_provider.dart';

/// Provider for the database service singleton
final databaseServiceProvider = Provider<DatabaseService>((ref) {
  return DatabaseService();
});

/// State notifier for managing subscriptions
class SubscriptionNotifier extends StateNotifier<AsyncValue<List<Subscription>>> {

  SubscriptionNotifier(
    this._databaseService,
    this._notificationService,
    this._ref,
  ) : super(const AsyncValue.loading()) {
    loadSubscriptions();
    // Subscribe to remote-data-change ticker so Firestore changes refresh UI.
    // Using a listener on a ValueNotifier<int> (instead of assigning a single
    // callback field) lets multiple notifier instances coexist — e.g. across
    // hot reload — without silently overwriting each other.
    SyncService().remoteDataChangeTicker.addListener(_onRemoteTick);
    SyncService().splitCopiesChanged.addListener(_onSplitCopiesChanged);
    // What bills next, and which trials have ended, changes with the date.
    // Reminders are only set for the next few bills, so they move along too,
    // for an app that is never closed.
    _ref.listen(todayProvider, (_, __) {
      resort();
      rebuildReminders();
    });
  }

  /// Split copies follow the owner's doc (bill date, archive, delete), so
  /// their reminders must follow too — otherwise the partner is reminded
  /// on the old date or about a sub that's gone.
  Future<void> _onSplitCopiesChanged() async {
    final change = SyncService().splitCopiesChanged.value;
    try {
      for (final id in change.deleted) {
        await _notificationService.cancelSubscriptionNotifications(id);
      }
      for (final id in change.upserted) {
        final sub = _databaseService.getSubscriptionById(id);
        if (sub == null) continue;
        if (sub.isArchived || sub.deletedAt != null) {
          await _notificationService.cancelSubscriptionNotifications(id);
        } else {
          await _updateReminders(sub);
        }
      }
    } catch (e) {
      debugPrint('Split copy reminder update failed: $e');
    }
  }

  final DatabaseService _databaseService;
  final NotificationService _notificationService;
  final Ref _ref;

  Timer? _reminderRebuild;

  void _onRemoteTick() {
    // A split may come from a device that still has an older version.
    unawaited(settleOldSplits());
    loadSubscriptions();
    rebuildReminders();
  }

  /// Bring all reminders in line with a new day, or with the data another
  /// device or the first sync after signing in just changed. Waits a moment,
  /// as changes arrive in bursts.
  void rebuildReminders() {
    _reminderRebuild?.cancel();
    _reminderRebuild = Timer(const Duration(seconds: 1), () async {
      try {
        await _notificationService.rescheduleAllNotifications();
      } catch (e) {
        debugPrint('Reminder rebuild failed: $e');
      }
    });
  }

  /// Give [subscription] the reminders its dates call for. Never throws: the
  /// subscription is saved by now, and reporting a failure would make the
  /// user add it a second time. The next app start tries again.
  Future<void> _updateReminders(Subscription subscription) async {
    try {
      await _notificationService.scheduleSubscriptionNotifications(
        subscription,
        _ref.read(preferencesProvider),
      );
    } catch (e) {
      debugPrint('Scheduling reminders for ${subscription.id} failed: $e');
    }
  }

  @override
  void dispose() {
    _reminderRebuild?.cancel();
    SyncService().remoteDataChangeTicker.removeListener(_onRemoteTick);
    SyncService().splitCopiesChanged.removeListener(_onSplitCopiesChanged);
    super.dispose();
  }

  /// Load all active subscriptions.
  ///
  /// Does NOT reset state to loading on refresh — that would flash a
  /// spinner over the list every time a sub is added/edited/deleted, and
  /// (worse) the resulting body rebuild thrashes any visible snackbar's
  /// animation, leaving "moved to recently deleted — Undo" pills stuck
  /// indefinitely. Initial loading state is set once via the constructor's
  /// `super(const AsyncValue.loading())`.
  Future<void> loadSubscriptions() async {
    try {
      final subscriptions =
          _applySortMode(_databaseService.getActiveSubscriptions());
      state = AsyncValue.data(subscriptions);

      // Update home screen widget
      await HomeWidgetService().updateWidgetData();
    } catch (e, stack) {
      state = AsyncValue.error(e, stack);
    }
  }

  /// Order [subs] by the active Home sort mode, so refreshes (remote
  /// changes, add/edit/delete) keep the user's chosen order instead of
  /// falling back to Hive box order.
  List<Subscription> _applySortMode(List<Subscription> subs) =>
      subs..sort(_ref.read(homeSortOrderProvider));

  /// Push to sync if enabled (fire-and-forget to avoid blocking UI offline)
  void _syncPush(Subscription subscription) {
    final user = _ref.read(currentFirebaseUserProvider);
    if (user != null) {
      SyncService().pushSubscription(user.uid, subscription);
      return;
    }
    // Signed out: goes up when the account it belongs to signs in again,
    // even if another one does so first.
    final owner = AccountLedger().dataOwner;
    if (owner != null && subscription.ownerUid != null) {
      SyncQueue().enqueuePush(
        owner,
        subscription.id,
        data: subscription.toJson(),
      );
    }
  }

  /// Delete from sync if enabled (fire-and-forget)
  void _syncDelete(String id) {
    final user = _ref.read(currentFirebaseUserProvider);
    if (user != null) {
      SyncService().deleteRemoteSubscription(user.uid, id);
      return;
    }
    // Signed out: delete it from the account at the next sign-in, or that
    // sign-in would bring it back.
    final owner = AccountLedger().dataOwner;
    if (owner != null) SyncQueue().enqueueDelete(owner, id);
  }

  /// Add a new subscription
  Future<void> addSubscription(Subscription subscription) async {
    try {
      subscription
        ..updatedAt = userTime()
        // Before it is stored: without an owner it would go to whichever
        // account signs in next.
        ..ownerUid ??= _ref.read(currentFirebaseUserProvider)?.uid;
      await _databaseService.addSubscription(subscription);
      await loadSubscriptions();
      _syncPush(subscription);

      await _updateReminders(subscription);
    } catch (e) {
      rethrow;
    }
  }

  /// Update an existing subscription.
  ///
  /// How it is split and who sees it stay as they are now, whatever
  /// [subscription] says: that may be from before another device changed them.
  /// [sharedWithAll] is the user's new choice of who sees it, if they made one.
  /// [before] is what [subscription] was made from. When nothing else was
  /// changed, what has arrived from another device since then stays.
  Future<void> updateSubscription(
    Subscription subscription, {
    bool? sharedWithAll,
    Subscription? before,
  }) async {
    try {
      final current = _databaseService.getSubscriptionById(subscription.id);
      final edited = before == null ||
          copyDiffers(subscription.sharedLike(before), before);
      // Permanently deleted elsewhere.
      if (current == null && !edited) return;
      final kept = current == null
          ? subscription
          : edited
              ? subscription.sharedLike(current)
              : current;
      final updated = kept.copyWith(
        sharing: sharedWithAll == null
            ? null
            : (
                withAll: sharedWithAll,
                at: userTime(previous: kept.sharingChosenAt),
              ),
        // Only who sees it: what this device has may be out of date, and must
        // not count as entered now.
        updatedAt: current != null && !copyDiffers(kept, current)
            ? current.updatedAt
            : userTime(previous: current?.updatedAt),
      );
      await _databaseService.updateSubscription(updated);
      await loadSubscriptions();
      _syncPush(updated);

      await _updateReminders(updated);
    } catch (e) {
      rethrow;
    }
  }

  /// Delete a subscription
  Future<void> deleteSubscription(String id) async {
    try {
      // Cancel notifications before deleting
      await _notificationService.cancelSubscriptionNotifications(id);
      final deleted = _databaseService.deleteSubscription(id);
      // In the same step: until the sync knows, it could bring the sub back.
      _syncDelete(id);
      await deleted;
      await loadSubscriptions();
    } catch (e) {
      rethrow;
    }
  }

  /// Apply "what the household sees" to my own subs: everything, or only
  /// the ones I split (a split sub must stay readable by its members).
  /// Copies of other members' subs are left alone.
  Future<void> applyHouseholdVisibility({required bool shareAll}) async {
    final uid = _ref.read(currentFirebaseUserProvider)?.uid;
    final previous = uid == null ? null : AccountLedger().sharingChoice(uid);
    final now = userTime(previous: previous?.at);
    if (uid != null) {
      await AccountLedger().setSharingChoice(uid, (withAll: shareAll, at: now));
      final choice = AccountLedger().sharingChoice(uid);
      if (choice != null) {
        unawaited(SyncService().uploadSharingChoice(uid, choice));
      }
    }
    final hidden = <String>{};
    final updated = await _databaseService.updateWhere((sub) {
      if (sub.ownerUid != null && sub.ownerUid != uid) return null;
      // Also where it changes nothing: it replaces a different choice made
      // earlier on another device, which may not have arrived yet.
      final changed = sub.copyWith(
        sharing: (
          withAll: shareAll,
          at: userTime(previous: sub.sharingChosenAt, now: now),
        ),
      );
      if (sub.householdVisible && !changed.householdVisible) hidden.add(sub.id);
      return changed;
    });
    if (uid == null) {
      updated.forEach(_syncPush);
    } else {
      await Future.wait([
        for (final sub in updated) SyncQueue().enqueuePush(uid, sub.id),
      ]);
      // Awaited (not fire-and-forget): hiding should land before a household
      // join makes the subs readable to others.
      for (final sub in updated) {
        if (!hidden.contains(sub.id)) continue;
        await SyncService().pushSubscription(uid, sub);
      }
      unawaited(SyncService().drainPendingOps(uid));
    }
    await loadSubscriptions();
  }

  /// Whether new subs start visible. Not simply the setting on the device: that
  /// can be another account's until this one's profile has arrived.
  bool get sharesNewSubs {
    final setting = _ref.read(preferencesProvider).householdShareAll;
    final uid = _ref.read(currentFirebaseUserProvider)?.uid;
    return uid == null
        ? setting
        : AccountLedger().sharesAll(uid, setting: setting);
  }

  /// Who sees a new sub: as [chosen] for it, or else as all others.
  ///
  /// Then it follows the choice made for those, with the time of that one. A
  /// later choice, made on a device this one hasn't heard from, counts for the
  /// new sub, too. But if the user was told that only they can see it ([shown]
  /// is false), that stays.
  SharingChoice sharingOfNew({bool? chosen, bool shown = true}) {
    final withAll = chosen ?? (shown && sharesNewSubs);
    final uid = _ref.read(currentFirebaseUserProvider)?.uid;
    final forAll = uid == null ? null : AccountLedger().sharingChoice(uid);
    if (chosen != null || !withAll) {
      return (withAll: withAll, at: userTime(previous: forAll?.at));
    }
    return (withAll: true, at: forAll?.at ?? neverChosen);
  }

  /// Versions before 1.1.0 made a private sub visible to split it, without a
  /// note that it was private. With "only the ones I split", that is what it
  /// goes back to.
  ///
  /// Also needed before a sync ([upload] false, as that uploads the result):
  /// once a member has left, only this device knows of the split.
  Future<void> settleOldSplits({bool upload = true}) async {
    final uid = _ref.read(currentFirebaseUserProvider)?.uid;
    final setting = _ref.read(preferencesProvider).householdShareAll;
    if (uid != null) {
      unawaited(AccountLedger().noteSharedSetting(setting: setting));
    }
    if (sharesNewSubs) return;
    final settled = await _databaseService.updateWhere(
      // Without an owner: about to be put under this account.
      (sub) => (sub.ownerUid ?? uid) == uid &&
              sub.isSplit &&
              sub.sharedWithAll &&
              sub.sharingChosenAt == null
          ? sub.copyWith(sharing: (withAll: false, at: versionTime(sub)))
          : null,
    );
    if (upload) settled.forEach(_syncPush);
  }

  /// Move what is in the deleted custom category [categoryId] to "Other".
  Future<void> moveToOther(String categoryId) async {
    final moved = await _databaseService.updateWhere(
      (sub) => sub.customCategoryId != categoryId
          ? null
          // Not a change of the sub itself: a newer one made on another device
          // has to win.
          : sub.copyWith(
              category: SubscriptionCategory.other,
              clearCustomCategoryId: true,
              updatedAt: justAfter(versionTime(sub)),
            ),
    );
    moved.forEach(_syncPush);
    await loadSubscriptions();
  }

  /// Archive a subscription. [endedOn] is its last day when that wasn't
  /// today; bills after it no longer count as paid.
  Future<void> archiveSubscription(String id, {DateTime? endedOn}) async {
    try {
      // Cancel notifications before archiving
      await _notificationService.cancelSubscriptionNotifications(id);
      await _databaseService.archiveSubscription(id, endedOn: endedOn);
      final updated = _databaseService.getSubscriptionById(id);
      if (updated != null) _syncPush(updated);
      await loadSubscriptions();
    } catch (e) {
      rethrow;
    }
  }

  /// Unarchive a subscription
  Future<void> unarchiveSubscription(String id) async {
    try {
      await _databaseService.unarchiveSubscription(id);
      final updated = _databaseService.getSubscriptionById(id);
      if (updated != null) {
        _syncPush(updated);
        // Reschedule renewal notifications now that it's active again
        await _updateReminders(updated);
      }
      await loadSubscriptions();
    } catch (e) {
      rethrow;
    }
  }

  /// Soft-delete a subscription (move to Recently Deleted).
  ///
  /// Cancels its scheduled notifications so a sub sitting in Recently Deleted
  /// no longer fires renewal/trial reminders. Pushes the soft-deleted state
  /// (deletedAt set) to remote — NOT a hard delete — so other devices move it
  /// to their own Recently Deleted instead of losing it entirely. The doc is
  /// hard-deleted from remote only on permanent delete or 30-day purge.
  Future<void> moveToRecentlyDeleted(String id) async {
    try {
      await _notificationService.cancelSubscriptionNotifications(id);
      await _databaseService.moveToRecentlyDeleted(id);
      await loadSubscriptions();
      final softDeleted = _databaseService.getSubscriptionById(id);
      if (softDeleted != null) _syncPush(softDeleted);
    } catch (e) {
      rethrow;
    }
  }

  /// Restore subscription from recently deleted
  Future<void> restoreFromRecentlyDeleted(String id) async {
    try {
      final restored = _databaseService.restoreFromRecentlyDeleted(id);
      // On purpose, so missing in the account must not read as deleted there:
      // its 30 days may be over by the time this arrives. In the same step, as
      // that can be at any moment.
      final owner = _ref.read(currentFirebaseUserProvider)?.uid ??
          AccountLedger().dataOwner;
      if (owner != null) {
        await SyncQueue().enqueuePush(owner, id, restored: true);
      }
      await restored;
      await loadSubscriptions();

      // Reschedule notifications and re-push to remote after restoring
      final subscription = _databaseService.getSubscriptionById(id);
      if (subscription != null) {
        await _updateReminders(subscription);
        _syncPush(subscription);
      }
    } catch (e) {
      rethrow;
    }
  }

  /// Put the list in order again, after a sort mode was chosen or on a new day.
  void resort() {
    final current = state.value;
    if (current != null) state = AsyncValue.data(_applySortMode([...current]));
  }
}

/// Provider for subscription state
final subscriptionProvider =
    StateNotifierProvider<SubscriptionNotifier, AsyncValue<List<Subscription>>>(
  (ref) {
    final databaseService = ref.watch(databaseServiceProvider);
    final notificationService = ref.watch(notificationServiceProvider);
    return SubscriptionNotifier(databaseService, notificationService, ref);
  },
);

/// Archived subs with a recorded archive date (not in Recently Deleted):
/// what they billed before that day still happened.
final datedArchivedProvider = Provider<List<Subscription>>((ref) {
  // The active list reloads on every archive and unarchive.
  ref.watch(subscriptionProvider);
  return ref
      .read(databaseServiceProvider)
      .getArchivedSubscriptions()
      .where((s) => s.archivedAt != null && s.deletedAt == null)
      .toList();
});

/// Provider for active subscription count
final activeSubscriptionCountProvider = Provider<int>((ref) {
  final subscriptionsAsync = ref.watch(subscriptionProvider);

  return subscriptionsAsync.when(
    data: (subscriptions) => subscriptions.length,
    loading: () => 0,
    error: (_, __) => 0,
  );
});

/// Provider for checking if free limit is reached
final hasReachedFreeLimitProvider = Provider<bool>((ref) {
  final count = ref.watch(activeSubscriptionCountProvider);
  return count >= AppConstants.freeSubscriptionLimit;
});

/// Provider for pro status (placeholder - will integrate with RevenueCat)
final isProUserProvider = StateProvider<bool>((ref) => false);

/// Provider for subscriptions expiring soon (within 7 days)
final subscriptionsExpiringSoonProvider = Provider<List<Subscription>>((ref) {
  ref.watch(todayProvider);
  final subscriptionsAsync = ref.watch(subscriptionProvider);

  return subscriptionsAsync.when(
    data: (subscriptions) {
      return subscriptions.where((sub) => sub.daysUntilRenewal <= 7).toList();
    },
    loading: () => [],
    error: (_, __) => [],
  );
});

/// Provider for subscriptions by category
final subscriptionsByCategoryProvider = Provider.family<List<Subscription>, String>(
  (ref, categoryName) {
    final subscriptionsAsync = ref.watch(subscriptionProvider);

    return subscriptionsAsync.when(
      data: (subscriptions) {
        return subscriptions.where((sub) => sub.category.categoryName == categoryName).toList();
      },
      loading: () => [],
      error: (_, __) => [],
    );
  },
);

/// Provider for search query state
final searchQueryProvider = StateProvider<String>((ref) => '');

/// How the Home list is currently sorted. Backed by persisted preferences
/// (`AppPreferences.homeSortModeIndex`) so the choice survives app restarts;
/// `loadSubscriptions()` reads this to re-apply the order on every load.
enum HomeSortMode { date, price, name }

final homeSortModeProvider = Provider<HomeSortMode>((ref) {
  final index = ref.watch(preferencesProvider).homeSortModeIndex;
  return HomeSortMode.values[index.clamp(0, HomeSortMode.values.length - 1)];
});

/// The order that [homeSortModeProvider] stands for.
final homeSortOrderProvider = Provider<Comparator<Subscription>>((ref) {
  switch (ref.watch(homeSortModeProvider)) {
    case HomeSortMode.date:
      return (a, b) => a.nextBillDate.compareTo(b.nextBillDate);
    case HomeSortMode.price:
      // Monthly cost in the display currency: compare like with like —
      // "₹44.84 weekly" (~$2/mo) ranked above "€47.58 every 10 days"
      // (~$162/mo) when raw numbers were compared.
      final service = ref.watch(currencyServiceProvider);
      final displayCurrency = ref.watch(displayCurrencyProvider);
      final rates = ref.watch(exchangeRatesProvider).value;
      double cost(Subscription sub) => service.convert(
            amount: sub.monthlyEquivalent,
            from: sub.currency,
            to: displayCurrency,
            rates: rates,
          );
      return (a, b) => cost(b).compareTo(cost(a));
    case HomeSortMode.name:
      return (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase());
  }
});

/// Provider for filtered subscriptions based on search query
final filteredSubscriptionsProvider = Provider<AsyncValue<List<Subscription>>>((ref) {
  final subscriptionsAsync = ref.watch(subscriptionProvider);
  final searchQuery = ref.watch(searchQueryProvider);

  return subscriptionsAsync.when(
    data: (subscriptions) {
      if (searchQuery.isEmpty) {
        return AsyncValue.data(subscriptions);
      }

      final filtered = subscriptions.where((sub) {
        return sub.name.toLowerCase().contains(searchQuery.toLowerCase());
      }).toList();

      return AsyncValue.data(filtered);
    },
    loading: () => const AsyncValue.loading(),
    error: AsyncValue.error,
  );
});

/// Provider for spend view mode (my share vs household total)
final spendViewModeProvider = StateProvider<SpendViewMode>((ref) {
  return SpendViewMode.myShare;
});

/// Provider for partner subscriptions (from household sync) — reactive via stream
final partnerSubscriptionsProvider = StreamProvider<List<Subscription>>((ref) {
  final syncService = ref.watch(syncServiceProvider);
  final controller = StreamController<List<Subscription>>()
    ..add(syncService.partnerSubscriptions.value);
  void listener() {
    if (!controller.isClosed) {
      controller.add(syncService.partnerSubscriptions.value);
    }
  }
  syncService.partnerSubscriptions.addListener(listener);
  ref.onDispose(() {
    syncService.partnerSubscriptions.removeListener(listener);
    controller.close();
  });
  return controller.stream;
});

/// Provider for household subscriptions (own + partner)
final householdSubscriptionsProvider = Provider<List<Subscription>>((ref) {
  final ownSubs = ref.watch(subscriptionProvider).value ?? [];
  final partnerSubs = ref.watch(partnerSubscriptionsProvider).value ?? [];
  return [...ownSubs, ...partnerSubs];
});
