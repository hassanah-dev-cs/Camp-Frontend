import 'dart:async';

import 'package:camp/core/sync/cloud_sync_store.dart';

/// In-memory fake implementation of [CloudSyncStore] for unit and widget tests.
///
/// Tracks committed batches, active listener count, per-user collection documents,
/// and supports simulating offline or permission errors and remote push events.
class FakeCloudSyncStore implements CloudSyncStore {
  /// Nested storage: `uid -> collection -> docId -> Map<String, dynamic>`.
  final Map<String, Map<String, Map<String, Map<String, dynamic>>>> _storage =
      {};

  /// Active snapshot stream controllers keyed by `"$uid/$collection"`.
  final Map<String, List<StreamController<CloudCollectionSnapshot>>>
      _listeners = {};

  /// History of every [commitBatch] call made against this fake store.
  final List<FakeBatchCommitRecord> committedBatches = [];

  /// Optional exception to throw on the next [fetchCollection] or [commitBatch] call.
  CloudSyncException? nextException;

  /// Number of currently active collection snapshot subscriptions across all users.
  int get activeListenerCount =>
      _listeners.values.fold<int>(0, (sum, list) => sum + list.length);

  /// Number of active collection snapshot subscriptions for a specific [uid].
  int activeListenerCountForUser(String uid) {
    int count = 0;
    for (final entry in _listeners.entries) {
      if (entry.key.startsWith('$uid/')) {
        count += entry.value.length;
      }
    }
    return count;
  }

  /// Directly reads a document from `users/{uid}/{collection}/{docId}` in test assertions.
  Map<String, dynamic>? getDocument(
    String uid,
    String collection,
    String docId,
  ) {
    final doc = _storage[uid]?[collection]?[docId];
    return doc != null ? _deepCloneMap(doc) : null;
  }

  /// Directly reads all documents in `users/{uid}/{collection}` in test assertions.
  Map<String, Map<String, dynamic>> getCollection(
    String uid,
    String collection,
  ) {
    final col = _storage[uid]?[collection];
    if (col == null) return {};
    return {
      for (final entry in col.entries) entry.key: _deepCloneMap(entry.value),
    };
  }

  /// Simulates an external/remote device writing or updating a document in
  /// `users/{uid}/{collection}/{docId}` and notifies any active snapshot listeners.
  void seedRemoteDocument(
    String uid,
    String collection,
    String docId,
    Map<String, dynamic> data, {
    bool notifyListeners = true,
  }) {
    final userMap = _storage.putIfAbsent(uid, () => {});
    final colMap = userMap.putIfAbsent(collection, () => {});
    colMap[docId] = _deepCloneMap(CloudSyncCodec.toCloudMap(data));
    if (notifyListeners) {
      _emitSnapshot(uid, collection);
    }
  }

  /// Simulates an external/remote device deleting a document in
  /// `users/{uid}/{collection}/{docId}` and notifies any active snapshot listeners.
  void deleteRemoteDocument(
    String uid,
    String collection,
    String docId, {
    bool notifyListeners = true,
  }) {
    _storage[uid]?[collection]?.remove(docId);
    if (notifyListeners) {
      _emitSnapshot(uid, collection);
    }
  }

  @override
  Future<Map<String, Map<String, dynamic>>> fetchCollection(
    String uid,
    String collection,
  ) async {
    if (nextException != null) {
      throw nextException!;
    }
    return getCollection(uid, collection);
  }

  @override
  Future<void> commitBatch(
    String uid,
    List<CloudSyncBatchOperation> operations,
  ) async {
    if (operations.isEmpty) return;
    if (nextException != null) {
      throw nextException!;
    }

    committedBatches.add(
      FakeBatchCommitRecord(
        uid: uid,
        operations: List<CloudSyncBatchOperation>.unmodifiable(operations),
      ),
    );

    final touchedCollections = <String>{};
    final userMap = _storage.putIfAbsent(uid, () => {});
    for (final op in operations) {
      final colMap = userMap.putIfAbsent(op.collection, () => {});
      if (op.type == CloudBatchOpType.set && op.data != null) {
        colMap[op.docId] = _deepCloneMap(op.data!);
        touchedCollections.add(op.collection);
      } else if (op.type == CloudBatchOpType.delete) {
        colMap.remove(op.docId);
        touchedCollections.add(op.collection);
      }
    }

    for (final col in touchedCollections) {
      _emitSnapshot(uid, col);
    }
  }

  @override
  Stream<CloudCollectionSnapshot> watchCollection(
    String uid,
    String collection,
  ) {
    final key = '$uid/$collection';
    late final StreamController<CloudCollectionSnapshot> controller;
    controller = StreamController<CloudCollectionSnapshot>(
      onListen: () {
        _listeners.putIfAbsent(key, () => []).add(controller);
      },
      onCancel: () {
        _listeners[key]?.remove(controller);
        if (_listeners[key]?.isEmpty ?? false) {
          _listeners.remove(key);
        }
      },
    );
    return controller.stream;
  }

  void _emitSnapshot(String uid, String collection) {
    final key = '$uid/$collection';
    final controllers = _listeners[key];
    if (controllers == null || controllers.isEmpty) return;
    final snapshot = CloudCollectionSnapshot(
      collection: collection,
      documents: getCollection(uid, collection),
    );
    for (final c in List<StreamController<CloudCollectionSnapshot>>.from(
        controllers)) {
      if (!c.isClosed) {
        c.add(snapshot);
      }
    }
  }

  static Map<String, dynamic> _deepCloneMap(Map<String, dynamic> source) {
    final out = <String, dynamic>{};
    for (final entry in source.entries) {
      out[entry.key] = _deepCloneValue(entry.value);
    }
    return out;
  }

  static dynamic _deepCloneValue(dynamic value) {
    if (value is DateTime) return value.toUtc();
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final e in value.entries) {
        out[e.key.toString()] = _deepCloneValue(e.value);
      }
      return out;
    }
    if (value is List) {
      return value.map(_deepCloneValue).toList();
    }
    return value;
  }
}

/// Record of a batch committed to [FakeCloudSyncStore].
class FakeBatchCommitRecord {
  const FakeBatchCommitRecord({
    required this.uid,
    required this.operations,
  });

  final String uid;
  final List<CloudSyncBatchOperation> operations;
}

