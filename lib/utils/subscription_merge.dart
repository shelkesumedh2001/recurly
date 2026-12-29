import '../models/subscription.dart';
import 'split_copies.dart';
import 'sync_time.dart';

/// What two versions of a sub add up to. See [mergeVersions].
class MergedSubscription {
  const MergedSubscription(
    this.sub, {
    required this.remoteTime,
    required this.changesLocal,
    required this.changesRemote,
  });

  final Subscription sub;

  /// When the account's version was changed.
  final DateTime remoteTime;

  /// Whether this device's version lacks something of it.
  final bool changesLocal;

  /// Whether the account's document does.
  final bool changesRemote;

  /// [sub] as the next version of the document. Other devices only take over
  /// a later one.
  Subscription get upload => versionTime(sub).isAfter(remoteTime)
      ? sub
      : sub.copyWith(updatedAt: justAfter(remoteTime));
}

/// When [sub] was last changed.
DateTime versionTime(Subscription sub) => sub.updatedAt ?? sub.createdAt;

/// Bring [local], this device's version of a sub of [uid], together with
/// [remote], the one in the account. Each part is decided on its own:
///
/// - What the user entered: the version changed later counts. Of two from the
///   same moment, the account's.
/// - Who shares it: the account decides, as a split only changes there.
/// - Who sees it: the later choice counts. Of two from the same moment, the
///   one to hide it.
///
/// So it doesn't matter in which order versions meet, or how often.
///
/// [remoteData] is the document [remote] was read from. It can contradict
/// itself: versions before 1.1.0, and members who leave a split, change only
/// some of its fields.
///
/// [forAll]: the last choice made for all subs at once.
/// [keepSplit]: the split of [local] is the more recent one.
/// [former]: people who don't share the sub any more, whatever the account
/// says.
/// [mayBeCopy]: [local] is possibly not the user's own version, but the copy
/// of someone they split it with.
MergedSubscription mergeVersions({
  required String uid,
  required Subscription? local,
  required Subscription remote,
  Map<String, dynamic>? remoteData,
  SharingChoice? forAll,
  bool keepSplit = false,
  Set<String> former = const {},
  bool mayBeCopy = false,
}) {
  final remoteTime = versionTime(remote);
  final mine = local ?? remote;
  final localTime = versionTime(mine);

  if (!_isOwnedBy(uid, mine) || !_isOwnedBy(uid, remote)) {
    // A copy says nothing of its own: it is made from the owner's version, and
    // when it was made doesn't tell from which one. This device makes it again
    // if the one in the account is outdated. Nor does a restored backup of the
    // owner replace the copy.
    return MergedSubscription(
      remote,
      remoteTime: remoteTime,
      changesLocal: local == null || copyDiffers(mine, remote),
      changesRemote: false,
    );
  }

  final isCopy = mayBeCopy && looksLikeCopy(mine, remote);
  final localIsLater = !isCopy && localTime.isAfter(remoteTime);
  final split = [
    for (final e in (keepSplit ? mine : remote).splitWith ??
        const <Map<String, dynamic>>[])
      if (!former.contains(e['uid'])) e,
  ];
  var sharing =
      isCopy ? remote.sharing : laterChoice(mine.sharing, remote.sharing);
  // Splitting a private sub made it visible, so then it isn't a choice.
  var fromBefore = mine.sharingFromBefore &&
      remote.sharingFromBefore &&
      !mine.isSplit &&
      !remote.isSplit;
  if (fromBefore && !isCopy) {
    // Neither says when it was chosen, only what held at that version.
    sharing = switch (localTime.compareTo(remoteTime)) {
      > 0 => mine.sharing,
      < 0 => remote.sharing,
      _ => mine.sharedWithAll ? remote.sharing : mine.sharing,
    };
  }
  if (forAll != null &&
      (!remote.createdAt.isAfter(forAll.at!) ||
          _followsEarlier(sharing, remote, forAll))) {
    sharing = laterChoice(forAll, sharing);
    fromBefore = false;
  }
  final sub = (localIsLater ? mine : remote).copyWith(
    ownerUid: uid,
    splitWith: split,
    clearSplitWith: split.isEmpty,
    sharing: sharing,
  )..sharingFromBefore = fromBefore;
  return MergedSubscription(
    sub,
    remoteTime: remoteTime,
    changesLocal: local == null ||
        isCopy ||
        remoteTime.isAfter(localTime) ||
        // Changed on two devices at the same moment: the account's counts.
        !localIsLater && !_sameEntries(local, remote) ||
        sub.sharing != local.sharing ||
        !sameSplit(split, local.splitWith),
    changesRemote: localIsLater ||
        sub.sharing != remote.sharing ||
        !keepSplit && !sameSplit(split, remote.splitWith) ||
        remoteData != null && !_saysWhoSees(remoteData, sub),
  );
}

/// Whether the user entered the same in [a] and [b].
bool _sameEntries(Subscription a, Subscription b) =>
    !copyDiffers(a.sharedLike(b)..ownerUid = b.ownerUid, b);

bool _isOwnedBy(String uid, Subscription sub) =>
    sub.ownerUid == null || sub.ownerUid == uid;

/// Whether [sub] was added after the choice [forAll], on a device that hadn't
/// heard of it: its own then is an earlier one for all subs, from before it
/// existed.
bool _followsEarlier(
  SharingChoice sharing,
  Subscription sub,
  SharingChoice forAll,
) {
  final at = sharing.at;
  return at != null && at.isBefore(sub.createdAt) && at.isBefore(forAll.at!);
}

/// Whether the document [data] says about who sees [sub] what [sub] does.
bool _saysWhoSees(Map<String, dynamic> data, Subscription sub) =>
    data['householdVisible'] == sub.householdVisible &&
    (data['sharedWithAll'] ?? sub.sharedWithAll) == sub.sharedWithAll;

/// The changes to the document [data] of a sub once nobody shares it any more.
Map<String, dynamic> withoutSplit(Map<String, dynamic> data) => {
      'splitWith': null,
      'householdVisible':
          data['householdVisible'] != false && data['sharedWithAll'] != false,
      'updatedAt': justAfterDoc(data).toUtc().toIso8601String(),
    };
