import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../models/subscription.dart';
import '../utils/constants.dart';

/// What this device remembers about the accounts used on it: whose data it
/// holds, and which subscriptions each account's cloud is known to have.
///
/// Kept in the schema box, which holds plain values.
class AccountLedger {
  factory AccountLedger() => _instance;
  AccountLedger._();
  static final AccountLedger _instance = AccountLedger._();

  static const String _ownerKey = 'dataOwner';
  static const String _unverifiedKey = 'unverified';
  static String _syncedKey(String uid) => 'synced:$uid';
  static String _sharingKey(String uid) => 'sharing:$uid';
  static const String _oldSettingKey = 'sharedSetting';

  Box<dynamic>? _debugBox;

  /// Test-only: use [box] instead of the app's schema box.
  @visibleForTesting
  // ignore: use_setters_to_change_properties
  void debugSetBox(Box<dynamic>? box) => _debugBox = box;

  /// Null before the database is initialised.
  Box<dynamic>? get _box =>
      _debugBox ??
      (Hive.isBoxOpen(AppConstants.schemaBox)
          ? Hive.box<dynamic>(AppConstants.schemaBox)
          : null);

  /// The account the local data belongs to. It stays set after signing out,
  /// as the data stays too. Null when no account has been used here.
  String? get dataOwner => _box?.get(_ownerKey) as String?;

  Future<void> setDataOwner(String? uid) async {
    if (uid == null) {
      await _box?.delete(_ownerKey);
    } else {
      await _box?.put(_ownerKey, uid);
    }
  }

  /// Ids of the subscriptions [uid]'s cloud is known to have had. One that is
  /// missing there now was deleted on another device; one that isn't in here
  /// was never uploaded.
  Set<String> syncedIds(String uid) =>
      ((_box?.get(_syncedKey(uid)) as List?) ?? const <dynamic>[])
          .cast<String>()
          .toSet();

  Future<void> addSynced(String uid, Iterable<String> ids) async {
    final known = syncedIds(uid);
    final before = known.length;
    known.addAll(ids);
    if (known.length != before) await _save(uid, known);
  }

  Future<void> removeSynced(String uid, Iterable<String> ids) async {
    final known = syncedIds(uid);
    final before = known.length;
    known.removeAll(ids.toSet());
    if (known.length != before) await _save(uid, known);
  }

  /// Subs that were on this device before it kept this ledger and may be
  /// another member's copies rather than the account's own version.
  Set<String> get unverified =>
      ((_box?.get(_unverifiedKey) as List?) ?? const <dynamic>[])
          .cast<String>()
          .toSet();

  Future<void> setUnverified(Set<String> ids) async {
    if (ids.isEmpty) {
      if (_box?.containsKey(_unverifiedKey) ?? false) {
        await _box?.delete(_unverifiedKey);
      }
    } else {
      await _box?.put(_unverifiedKey, ids.toList());
    }
  }

  /// The last choice [uid] made for all their subs at once, as far as this
  /// device knows, or null. It also counts for those that reach it only later.
  SharingChoice? sharingChoice(String uid) {
    final raw = _box?.get(_sharingKey(uid));
    if (raw is! Map) return null;
    return (withAll: raw['withAll'] as bool, at: raw['at'] as DateTime);
  }

  Future<void> setSharingChoice(String uid, SharingChoice choice) async =>
      _box?.put(_sharingKey(uid), {
        'withAll': choice.withAll,
        // As exact as it is after a restart, and in the profile.
        'at': DateTime.fromMillisecondsSinceEpoch(
          choice.at!.millisecondsSinceEpoch,
        ),
      });

  /// Whether an account other than [uid] made such a choice here. The setting
  /// on the device is theirs, then.
  bool othersChoseSharing(String uid) =>
      _box?.keys.any(
        (key) =>
            key is String &&
            key.startsWith(_sharingKey('')) &&
            key != _sharingKey(uid),
      ) ??
      false;

  /// Note the [setting] of the device from before accounts had their own. It
  /// was the one of all accounts used here, and stays that until they choose.
  Future<void> noteSharedSetting({required bool setting}) async {
    if (_box?.containsKey(_oldSettingKey) ?? true) return;
    if (othersChoseSharing('')) return;
    await _box?.put(_oldSettingKey, setting);
  }

  /// Whether [uid] lets their household see all subs, as far as this device
  /// knows. [setting] is the one on the device.
  bool sharesAll(String uid, {required bool setting}) {
    final choice = sharingChoice(uid);
    if (choice != null) return choice.withAll;
    if (!othersChoseSharing(uid)) return setting;
    return _box?.get(_oldSettingKey) as bool? ?? true;
  }

  /// The name [uid] gave at sign-up, while it hasn't reached their profile.
  String? pendingName(String uid) => _box?.get('name:$uid') as String?;

  Future<void> setPendingName(String uid, String? name) async => name == null
      ? await _box?.delete('name:$uid')
      : await _box?.put('name:$uid', name);

  /// Who the user's own name for the other member of the household is for. Null
  /// if that was given before this was noted, empty if they have gone.
  String? get namedMember => _box?.get('namedMember') as String?;

  Future<void> setNamedMember(String uid) async =>
      _box?.put('namedMember', uid);

  /// Forget what [uid]'s cloud holds, so nothing local counts as deleted.
  Future<void> forgetSynced(String uid) async =>
      _box?.delete(_syncedKey(uid));

  Future<void> _save(String uid, Set<String> ids) async =>
      _box?.put(_syncedKey(uid), ids.toList());
}
