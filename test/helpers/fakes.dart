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
