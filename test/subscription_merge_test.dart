import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/utils/subscription_merge.dart';
import 'package:monthglass/utils/sync_time.dart';

const _me = 'uid-a';

Subscription _sub({
  double price = 100,
  int changed = 0,
  bool shared = true,
  int? chosen,
  List<Map<String, dynamic>>? split,
}) =>
    Subscription(
      id: 'gym',
      name: 'Gym',
      price: price,
      billingCycle: BillingCycle.monthly,
      firstBillDate: DateTime(2026, 6),
      category: SubscriptionCategory.other,
      createdAt: DateTime(2026),
      updatedAt: _at(changed),
      ownerUid: _me,
      splitWith: split,
      sharedWithAll: shared,
      sharingChosenAt: chosen == null ? null : _at(chosen),
    );

DateTime _at(int minute) => DateTime(2026, 12).add(Duration(minutes: minute));

List<Map<String, dynamic>> _with(String uid, {bool accepted = true}) => [
      {'uid': uid, 'sharePercent': 50.0, 'accepted': accepted},
    ];

/// Fields that only versions since 1.1.0 write.
const _newFields = {'sharedWithAll', 'sharingChosenAt'};

MergedSubscription _merge(Subscription local, Map<String, dynamic> data) =>
    mergeVersions(
      uid: _me,
      local: local,
      remote: Subscription.fromJson(data),
      remoteData: data,
    );

void main() {
  group('what counts', () {
    test('the later edit, choice and the split of the account, each on its own',
        () {
      final merged = _merge(
        _sub(price: 120, changed: 20, chosen: 5),
        _sub(changed: 10, shared: false, chosen: 9, split: _with('b')).toJson(),
      );
      expect(merged.sub.price, 120);
      expect(merged.sub.sharedWithAll, isFalse);
      expect(merged.sub.splitWith, _with('b'));
      expect(merged.sub.householdVisible, isTrue);
      expect((merged.changesLocal, merged.changesRemote), (true, true));
      expect(merged.upload.updatedAt, _at(20));
    });

    test('a choice alone is uploaded just after the version there', () {
      final merged = _merge(
        _sub(changed: 3, shared: false, chosen: 20),
        _sub(price: 120, changed: 10).toJson(),
      );
      expect((merged.sub.price, merged.sub.sharedWithAll), (120, false));
      expect(merged.upload.updatedAt, justAfter(_at(10)));
    });

    test('of two choices from the same moment, the one to hide it', () {
      for (final hidesHere in [true, false]) {
        final merged = _merge(
          _sub(shared: !hidesHere, chosen: 5),
          _sub(shared: hidesHere, chosen: 5).toJson(),
        );
        expect(merged.sub.sharedWithAll, isFalse);
      }
    });

    test('a choice for all subs covers those from before it', () {
      MergedSubscription merged(int minute, {int? chosen}) {
        final remote = _sub(chosen: chosen);
        return mergeVersions(
          uid: _me,
          local: null,
          remote: remote,
          remoteData: remote.toJson(),
          forAll: (withAll: false, at: _at(minute)),
        );
      }

      expect(merged(10).sub.sharedWithAll, isFalse);
      expect(merged(10).changesRemote, isTrue);
      expect(merged(10, chosen: 5).sub.sharedWithAll, isFalse);
      expect(merged(10, chosen: 11).sub.sharedWithAll, isTrue);
      // Added after it.
      expect(merged(-1000000).sub.sharedWithAll, isTrue);
    });

    test('a choice for all subs covers a later one that follows another', () {
      for (final (chosen, visible) in [(3, false), (9, true)]) {
        final remote = _sub(chosen: chosen).copyWith(createdAt: _at(8));
        final merged = mergeVersions(
          uid: _me,
          local: remote,
          remote: remote,
          remoteData: remote.toJson(),
          forAll: (withAll: false, at: _at(5)),
        );
        expect(merged.sub.sharedWithAll, visible, reason: '$chosen');
        expect(merged.changesRemote, !visible);
      }
    });

    test('nothing to do when both are the same', () {
      for (final sub in [
        _sub(),
        _sub(shared: false, chosen: 1),
        _sub(split: _with('b')),
        _sub(shared: false, chosen: 1, split: _with('b')),
      ]) {
        final merged = _merge(sub, sub.toJson());
        expect((merged.changesLocal, merged.changesRemote), (false, false));
      }
    });

    test('the split here, when the version of the account is an old one', () {
      final old = _sub(changed: 1);
      final merged = mergeVersions(
        uid: _me,
        local: _sub(changed: 2, split: _with('b')),
        remote: old,
        remoteData: old.toJson(),
        keepSplit: true,
      );
      expect(merged.sub.splitWith, _with('b'));
      expect(merged.changesLocal, isFalse);
    });

    test("a member's copy is replaced as a whole", () {
      final copy = _sub(price: 50, changed: 5).copyWith(ownerUid: 'b');
      final merged = _merge(copy, _sub(changed: 9).toJson());
      expect((merged.sub.price, merged.sub.ownerUid), (100, _me));
      expect(merged.changesRemote, isFalse);
    });
  });

  test('what the user does counts as later than what the app made of it', () {
    final before = _at(0);
    for (final passed in [
      const Duration(days: -1),
      Duration.zero,
      const Duration(microseconds: 500),
      const Duration(milliseconds: 1),
    ]) {
      final edited = userTime(previous: before, now: before.add(passed));
      expect(edited.isAfter(justAfter(before)), isTrue, reason: '$passed');
    }
    expect(userTime(previous: before, now: _at(1)), _at(1));
  });

  group('documents of versions before 1.1.0', () {
    Map<String, dynamic> old(Subscription sub, {required bool visible}) => {
          ...sub.toJson()..removeWhere((key, _) => _newFields.contains(key)),
          'updatedAt': sub.updatedAt!.toIso8601String(),
          'householdVisible': visible,
        };

    test('hidden: since the last change at the latest', () {
      final sub = Subscription.fromJson(old(_sub(changed: 7), visible: false));
      expect(sub.sharing, (withAll: false, at: _at(7)));
    });

    test('shown: before any choice made since', () {
      final sub = Subscription.fromJson(old(_sub(changed: 7), visible: true));
      expect(sub.sharing, (withAll: true, at: null));
    });

    test('are left as they are when nothing has changed', () {
      for (final visible in [true, false]) {
        final data = old(_sub(changed: 7), visible: visible);
        final merged = _merge(Subscription.fromJson(data), data);
        expect((merged.changesLocal, merged.changesRemote), (false, false));
      }
    });

    test('one hidden there after a choice made here stays hidden', () {
      final data = {
        ..._sub(chosen: 3).toJson(),
        'householdVisible': false,
        'updatedAt': _at(8).toIso8601String(),
      };
      final merged = _merge(_sub(chosen: 3), data);
      expect(merged.sub.sharing, (withAll: false, at: _at(8)));
      expect(merged.changesRemote, isTrue);
    });

    test('one hidden here is not shown by an old state from there', () {
      final data = {
        ..._sub(shared: false, chosen: 3).toJson(),
        'householdVisible': true,
        'updatedAt': _at(8).toIso8601String(),
      };
      final merged = _merge(_sub(shared: false, chosen: 3), data);
      expect(merged.sub.householdVisible, isFalse);
      expect(merged.upload.toJson()['householdVisible'], isFalse);
    });
  });

  test('a sub whose split ended goes back to what was chosen', () {
    for (final shared in [true, false]) {
      final split = _sub(shared: shared, chosen: 1, split: _with('b')).toJson();
      expect(split['householdVisible'], isTrue);
      // The owner ends it.
      final ended = {...split, ...withoutSplit(split)};
      expect(ended['householdVisible'], shared);
      expect(_merge(Subscription.fromJson(ended), ended).changesRemote, isFalse);
      // The member leaves it, and can't change more than this.
      final left = {...split, 'splitWith': null};
      final merged = _merge(Subscription.fromJson(split), left);
      expect(merged.changesRemote, !shared);
      expect(merged.upload.toJson()['householdVisible'], shared);
    }
  });

  group('any order of events on several devices', () {
    test('ends with the last edit and the last choice everywhere', () {
      for (var seed = 0; seed < 500; seed++) {
        final world = _World(seed, oldPhones: 0)..run(40);
        final reason = 'seed $seed\n${world.log.join('\n')}';
        world.settle();
        final end = Subscription.fromJson(world.doc);
        expect(end.price, world.lastPrice, reason: reason);
        expect(end.sharedWithAll, world.lastChoice, reason: reason);
        expect(end.splitWith ?? const [], world.lastSplit, reason: reason);
        expect(
          world.doc['householdVisible'],
          world.lastChoice || world.lastSplit.isNotEmpty,
          reason: reason,
        );
        for (final phone in world.phones) {
          expect(phone.current.toJson(), end.toJson(), reason: reason);
        }
      }
    });

    test('ends the same everywhere when some happen at the same moment', () {
      for (var seed = 0; seed < 500; seed++) {
        final world = _World(seed, oldPhones: 0, pause: 0)..run(40);
        final reason = 'seed $seed\n${world.log.join('\n')}';
        world.settle();
        for (final phone in world.phones) {
          expect(
            phone.current.toJson(),
            Subscription.fromJson(world.doc).toJson(),
            reason: reason,
          );
        }
      }
    });

    test('settles with an older version among them, too', () {
      for (var seed = 0; seed < 500; seed++) {
        final world = _World(seed, oldPhones: 1)..run(40);
        final reason = 'seed $seed\n${world.log.join('\n')}';
        world.settle();
        final end = Subscription.fromJson(world.doc);
        for (final phone in world.phones) {
          expect(phone.current.price, end.price, reason: reason);
          expect(
            phone.current.householdVisible,
            end.householdVisible,
            reason: reason,
          );
        }
        expect(world.doc['householdVisible'], end.householdVisible);
      }
    });
  });
}

/// A sub in the account, the owner's phones, and a member it can be split with.
class _World {
  _World(int seed, {required int oldPhones, this.pause = 1}) : _random = Random(seed) {
    for (var i = 0; i < 3; i++) {
      phones.add(i < oldPhones ? _OldPhone(this) : _Phone(this));
    }
  }

  final Random _random;

  /// How many minutes pass between two events at least.
  final int pause;
  final phones = <_Device>[];
  final log = <String>[];

  /// The document, and the versions of it that listeners still have to hear
  /// about.
  Map<String, dynamic> doc = _sub().toJson();
  int version = 0;

  int minute = 1;
  double lastPrice = 100;
  bool lastChoice = true;
  List<Map<String, dynamic>> lastSplit = const [];

  void write(Map<String, dynamic> data) {
    doc = jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
    version++;
    // Asks for this again and again if two devices don't agree.
    if (version > 1000) fail('never settles:\n${log.join('\n')}');
  }

  void run(int steps) {
    for (var i = 0; i < steps; i++) {
      minute += pause + _random.nextInt(5 * pause + 2 * (1 - pause));
      _step(phones[_random.nextInt(phones.length)]);
    }
  }

  void _step(_Device phone) {
    final split = Subscription.fromJson(doc).splitWith ?? const [];
    final now = _at(minute);
    final name = 'phone ${phones.indexOf(phone)}';
    switch (_random.nextInt(10)) {
      case 0 || 1:
        lastPrice = 1 + _random.nextInt(500) / 1;
        log.add('$minute $name price $lastPrice');
        phone.edit(lastPrice, now);
      case 2 || 3:
        lastChoice = _random.nextBool();
        log.add('$minute $name shared: $lastChoice');
        phone.choose(now, shared: lastChoice);
      case 4 when phone.online:
        log.add('$minute $name proposes');
        phone.changeSplit(_with('b', accepted: false));
        lastSplit = _with('b', accepted: false);
      case 5 when phone.online && split.isNotEmpty:
        log.add('$minute $name ends the split');
        phone.changeSplit(const []);
        lastSplit = const [];
      case 6 when split.isNotEmpty:
        final accepts = _random.nextBool();
        log.add('$minute the member ${accepts ? 'accepts' : 'leaves'}');
        lastSplit = accepts ? _with('b') : const [];
        write({
          ...doc,
          'splitWith': accepts ? lastSplit : null,
          'updatedAt': justAfterDoc(doc).toUtc().toIso8601String(),
        });
      case 7:
        phone.online = !phone.online;
        log.add('$minute $name ${phone.online ? 'online' : 'offline'}');
      case 8 || 9 when phone.online:
        phone.sync();
    }
  }

  /// Everyone is online, and hears of everything.
  void settle() {
    for (final phone in phones) {
      phone.online = true;
    }
    while (phones.any((p) => p.sync())) {}
  }
}

abstract class _Device {
  _Device(this.world);

  final _World world;
  bool online = true;
  bool waiting = false;
  int seen = 0;

  Subscription get current;
  void edit(double price, DateTime now);
  void choose(DateTime now, {required bool shared});
  void changeSplit(List<Map<String, dynamic>> split);
  void upload();
  void receive();

  void changed() {
    waiting = true;
    if (online) upload();
  }

  /// Whether there was something to do.
  bool sync() {
    final behind = seen < world.version;
    if (behind) receive();
    seen = world.version;
    final uploads = waiting;
    if (uploads) upload();
    return behind || uploads;
  }
}

/// Does what the app does now.
class _Phone extends _Device {
  _Phone(super.world);

  @override
  Subscription current = _sub();

  @override
  void edit(double price, DateTime now) {
    current = current.copyWith(price: price, updatedAt: now);
    changed();
  }

  @override
  void choose(DateTime now, {required bool shared}) {
    current = current.copyWith(sharing: (withAll: shared, at: now));
    changed();
  }

  @override
  void changeSplit(List<Map<String, dynamic>> split) {
    final merged = _merge(current, world.doc);
    current = merged.upload.copyWith(
      splitWith: split,
      clearSplitWith: split.isEmpty,
    );
    world.write(current.toJson());
    waiting = false;
  }

  @override
  void upload() {
    final merged = _merge(current, world.doc);
    if (merged.changesRemote) world.write(merged.upload.toJson());
    current = merged.changesRemote ? merged.upload : merged.sub;
    waiting = false;
  }

  @override
  void receive() {
    final merged = _merge(current, world.doc);
    current = merged.sub;
    waiting |= merged.changesRemote;
  }
}

/// Does what version 1.0.8 did: the later version counts as a whole, and an
/// upload replaces every field that version knows.
class _OldPhone extends _Device {
  _OldPhone(super.world);

  Map<String, dynamic> _data = _sub().toJson()
    ..removeWhere((key, _) => _newFields.contains(key));

  @override
  Subscription get current => Subscription.fromJson(_data);

  void _save(Map<String, dynamic> changes, DateTime now) {
    _data = {..._data, ...changes, 'updatedAt': now.toIso8601String()};
    changed();
  }

  @override
  void edit(double price, DateTime now) => _save({'price': price}, now);

  @override
  void choose(DateTime now, {required bool shared}) =>
      _save({'householdVisible': shared || current.isSplit}, now);

  @override
  void changeSplit(List<Map<String, dynamic>> split) {
    // Not merged first, as only the later version counts.
    receive();
    _save(
      {
        'splitWith': split.isEmpty ? null : split,
        if (split.isNotEmpty) 'householdVisible': true,
      },
      _at(world.minute),
    );
  }

  @override
  void upload() {
    world.write({...world.doc, ..._data});
    waiting = false;
  }

  @override
  void receive() {
    final remote = Subscription.fromJson(world.doc);
    if (versionTime(remote).isAfter(versionTime(current))) {
      _data = {...world.doc}
        ..removeWhere((key, _) => _newFields.contains(key));
    }
  }
}
