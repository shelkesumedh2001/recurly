import 'package:cloud_firestore/cloud_firestore.dart';

/// A write that kept being refused although [atomically] could read what it
/// depends on: others were quicker each time.
class WriteRefused extends FirebaseException {
  WriteRefused()
      : super(
          plugin: 'cloud_firestore',
          code: 'permission-denied',
          message: 'Someone else changed it at the same moment. Try again.',
        );
}

/// Run [change] as a transaction: all of its writes or none. Each try may
/// take up to [limit].
///
/// The rules compare a write with the documents as they are when it arrives.
/// If someone else changed one of them after [change] had read it, they can
/// refuse the write, where Firestore would otherwise start the transaction
/// over. So a refused write is tried again with what is there now, and ends in
/// [WriteRefused] when it keeps being refused. A refused read stands at once.
Future<T> atomically<T>(
  FirebaseFirestore firestore,
  TransactionHandler<T> change, {
  required Duration limit,
}) async {
  for (var attempt = 1;; attempt++) {
    var onlyWritesLeft = false;
    try {
      return await firestore.runTransaction((tx) async {
        final result = await change(tx);
        onlyWritesLeft = true;
        return result;
      }).timeout(limit);
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied' || !onlyWritesLeft) rethrow;
      if (attempt == 5) throw WriteRefused();
    }
  }
}
