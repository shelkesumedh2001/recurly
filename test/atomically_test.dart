import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/utils/atomically.dart';

import 'helpers/fakes.dart';

/// Answers each transaction with the next of [codes] once its change has run,
/// and lets it through when there are none left.
class _Refusing extends NoUploads {
  _Refusing(super.real, this.codes);

  final List<String> codes;

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    final result = await transactionHandler(_NoTransaction());
    if (codes.isEmpty) return result;
    throw FirebaseException(plugin: 'firestore', code: codes.removeAt(0));
  }
}

class _NoTransaction extends Fake implements Transaction {}

void main() {
  Future<(Object?, int)> run(
    List<String> codes, {
    String? refusedRead,
  }) async {
    var tries = 0;
    try {
      final result = await atomically(
        _Refusing(FakeFirebaseFirestore(), codes),
        (tx) async {
          tries++;
          if (refusedRead != null) {
            throw FirebaseException(plugin: 'firestore', code: refusedRead);
          }
          return 'done';
        },
        limit: const Duration(seconds: 1),
      );
      return (result, tries);
    } on FirebaseException catch (e) {
      return (e.code, tries);
    }
  }

  const refused = 'permission-denied';

  test('tries again when a write was refused', () async {
    expect(await run([]), ('done', 1));
    expect(await run([refused, refused]), ('done', 3));
  });

  test('gives up when it keeps being refused', () async {
    expect(await run(List.filled(9, refused, growable: true)), (refused, 5));
    await expectLater(
      atomically(
        _Refusing(FakeFirebaseFirestore(), List.filled(9, refused, growable: true)),
        (tx) async {},
        limit: const Duration(seconds: 1),
      ),
      throwsA(isA<WriteRefused>()),
    );
  });

  test('takes a refused read for an answer', () async {
    expect(await run([], refusedRead: refused), (refused, 1));
  });

  test('leaves other errors to the caller', () async {
    expect(await run(['unavailable']), ('unavailable', 1));
  });
}
