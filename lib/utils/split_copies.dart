import 'dart:math' as math;

import 'package:clock/clock.dart';

import '../models/subscription.dart';
import 'money.dart';

/// Partner's "copy" of a split subscription.
///
/// When B accepts A's split, B's collection holds a copy of A's sub billed
/// at B's share. A owns the real doc; B's device derives the copy from it
/// (B already listens to A's household-visible subs) so every owner edit —
/// price, bill date, cycle, trial, archive, delete, restore, share change —
/// reaches the copy without the owner writing into B's data.

/// The accepted share (0..1) that [ownerSub] gives to [myUid], or null.
double? acceptedShareFor(Subscription ownerSub, String myUid) {
  for (final entry in ownerSub.splitWith ?? const <Map<String, dynamic>>[]) {
    if (entry['uid'] == myUid && entry['accepted'] == true) {
      final pct = entry['sharePercent'];
      if (pct is num && pct > 0) return pct.toDouble() / 100;
    }
  }
  return null;
}

/// Fraction (0..1) of [sub]'s cost that [myUid] pays: 1 for my copy of a
/// partner's split sub (already priced at my share — any `splitWith` it
/// carries from older versions is ignored), 1 minus the accepted
/// partner shares for my own subs. The single rule for "what I pay".
///
/// [includePending] also takes out shares still waiting for acceptance —
/// what I'll pay once everyone accepts (the split sheet / details view).
double myShareFraction(
  Subscription sub,
  String? myUid, {
  bool includePending = false,
}) {
  final isCopy =
      sub.ownerUid != null && myUid != null && sub.ownerUid != myUid;
  if (isCopy) return 1;
  var mine = 1.0;
  for (final entry in sub.splitWith ?? const <Map<String, dynamic>>[]) {
    final pct = entry['sharePercent'];
    if ((includePending || entry['accepted'] == true) && pct is num) {
      mine -= pct / 100;
    }
  }
  return mine.clamp(0.0, 1.0);
}

/// What the owner pays per bill of [price] split by [splitWith] (pending
/// shares included): each member's share rounded to the cent — what their
/// copy shows — and the owner pays the rest, so it all adds up to the price
/// (same rule as the split sheet).
double ownerShareAmount(double price, List<Map<String, dynamic>>? splitWith) {
  var members = 0.0;
  for (final e in splitWith ?? const <Map<String, dynamic>>[]) {
    final pct = e['sharePercent'];
    if (pct is num) members += roundCents(price * pct / 100);
  }
  // Never below zero: shares that round up can pass the price by a cent.
  return math.max(0, roundCents(roundCents(price) - members));
}

/// The household's subs with each one listed once: [own] without my copies of
/// subs [others] list as the original, and [others] without copies of mine.
({List<Subscription> own, List<Subscription> others}) householdSubs({
  required List<Subscription> own,
  required List<Subscription> others,
  required String? myUid,
}) {
  bool isLive(Subscription s) => !s.isArchived && s.deletedAt == null;
  final theirs = [
    for (final sub in others)
      if (isLive(sub) && (myUid == null || sub.ownerUid != myUid)) sub,
  ];
  final theirIds = {for (final sub in theirs) sub.id};
  return (
    own: [
      for (final sub in own)
        if (isLive(sub) && !theirIds.contains(sub.id)) sub,
    ],
    others: theirs,
  );
}

/// Who pays what across the household, per month: every household sub
/// counted once at full price from its owner's doc ([monthly] converts it
/// to the display currency), then divided by the accepted shares. My
/// copies of the partner's subs are skipped — their own doc stands for
/// them, so nothing is counted twice or dropped.
({double mine, double partner}) householdSplitTotals({
  required List<Subscription> ownSubs,
  required List<Subscription> partnerSubs,
  required String? myUid,
  required double Function(Subscription sub) monthly,
}) {
  double mine = 0;
  double partner = 0;
  for (final sub in ownSubs) {
    if (sub.ownerUid != null && sub.ownerUid != myUid) continue;
    if (sub.isArchived || sub.deletedAt != null) continue;
    final full = monthly(sub);
    final f = myShareFraction(sub, myUid);
    mine += full * f;
    partner += full * (1 - f);
  }
  for (final sub in partnerSubs) {
    // Their copies of my subs — already counted above.
    if (myUid != null && sub.ownerUid == myUid) continue;
    if (sub.isArchived || sub.deletedAt != null) continue;
    final full = monthly(sub);
    final f = myUid == null ? 0.0 : (acceptedShareFor(sub, myUid) ?? 0);
    mine += full * f;
    partner += full * (1 - f);
  }
  return (mine: mine, partner: partner);
}

/// What [myUid]'s copy of [ownerSub] should look like, or null when there
/// is no accepted split for [myUid] (or the owner deleted the sub).
///
/// The copy carries no `splitWith`: it's already priced at my share, and a
/// copied `splitWith` made every share calculation apply the split a
/// second time. The owner's card and payment method stay with the owner.
/// The custom category id is kept: household members can read the owner's
/// categories (1.0.6) and fall back to [Subscription.category] otherwise.
Subscription? partnerCopyFor(
  Subscription ownerSub, {
  required String ownerUid,
  required String myUid,
}) {
  if (ownerSub.deletedAt != null) return null;
  final share = acceptedShareFor(ownerSub, myUid);
  if (share == null) return null;

  return Subscription(
    id: ownerSub.id,
    name: ownerSub.name,
    price: ownerSub.price * share,
    currency: ownerSub.currency,
    billingCycle: ownerSub.billingCycle,
    firstBillDate: ownerSub.firstBillDate,
    category: ownerSub.category,
    logoUrl: ownerSub.logoUrl,
    color: ownerSub.color,
    notes: ownerSub.notes,
    isArchived: ownerSub.isArchived,
    archivedAt: ownerSub.archivedAt,
    createdAt: ownerSub.createdAt,
    isFreeTrial: ownerSub.isFreeTrial,
    trialEndDate: ownerSub.trialEndDate,
    priceAfterTrial:
        ownerSub.priceAfterTrial == null ? null : ownerSub.priceAfterTrial! * share,
    ownerUid: ownerUid,
    priceHistory: ownerSub.priceHistory
        ?.map(
          (e) => {
            for (final MapEntry(:key, :value) in e.entries)
              if (key != 'newPrice') key: value,
            'price': (e['price'] as num) * share,
            // Under a name of its own: version 1.0.8 leaves a newPrice in the
            // copies it makes at the full price.
            if (e['newShare'] ?? e['newPrice'] case final num price)
              'newShare': price * share,
          },
        )
        .toList(),
    customDays: ownerSub.customDays,
    // The owner's custom category: resolved from their synced categories.
    customCategoryId: ownerSub.customCategoryId,
    updatedAt: clock.now(),
  );
}

/// Whether [a] and [b] are the same split. No entries and no list are alike.
bool sameSplit(List<Map<String, dynamic>>? a, List<Map<String, dynamic>>? b) =>
    _deepEquals(a ?? const <Object>[], b ?? const <Object>[]);

/// Whether [sub] looks like a member's copy of [original] rather than another
/// version of it. Versions before 1.1.0 didn't note whose data a device held,
/// so a copy left there by the member can pass for the owner's own version.
/// The split itself may have ended since, and the price changed.
///
/// The owner's versions have full prices in common: whoever changes a price
/// adds the one before to the price history. In a copy, all are at a share.
bool looksLikeCopy(Subscription sub, Subscription original) {
  if (sub.isSplit) return false;
  bool same(num a, num b) => (a - b).abs() < 0.005;

  final history = sub.priceHistory ?? const <Map<String, dynamic>>[];
  final originalHistory =
      original.priceHistory ?? const <Map<String, dynamic>>[];
  for (final entry in history) {
    for (final other in originalHistory) {
      if (entry['date'] != other['date'] || other['price'] == 0) continue;
      return !same(entry['price'] as num, other['price'] as num);
    }
  }

  final full = <num>[
    original.price,
    if (original.priceAfterTrial case final price?) price,
    for (final entry in originalHistory) entry['price'] as num,
  ];
  bool isFull(num price) => full.any((other) => same(price, other));
  if (history.isNotEmpty) return !isFull(history.first['price'] as num);
  if (sub.price > 0) {
    return !isFull(sub.price) &&
        !(sub.isFreeTrial &&
            !original.isFreeTrial &&
            isFull(sub.chargePerRenewal));
  }

  // During a free trial, a change of the price after it isn't recorded.
  final after = sub.priceAfterTrial;
  final fullAfter = original.priceAfterTrial;
  if (after == null || fullAfter == null || same(after, fullAfter)) {
    return false;
  }
  return (original.splitWith ?? const <Map<String, dynamic>>[]).any((e) {
    final share = e['sharePercent'];
    return e['accepted'] == true &&
        share is num &&
        same(fullAfter * share / 100, after);
  });
}

/// Whether two copies differ in anything but `updatedAt`.
bool copyDiffers(Subscription a, Subscription b) {
  final ja = a.toJson()..remove('updatedAt');
  final jb = b.toJson()..remove('updatedAt');
  return !_deepEquals(ja, jb);
}

bool _deepEquals(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !_deepEquals(a[k], b[k])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is num && b is num) return (a - b).abs() < 1e-9;
  return a == b;
}

/// Writes that bring local split data in line with the household.
class SplitSyncPlan {
  SplitSyncPlan({
    required this.upsertCopies,
    required this.deleteCopyIds,
    required this.updateOwn,
  });

  /// Copies to create or overwrite (already stamped with `updatedAt`).
  final List<Subscription> upsertCopies;

  /// Copies to remove (owner deleted it, split stopped/declined, owner left).
  final List<String> deleteCopyIds;

  /// My own subs whose `splitWith` names someone who is no longer my
  /// partner (they left, or the household was disbanded).
  final List<Subscription> updateOwn;

  bool get isEmpty =>
      upsertCopies.isEmpty && deleteCopyIds.isEmpty && updateOwn.isEmpty;
}

/// Plan the sync for [myUid] given my [local] subs (Hive, all of them).
///
/// [members] are the OTHER people in my household right now; empty = not
/// in a household, or alone in one: every copy goes and every split on my
/// subs is cleared. [ownerDocs] holds, per member, their household-visible
/// subs from a server-confirmed snapshot (never a cache-only one — an
/// empty cache would read as "the owner deleted everything"). A member
/// whose docs haven't arrived yet is left alone: their copies stay as they
/// are until their snapshot is in.
SplitSyncPlan planSplitSync({
  required String myUid,
  required Set<String> members,
  required List<Subscription> local,
  Map<String, List<Subscription>> ownerDocs = const {},
}) {
  final upserts = <Subscription>[];
  final deletes = <String>[];
  final own = <Subscription>[];

  final desired = <String, Subscription>{};
  for (final entry in ownerDocs.entries) {
    final ownerUid = entry.key;
    if (!members.contains(ownerUid)) continue;
    for (final doc in entry.value) {
      // A member's collection also holds THEIR copies of others' subs.
      if ((doc.ownerUid ?? ownerUid) != ownerUid) continue;
      final copy = partnerCopyFor(doc, ownerUid: ownerUid, myUid: myUid);
      if (copy != null) desired[doc.id] = copy;
    }
  }

  final localIds = <String>{};
  for (final sub in local) {
    localIds.add(sub.id);
    final owner = sub.ownerUid;
    final isCopy = owner != null && owner != myUid;
    if (isCopy) {
      if (members.contains(owner) && !ownerDocs.containsKey(owner)) {
        continue; // owner's snapshot not in yet
      }
      final want = members.contains(owner) ? desired[sub.id] : null;
      if (want == null) {
        deletes.add(sub.id);
      } else if (sub.deletedAt != null || copyDiffers(sub, want)) {
        upserts.add(want);
      }
      continue;
    }

    final split = sub.splitWith ?? const <Map<String, dynamic>>[];
    if (split.any((e) => !members.contains(e['uid']))) own.add(sub);
  }

  for (final entry in desired.entries) {
    if (!localIds.contains(entry.key)) upserts.add(entry.value);
  }

  return SplitSyncPlan(
    upsertCopies: upserts,
    deleteCopyIds: deletes,
    updateOwn: own,
  );
}

/// Local subs that belong to a different account than [uid] — left on the
/// device by an earlier sign-in (sign-out keeps local data). They must go
/// before [uid]'s first merge: the merge would upload them into [uid]'s
/// account, and the split sync would take them for copies and delete
/// same-id docs from [uid]'s cloud. Safe to drop: that account's own
/// subs are in its cloud, partner copies are re-derived, and [uid]'s own
/// subs come back from the merge. Never-synced subs (no owner) stay.
List<String> foreignSubIds(List<Subscription> local, String uid) => [
      for (final sub in local)
        if (sub.ownerUid != null && sub.ownerUid != uid) sub.id,
    ];

/// Which uid a backup's subs belong to: the header's `ownerUid` (written
/// since 1.0.5) or, for older files, the most common owner among its subs.
String? backupOwnerOf(Map<String, dynamic> data, List<Subscription> subs) {
  final header = data['ownerUid'];
  if (header is String && header.isNotEmpty) return header;
  final counts = <String, int>{};
  for (final s in subs) {
    final o = s.ownerUid;
    if (o != null) counts[o] = (counts[o] ?? 0) + 1;
  }
  if (counts.isEmpty) return null;
  return (counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
      .first
      .key;
}

/// What a restore may write. A backup holds its owner's subs AND
/// their copies of a partner's split subs; restoring those copies by id
/// overwrote the partner's real sub and silently ended the split.
///
/// - Subs owned by someone other than [backupOwner] (partner copies) are
///   skipped — copies are always re-derived from the owner's live doc.
/// - The rest become [myUid]'s, the account the data on this device belongs
///   to, also while signed out. Null when there is none: they go to the
///   account that signs in next.
/// - Restoring into a different account than the backup's drops their
///   splits: those were with the other account's household partner.
/// - A sub whose id this device already holds as someone else's (my copy
///   of a partner's split sub) is left alone, not replaced by a re-owned
///   full-price duplicate.
/// - How a sub is split and who sees it right now counts, not how it was at
///   the time of the backup: a split that ended since would come back,
///   already accepted, or leave a private sub visible.
///   [existing] gives this device's version of a sub.
({List<Subscription> write, int skipped}) planRestore(
  List<Subscription> subs, {
  required String? backupOwner,
  required String? myUid,
  Subscription? Function(String id)? existing,
}) {
  final write = <Subscription>[];
  var skipped = 0;
  final otherAccount =
      backupOwner != null && myUid != null && backupOwner != myUid;
  for (final sub in subs) {
    final owner = sub.ownerUid;
    if (owner != null && backupOwner != null && owner != backupOwner) {
      skipped++;
      continue;
    }
    final current = existing?.call(sub.id);
    final existingOwner = current?.ownerUid;
    if (existingOwner != null && existingOwner != (myUid ?? owner)) {
      skipped++;
      continue;
    }
    var restored = sub.copyWith()..ownerUid = myUid ?? existingOwner;
    if (otherAccount) {
      restored = restored.copyWith(clearSplitWith: true);
    } else if (current != null) {
      restored = restored.sharedLike(current);
    }
    write.add(restored);
  }
  return (write: write, skipped: skipped);
}
