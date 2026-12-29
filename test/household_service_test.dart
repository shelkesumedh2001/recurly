import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/services/household_service.dart';
import 'package:monthglass/services/split_service.dart';
import 'package:monthglass/services/sync_service.dart';

import 'helpers/fakes.dart';

const _ana = 'uid-ana';
const _ben = 'uid-ben';
const _cara = 'uid-cara';

/// Joining, leaving and disbanding write to several documents. Whatever comes
/// in between, nobody may end up half in a household.
void main() {
  late FakeFirebaseFirestore fs;

  DocumentReference<Map<String, dynamic>> profile(String uid) =>
      fs.collection('users').doc(uid);
  DocumentReference<Map<String, dynamic>> flat() =>
      fs.collection('households').doc('h');
  DocumentReference<Map<String, dynamic>> invite([String code = 'ABC234']) =>
      fs.collection('invites').doc(code);

  Future<List<Object?>> members() async =>
      ((await flat().get()).data()?['members'] as List?) ?? const [];
  Future<Object?> householdOf(String uid) async =>
      (await profile(uid).get()).data()?['householdId'];
  Future<Object?> nameOf(String uid) async =>
      ((await flat().get()).data()!['memberNames'] as Map?)?[uid];

  setUp(() async {
    fs = FakeFirebaseFirestore();
    SyncService.debugFirestoreOverride = fs;
    SplitService.debugFirestoreOverride = fs;
    await flat().set({
      'name': 'Flat',
      'createdBy': _ana,
      'members': [_ana, _ben],
      'memberNames': {_ana: 'Ana', _ben: 'Ben'},
      'inviteCode': 'ABC234',
    });
    await invite().set({
      'householdId': 'h',
      'createdBy': _ana,
      'expiry': DateTime.now()
          .add(const Duration(hours: 1))
          .toUtc()
          .toIso8601String(),
    });
    for (final (uid, name) in [(_ana, 'Ana'), (_ben, 'Ben')]) {
      await profile(uid).set({
        'displayName': name,
        'email': '$uid@example.com',
        'householdId': 'h',
      });
    }
    await profile(_cara)
        .set({'displayName': 'Cara', 'email': 'c.long.address@example.com'});
  });

  tearDown(() {
    SyncService.debugFirestoreOverride = null;
    SplitService.debugFirestoreOverride = null;
  });

  HouseholdService service([FirebaseFirestore? network]) =>
      HouseholdService.withFirestore(network ?? fs);

  final throwsFirebaseError = throwsA(isA<FirebaseException>());

  group('joining', () {
    test('gives the others the name from the profile', () async {
      final joined = await service().joinHousehold(_cara, 'abc234');
      expect(await members(), [_ana, _ben, _cara]);
      expect(await householdOf(_cara), 'h');
      expect(await nameOf(_cara), 'Cara');
      expect(joined.memberNames[_cara], 'Cara');
    });

    test('is all or nothing, and can be tried again', () async {
      final cut = Profiles(fs, onWrite: {_cara: 'unavailable'});
      await expectLater(
        service(cut).joinHousehold(_cara, 'ABC234'),
        throwsFirebaseError,
      );
      expect(await members(), [_ana, _ben]);
      await service().joinHousehold(_cara, 'ABC234');
      expect(await householdOf(_cara), 'h');
    });

    test('works when someone else joins at the same moment', () async {
      final network = Outrun(
        fs,
        () => flat().update({
          'members': [_ana, _ben, 'uid-dan'],
          'memberNames.uid-dan': 'Dan',
        }),
      );
      final joined = await service(network).joinHousehold(_cara, 'ABC234');
      expect(await members(), [_ana, _ben, 'uid-dan', _cara]);
      expect(joined.members, [_ana, _ben, 'uid-dan', _cara]);
      expect(await householdOf(_cara), 'h');
    });

    test('says so when someone else took the last place', () async {
      final others = [_ana, _ben, 'c', 'd', 'e'];
      await flat().update({'members': others});
      final network = Outrun(
        fs,
        () => flat().update({
          'members': [...others, 'f'],
        }),
      );
      await expectLater(
        service(network).joinHousehold(_cara, 'ABC234'),
        throwsA(
          isA<Exception>().having((e) => '$e', 'message', contains('is full')),
        ),
      );
      expect(await householdOf(_cara), isNull);
    });

    test('completes one that was cut short', () async {
      await flat().update({
        'members': [_ana, _ben, _cara],
      });
      await service().joinHousehold(_cara, 'ABC234');
      expect(await members(), [_ana, _ben, _cara]);
      expect(await householdOf(_cara), 'h');
    });

    test('needs a valid code', () async {
      Future<void> refused(String code, String why) => expectLater(
            service().joinHousehold(_cara, code),
            throwsA(
              isA<Exception>()
                  .having((e) => '$e', 'message', 'Exception: $why'),
            ),
          );
      await refused('XXXXXX', 'Invalid invite code');
      await flat().update({
        'members': [_ana, _ben, 'c', 'd', 'e', 'f'],
      });
      await refused('ABC234', 'Household is full');
      await invite().update({'expiry': '2026-01-01T00:00:00.000Z'});
      await refused('ABC234', 'Invite code has expired');
      expect(await householdOf(_cara), isNull);
    });

    test('waits for a profile that is still missing', () async {
      await profile(_cara).delete();
      final app = HouseholdService.withFirestore(
        fs,
        ensureProfile: (uid) => profile(uid).set({'displayName': 'New'}),
      );
      await app.joinHousehold(_cara, 'ABC234');
      expect(await householdOf(_cara), 'h');
      expect(await nameOf(_cara), 'New');
    });

    test('a new household has the name from the profile, too', () async {
      final own = await service().createHousehold(_cara, 'Home');
      expect(own.memberNames, {_cara: 'Cara'});
    });
  });

  group('leaving', () {
    test('takes both the membership and the household off', () async {
      await service().leaveHousehold(_ben);
      expect(await members(), [_ana]);
      expect(await nameOf(_ben), isNull);
      expect(await householdOf(_ben), isNull);
    });

    test('works when someone else leaves at the same moment', () async {
      await flat().update({
        'members': [_ana, _ben, _cara],
      });
      final network = Outrun(
        fs,
        () => flat().update({
          'members': [_ana, _ben],
        }),
      );
      await service(network).leaveHousehold(_ben);
      expect(await members(), [_ana]);
      expect(await householdOf(_ben), isNull);
    });

    test('changes nothing without a connection', () async {
      final offline = Profiles(fs, onServerRead: 'unavailable');
      await expectLater(
        service(offline).leaveHousehold(_ben),
        throwsFirebaseError,
      );
      expect(await members(), [_ana, _ben]);
      expect(await householdOf(_ben), 'h');
    });

    test('nor when that has not been noticed yet', () async {
      final cut = Profiles(fs, onTransaction: 'unavailable');
      await fs
          .collection('users/$_ben/subscriptions')
          .doc('gym')
          .set({'ownerUid': _ana});
      await expectLater(
        service(cut).leaveHousehold(_ben),
        throwsFirebaseError,
      );
      expect(await members(), [_ana, _ben]);
      expect(await householdOf(_ben), 'h');
      expect(
        (await fs.collection('users/$_ben/subscriptions').get()).docs,
        hasLength(1),
      );
    });

    test('is all or nothing', () async {
      final cut = Profiles(fs, onWrite: {_ben: 'unavailable'});
      await expectLater(
        service(cut).leaveHousehold(_ben),
        throwsFirebaseError,
      );
      expect(await members(), [_ana, _ben]);
    });

    test('works for someone the household no longer lists', () async {
      await flat().update({
        'members': [_ana],
      });
      await service().leaveHousehold(_ben);
      expect(await householdOf(_ben), isNull);
      expect(await members(), [_ana]);
    });
  });

  group('disbanding', () {
    test('removes the household, its invite and everyone from it', () async {
      await service().disbandHousehold(_ana);
      expect((await flat().get()).exists, isFalse);
      expect((await invite().get()).exists, isFalse);
      expect(await householdOf(_ana), isNull);
      expect(await householdOf(_ben), isNull);
    });

    test('changes nothing without a connection', () async {
      final offline = Profiles(fs, onServerRead: 'unavailable');
      await expectLater(
        service(offline).disbandHousehold(_ana),
        throwsFirebaseError,
      );
      expect(await householdOf(_ben), 'h');
      expect((await flat().get()).exists, isTrue);
    });

    test('goes on when a member has left the household by now', () async {
      // Their profile can only be changed while it names this household.
      await profile(_ben).update({'householdId': FieldValue.delete()});
      final rules = Profiles(fs, onWrite: {_ben: 'permission-denied'});
      await service(rules).disbandHousehold(_ana);
      expect((await flat().get()).exists, isFalse);
      expect(await householdOf(_ana), isNull);
    });

    test('goes on when a member has deleted their account', () async {
      final gone = Profiles(fs, onWrite: {_ben: 'not-found'});
      await service(gone).disbandHousehold(_ana);
      expect((await flat().get()).exists, isFalse);
      expect(await householdOf(_ana), isNull);
    });

    test('stops when the connection is lost', () async {
      final cut = Profiles(fs, onWrite: {_ben: 'unavailable'});
      await expectLater(
        service(cut).disbandHousehold(_ana),
        throwsFirebaseError,
      );
      expect((await flat().get()).exists, isTrue);
      expect(await householdOf(_ana), 'h');
    });
  });

  group('a new invite code', () {
    test('replaces the old one', () async {
      final code = await service().refreshInviteCode(_ana);
      expect((await flat().get()).data()!['inviteCode'], code);
      expect((await invite(code).get()).data()!['householdId'], 'h');
      expect((await invite().get()).exists, isFalse);
    });

    test('is all or nothing', () async {
      final cut = Profiles(fs, onHouseholdWrite: 'unavailable');
      await expectLater(
        service(cut).refreshInviteCode(_ana),
        throwsFirebaseError,
      );
      expect((await invite().get()).exists, isTrue);
    });
  });

  group('a household that is gone or no longer lists someone', () {
    test('is taken off their profile', () async {
      await flat().update({
        'members': [_ana],
      });
      expect(await service().dropStaleMembership(_ben, 'h'), isTrue);
      expect(await householdOf(_ben), isNull);

      await flat().delete();
      expect(await service().dropStaleMembership(_ana, 'h'), isTrue);
      expect(await householdOf(_ana), isNull);
    });

    test('but not while they are in it, or in another one', () async {
      expect(await service().dropStaleMembership(_ben, 'h'), isFalse);
      expect(await householdOf(_ben), 'h');
      expect(await service().dropStaleMembership(_ben, 'former'), isFalse);
      expect(await householdOf(_ben), 'h');
    });

    test('and not without a connection', () async {
      await flat().delete();
      final offline = Profiles(fs, onServerRead: 'unavailable');
      await expectLater(
        () => service(offline).dropStaleMembership(_ben, 'h'),
        throwsFirebaseError,
      );
      expect(await householdOf(_ben), 'h');
    });
  });

  group("a member's own name", () {
    test('is corrected again after leaving and coming back', () async {
      final app = service();
      await app.updateMemberName(_ben, 'h', 'Ben');
      await flat().update({'memberNames.$_ben': 'ben.long.address'});
      await app.updateMemberName(_ben, 'h', 'Ben');
      expect(await nameOf(_ben), 'Ben');
    });

    test('is not sent over and over when it is refused', () async {
      final refusing =
          service(Profiles(fs, onHouseholdWrite: 'permission-denied'));
      await expectLater(
        refusing.updateMemberName(_ben, 'h', 'Benny'),
        throwsFirebaseError,
      );
      await refusing.updateMemberName(_ben, 'h', 'Benny');
      expect(await nameOf(_ben), 'Ben');
    });
  });

  group('splits', () {
    DocumentReference<Map<String, dynamic>> gymOf(String uid) =>
        profile(uid).collection('subscriptions').doc('gym');

    setUp(() async {
      await gymOf(_ben).set({
        'id': 'gym',
        'ownerUid': _ben,
        'splitWith': [
          {'uid': _ana, 'sharePercent': 50.0, 'accepted': true},
        ],
        'updatedAt': '2026-12-01T10:00:00.000Z',
      });
    });

    test('go when their owner leaves', () async {
      await service().leaveHousehold(_ben);
      expect((await gymOf(_ben).get()).data()!['splitWith'], isNull);
    });

    test('stay when leaving fails', () async {
      final cut = Profiles(fs, onWrite: {_ben: 'unavailable'});
      await expectLater(
        service(cut).leaveHousehold(_ben),
        throwsFirebaseError,
      );
      expect((await gymOf(_ben).get()).data()!['splitWith'], hasLength(1));
    });

    test('have to be left before the household is', () async {
      SplitService.debugFirestoreOverride = Offline(fs);
      await expectLater(service().leaveHousehold(_ben), throwsFirebaseError);
      expect(await members(), [_ana, _ben]);
    });

    test('of a new household are not cleaned up with the old one', () async {
      await service().cleanupOwnSplitData(_ben);
      expect((await gymOf(_ben).get()).data()!['splitWith'], hasLength(1));
    });
  });

  group('someone who is in a household already', () {
    setUp(() async {
      await fs.collection('households').doc('other').set({
        'name': 'Other',
        'createdBy': _cara,
        'members': [_cara],
        'memberNames': <String, String>{},
        'inviteCode': 'XYZ789',
      });
      await invite('XYZ789').set({
        'householdId': 'other',
        'createdBy': _cara,
        'expiry': '2999-01-01T00:00:00.000Z',
      });
    });

    test('is not put in a second one', () async {
      await expectLater(
        service().joinHousehold(_ben, 'XYZ789'),
        throwsException,
      );
      await expectLater(service().createHousehold(_ben, 'New'), throwsException);
      expect(await householdOf(_ben), 'h');
      expect(await members(), [_ana, _ben]);
    });

    test('can join when that one is gone', () async {
      await flat().delete();
      await service().joinHousehold(_ben, 'XYZ789');
      expect(await householdOf(_ben), 'other');
    });
  });

  test('disbanding that fails leaves everyone in', () async {
    final cut = Profiles(fs, onHouseholdWrite: 'unavailable');
    await expectLater(
      service(cut).disbandHousehold(_ana),
      throwsFirebaseError,
    );
    expect(await householdOf(_ben), 'h');
    expect(await householdOf(_ana), 'h');
  });
}
