import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/services/auth_service.dart';

/// A connection that takes requests but never answers.
// ignore: avoid_implementing_value_types
class _Silent extends Fake implements FirebaseFirestore {
  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _SilentCollection();
}

// ignore: subtype_of_sealed_class
class _SilentCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) =>
      _SilentDocument();
}

// ignore: subtype_of_sealed_class
class _SilentDocument extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      Completer<DocumentSnapshot<Map<String, dynamic>>>().future;
}

void main() {
  late FakeFirebaseFirestore fs;
  setUp(() => fs = FakeFirebaseFirestore());

  Future<bool> ensure({String name = 'Sam', FirebaseFirestore? on}) =>
      ensureUserProfileDoc(
        on ?? fs,
        uid: 'u1',
        displayName: name,
        email: 'sam@example.com',
        now: DateTime(2026, 11, 17),
      );

  test('creates a missing profile (interrupted sign-up)', () async {
    expect(await ensure(), isTrue);
    final doc = await fs.collection('users').doc('u1').get();
    expect(doc.exists, isTrue);
    expect(doc.data()!['displayName'], 'Sam');
    expect(doc.data()!['email'], 'sam@example.com');
    expect(doc.data()!['isPro'], false);
    expect(doc.data()!.containsKey('householdId'), isFalse);
  });

  test('leaves an existing profile alone (keeps householdId, name)', () async {
    await fs.collection('users').doc('u1').set({
      'uid': 'u1',
      'displayName': 'Original',
      'householdId': 'h1',
      'createdAt': '2026-01-01T00:00:00.000',
    });
    expect(await ensure(name: 'Other'), isFalse);
    final data = (await fs.collection('users').doc('u1').get()).data()!;
    expect(data['displayName'], 'Original');
    expect(data['householdId'], 'h1');
    expect(data['createdAt'], '2026-01-01T00:00:00.000');
  });

  test('idempotent: calling twice writes once', () async {
    await ensure();
    await ensure(name: 'Changed');
    final data = (await fs.collection('users').doc('u1').get()).data()!;
    expect(data['displayName'], 'Sam');
  });

  test('does not take the name from a profile created at the same time',
      () async {
    await ensure(name: '');
    final profile = fs.collection('users').doc('u1');
    final data = (await profile.get()).data()!;
    expect(data.containsKey('displayName'), isFalse);
  });

  test('gives a name to a profile created before it was known', () async {
    await ensure(name: '');
    final profile = fs.collection('users').doc('u1');
    await profile.update({'householdId': 'h1'});
    expect(await ensure(), isFalse);
    final data = (await profile.get()).data()!;
    expect(data['displayName'], 'Sam');
    expect(data['householdId'], 'h1');
  });

  testWidgets('gives up on a connection that never answers', (tester) async {
    Object? error;
    unawaited(
      ensure(on: _Silent()).then((_) {}, onError: (Object e) => error = e),
    );
    await tester.pump(const Duration(seconds: 11));
    expect(error, isA<TimeoutException>());
  });

  group('after signing in', () {
    test('a step that fails does not keep the next from running', () async {
      var ran = false;
      final done = await attemptAll([
        () async => throw Exception('no network'),
        () async => ran = true,
      ]);
      expect(ran, isTrue);
      expect(done, isFalse);
    });

    test('a lost connection does not hold the user up', () async {
      final answer = Completer<void>();
      var ran = false;
      final done = await attemptAll(
        [() => answer.future, () async => ran = true],
        limit: const Duration(milliseconds: 20),
      );
      expect(done, isFalse);
      expect(ran, isFalse);

      answer.complete();
      await pumpEventQueue();
      expect(ran, isTrue);
    });

    test('says when all of it is done', () async {
      expect(await attemptAll([() async {}, () async {}]), isTrue);
    });
  });
}
