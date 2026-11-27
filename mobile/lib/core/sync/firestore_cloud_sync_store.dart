import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'cloud_sync_store.dart';

/// Production [CloudSyncStore] backed by [FirebaseFirestore].
///
/// Stores all per-user data under `users/{uid}/{collection}/{docId}` and
/// converts [DateTime] values to/from Firestore [Timestamp]s.
class FirestoreCloudSyncStore implements CloudSyncStore {
  FirestoreCloudSyncStore({FirebaseFirestore? firestore})
      : _firestoreOverride = firestore;

  final FirebaseFirestore? _firestoreOverride;

  FirebaseFirestore get _db => _firestoreOverride ?? FirebaseFirestore.instance;

  /// Maximum operations per Firestore WriteBatch (limit is 500; 450 leaves headroom).
  static const int _maxBatchSize = 450;

  CollectionReference<Map<String, dynamic>> _collectionRef(
    String uid,
    String collection,
  ) {
    return _db.collection('users').doc(uid).collection(collection);
  }

  @override
  Future<Map<String, Map<String, dynamic>>> fetchCollection(
    String uid,
    String collection,
  ) async {
    try {
      final snapshot = await _collectionRef(uid, collection)
          .get(const GetOptions(source: Source.serverAndCache));
      final result = <String, Map<String, dynamic>>{};
      for (final doc in snapshot.docs) {
        result[doc.id] = _fromFirestoreMap(doc.data());
      }
      return result;
    } on FirebaseException catch (e) {
      throw _mapException(e);
    } catch (_) {
      throw const CloudSyncException(
        code: 'unknown',
        message: 'Could not reach cloud sync.',
      );
    }
  }

  @override
  Future<void> commitBatch(
    String uid,
    List<CloudSyncBatchOperation> operations,
  ) async {
    if (operations.isEmpty) return;
    try {
      for (int i = 0; i < operations.length; i += _maxBatchSize) {
        final end = (i + _maxBatchSize < operations.length)
            ? i + _maxBatchSize
            : operations.length;
        final slice = operations.sublist(i, end);
        final batch = _db.batch();
        for (final op in slice) {
          final docRef = _collectionRef(uid, op.collection).doc(op.docId);
          if (op.type == CloudBatchOpType.set && op.data != null) {
            batch.set(docRef, _toFirestoreMap(op.data!));
          } else if (op.type == CloudBatchOpType.delete) {
            batch.delete(docRef);
          }
        }
        await batch.commit();
      }
    } on FirebaseException catch (e) {
      throw _mapException(e);
    } catch (_) {
      throw const CloudSyncException(
        code: 'unknown',
        message: 'Could not save changes to cloud.',
      );
    }
  }

  @override
  Stream<CloudCollectionSnapshot> watchCollection(
    String uid,
    String collection,
  ) {
    return _collectionRef(uid, collection)
        .snapshots()
        .map((snapshot) {
          final docs = <String, Map<String, dynamic>>{};
          for (final doc in snapshot.docs) {
            docs[doc.id] = _fromFirestoreMap(doc.data());
          }
          return CloudCollectionSnapshot(
            collection: collection,
            documents: docs,
          );
        })
        .transform(
          StreamTransformer<CloudCollectionSnapshot,
              CloudCollectionSnapshot>.fromHandlers(
            handleError: (Object error, StackTrace stackTrace,
                EventSink<CloudCollectionSnapshot> sink) {
              if (error is FirebaseException) {
                sink.addError(_mapException(error), stackTrace);
              } else {
                sink.addError(
                  const CloudSyncException(
                    code: 'unknown',
                    message: 'Cloud sync listener error.',
                  ),
                  stackTrace,
                );
              }
            },
          ),
        );
  }

  static CloudSyncException _mapException(FirebaseException e) {
    final normalized = e.code.trim().toLowerCase();
    return CloudSyncException(
      code: normalized.isEmpty ? 'unknown' : normalized,
      message: e.message,
    );
  }

  /// Recursively converts [DateTime] values into Firestore [Timestamp]s.
  static Map<String, dynamic> _toFirestoreMap(Map<String, dynamic> map) {
    final out = <String, dynamic>{};
    for (final entry in map.entries) {
      out[entry.key] = _toFirestoreValue(entry.value);
    }
    return out;
  }

  static dynamic _toFirestoreValue(dynamic value) {
    if (value == null) return null;
    if (value is DateTime) return Timestamp.fromDate(value.toUtc());
    if (value is Timestamp) return value;
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final e in value.entries) {
        out[e.key.toString()] = _toFirestoreValue(e.value);
      }
      return out;
    }
    if (value is List) {
      return value.map(_toFirestoreValue).toList();
    }
    return value;
  }

  /// Recursively converts Firestore [Timestamp]s into UTC [DateTime] values.
  static Map<String, dynamic> _fromFirestoreMap(Map<String, dynamic> map) {
    final out = <String, dynamic>{};
    for (final entry in map.entries) {
      out[entry.key] = _fromFirestoreValue(entry.value);
    }
    return out;
  }

  static dynamic _fromFirestoreValue(dynamic value) {
    if (value == null) return null;
    if (value is Timestamp) return value.toDate().toUtc();
    if (value is DateTime) return value.toUtc();
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final e in value.entries) {
        out[e.key.toString()] = _fromFirestoreValue(e.value);
      }
      return out;
    }
    if (value is List) {
      return value.map(_fromFirestoreValue).toList();
    }
    return value;
  }
}
