import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:monthglass/services/notification_service.dart';

/// [_real] without a connection: nothing can be read or written.
class Offline extends NoUploads {
  Offline(super.real);

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      throw FirebaseException(plugin: 'firestore', code: 'unavailable');

  @override
  WriteBatch batch() =>
      throw FirebaseException(plugin: 'firestore', code: 'unavailable');
}

/// [_real], where uploading fails.
// ignore: avoid_implementing_value_types
class NoUploads implements FirebaseFirestore {
  NoUploads(this._real);

  final FirebaseFirestore _real;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _real.collection(path);

  @override
  WriteBatch batch() => _real.batch();

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async =>
      throw FirebaseException(plugin: 'firestore', code: 'unavailable');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

/// [_real], where [during] happens while an upload is under way.
class WhileUploading extends NoUploads {
  WhileUploading(super.real, this.during);

  final Future<void> Function() during;

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    final result = await _real.runTransaction(transactionHandler);
    await during();
    return result;
  }
}

/// [_real], where the first [failures] reads of a collection fail.
class FailFirstReads extends NoUploads {
  FailFirstReads(super.real, this.failures);

  int failures;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) {
    if (failures-- > 0) {
      throw FirebaseException(plugin: 'firestore', code: 'unavailable');
    }
    return _real.collection(path);
  }

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) =>
      _real.runTransaction(transactionHandler);
}

/// [_real], where the first upload fails.
class FailFirstUpload extends NoUploads {
  FailFirstUpload(super.real);

  bool _failed = false;

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    if (_failed) return _real.runTransaction(transactionHandler);
    _failed = true;
    throw FirebaseException(plugin: 'firestore', code: 'unavailable');
  }
}

/// [_real], where no upload ever comes back.
class Hanging extends NoUploads {
  Hanging(super.real);

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) =>
      Completer<T>().future;
}

/// [_real], with trouble in people's profiles and in households. Each value
/// is the code of the error: [onServerRead] for reads that must not come from
/// the cache, [onTransaction] for all transactions, [onWrite] for changes to
/// somebody's profile, by their uid, and [onHouseholdWrite] for changes to a
/// household. A transaction with such a change fails as a whole.
class Profiles extends NoUploads {
  Profiles(
    super.real, {
    this.onServerRead,
    this.onTransaction,
    this.onWrite = const {},
    this.onHouseholdWrite,
  });

  String? onServerRead;
  String? onTransaction;
  final Map<String, String> onWrite;
  final String? onHouseholdWrite;

  String? _writeError(DocumentReference<Object?> doc) =>
      switch (doc.parent.path) {
        'users' => onWrite[doc.id],
        'households' => onHouseholdWrite,
        _ => null,
      };

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _TroubledCollection(this, _real.collection(path));

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    _check(onServerRead ?? onTransaction);
    final transaction = _TroubledTransaction(this);
    final result = await transactionHandler(transaction);
    transaction._errors.forEach(_check);
    for (final write in transaction._writes) {
      await write();
    }
    return result;
  }

  static void _check(String? error) {
    if (error != null) {
      throw FirebaseException(plugin: 'cloud_firestore', code: error);
    }
  }
}

// ignore: subtype_of_sealed_class
class _TroubledCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _TroubledCollection(this._firestore, this._real);

  final Profiles _firestore;
  final CollectionReference<Map<String, dynamic>> _real;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) =>
      _TroubledDoc(_firestore, _real.doc(path));
}

// ignore: subtype_of_sealed_class
class _TroubledDoc extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  _TroubledDoc(this._firestore, this._real);

  final Profiles _firestore;
  final DocumentReference<Map<String, dynamic>> _real;

  @override
  String get id => _real.id;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _real.collection(path);

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async {
    if (options?.source == Source.server) {
      Profiles._check(_firestore.onServerRead);
    }
    return _real.get(options);
  }

  @override
  Future<void> update(Map<Object, Object?> data) async {
    Profiles._check(_firestore._writeError(_real));
    await _real.update(data);
  }

  @override
  Future<void> delete() => _real.delete();

  @override
  Stream<DocumentSnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) =>
      _real.snapshots(includeMetadataChanges: includeMetadataChanges);
}

/// Collects its writes, as the real one does.
class _TroubledTransaction extends Fake implements Transaction {
  _TroubledTransaction(this._firestore);

  final Profiles _firestore;
  final _errors = <String?>[];
  final _writes = <Future<void> Function()>[];

  Transaction _add(
    DocumentReference<Object?> doc,
    Future<void> Function(DocumentReference<Map<String, dynamic>> real) write,
  ) {
    final real = doc is _TroubledDoc
        ? doc._real
        : doc as DocumentReference<Map<String, dynamic>>;
    _errors.add(_firestore._writeError(real));
    _writes.add(() => write(real));
    return this;
  }

  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> documentReference,
  ) =>
      documentReference.get();

  @override
  Transaction set<T>(
    DocumentReference<T> documentReference,
    T data, [
    SetOptions? options,
  ]) =>
      _add(
        documentReference,
        (real) => real.set(data! as Map<String, dynamic>, options),
      );

  @override
  Transaction update(
    DocumentReference<Object?> documentReference,
    Map<String, dynamic> data,
  ) =>
      _add(documentReference, (real) => real.update(data));

  @override
  Transaction delete(DocumentReference<Object?> documentReference) =>
      _add(documentReference, (real) => real.delete());
}

/// [_real], where someone else is faster: [meanwhile] happens while the first
/// transaction that writes is under way, and the rules then refuse its writes.
class Outrun extends NoUploads {
  Outrun(super.real, this.meanwhile);

  final Future<void> Function() meanwhile;
  var _happened = false;

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    if (_happened) return _real.runTransaction(transactionHandler);
    final transaction = _DroppedTransaction();
    final result = await transactionHandler(transaction);
    if (!transaction.wrote) return result;
    _happened = true;
    await meanwhile();
    throw FirebaseException(
      plugin: 'cloud_firestore',
      code: 'permission-denied',
    );
  }
}

class _DroppedTransaction extends Fake implements Transaction {
  bool wrote = false;

  Transaction _drop() {
    wrote = true;
    return this;
  }

  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> documentReference,
  ) =>
      documentReference.get();

  @override
  Transaction set<T>(
    DocumentReference<T> documentReference,
    T data, [
    SetOptions? options,
  ]) =>
      _drop();

  @override
  Transaction update(
    DocumentReference<Object?> documentReference,
    Map<String, dynamic> data,
  ) =>
      _drop();

  @override
  Transaction delete(DocumentReference<Object?> documentReference) => _drop();
}

/// [_real], where every write is refused once the reads went through, or only
/// the first [times].
class RefusesWrites extends NoUploads {
  RefusesWrites(super.real, {this.times});

  int? times;

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    if (times case final left?) {
      if (left == 0) return _real.runTransaction(transactionHandler);
      times = left - 1;
    }
    await transactionHandler(_ReadOnly());
    throw FirebaseException(
      plugin: 'cloud_firestore',
      code: 'permission-denied',
    );
  }
}

class _ReadOnly extends Fake implements Transaction {
  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> documentReference,
  ) =>
      documentReference.get();

  @override
  Transaction delete(DocumentReference<Object?> documentReference) => this;

  @override
  Transaction update(
    DocumentReference<Object?> documentReference,
    Map<Object, Object?> data,
  ) =>
      this;

  @override
  Transaction set<T>(
    DocumentReference<T> documentReference,
    T data, [
    SetOptions? options,
  ]) =>
      this;
}

/// A box in memory: writing it takes no real time, so [settle] waits for it.
Future<Box<T>> memoryBox<T>(String name) =>
    Hive.openBox<T>(name, bytes: Uint8List(0));

/// Let everything that is under way come to an end.
Future<void> settle() => pumpEventQueue(times: 300);

/// [_real], where it takes a moment until something is stored. Other things
/// happen meanwhile, as they do on a phone.
class SlowBox<T> implements Box<T> {
  SlowBox(this._real);

  final Box<T> _real;

  Future<void> _slowly(Future<void> write) async {
    await write;
    await pumpEventQueue(times: 3);
  }

  @override
  bool get isOpen => _real.isOpen;

  @override
  bool get isEmpty => _real.isEmpty;

  @override
  int get length => _real.length;

  @override
  Iterable<dynamic> get keys => _real.keys;

  @override
  Iterable<T> get values => _real.values;

  @override
  T? get(dynamic key, {T? defaultValue}) =>
      _real.get(key, defaultValue: defaultValue);

  @override
  Future<void> put(dynamic key, T value) => _slowly(_real.put(key, value));

  @override
  Future<void> putAll(Map<dynamic, T> entries) =>
      _slowly(_real.putAll(entries));

  @override
  Future<void> delete(dynamic key) => _slowly(_real.delete(key));

  @override
  Future<void> deleteAll(Iterable<dynamic> keys) =>
      _slowly(_real.deleteAll(keys));

  @override
  Future<int> clear() => _real.clear();

  @override
  Future<void> close() => _real.close();

  @override
  Future<void> compact() => _real.compact();

  @override
  Future<void> deleteFromDisk() => _real.deleteFromDisk();

  @override
  Future<void> flush() => _real.flush();

  @override
  Future<int> add(T value) => _real.add(value);

  @override
  Future<Iterable<int>> addAll(Iterable<T> values) => _real.addAll(values);

  @override
  Future<void> putAt(int index, T value) => _real.putAt(index, value);

  @override
  Future<void> deleteAt(int index) => _real.deleteAt(index);

  @override
  T? getAt(int index) => _real.getAt(index);

  @override
  dynamic keyAt(int index) => _real.keyAt(index);

  @override
  bool containsKey(dynamic key) => _real.containsKey(key);

  @override
  bool get isNotEmpty => _real.isNotEmpty;

  @override
  bool get lazy => _real.lazy;

  @override
  String get name => _real.name;

  @override
  String? get path => _real.path;

  @override
  Map<dynamic, T> toMap() => _real.toMap();

  @override
  Iterable<T> valuesBetween({dynamic startKey, dynamic endKey}) =>
      _real.valuesBetween(startKey: startKey, endKey: endKey);

  @override
  Stream<BoxEvent> watch({dynamic key}) => _real.watch(key: key);
}

/// Someone who is signed in.
class FakeUser implements User {
  FakeUser(this.uid);

  @override
  final String uid;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Schedules nothing.
class NoReminders implements NotificationService {
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}
