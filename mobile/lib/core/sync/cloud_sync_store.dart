import 'dart:async';

/// Type of write operation inside a [CloudSyncBatchOperation].
enum CloudBatchOpType {
  set,
  delete,
}

/// Single document write or delete operation under `users/{uid}/{collection}/{docId}`.
class CloudSyncBatchOperation {
  const CloudSyncBatchOperation.set({
    required this.collection,
    required this.docId,
    required Map<String, dynamic> this.data,
  }) : type = CloudBatchOpType.set;

  const CloudSyncBatchOperation.delete({
    required this.collection,
    required this.docId,
  })  : type = CloudBatchOpType.delete,
        data = null;

  final CloudBatchOpType type;
  final String collection;
  final String docId;
  final Map<String, dynamic>? data;

  @override
  String toString() =>
      'CloudSyncBatchOperation(${type.name} $collection/$docId)';
}

/// Snapshot of all documents currently in `users/{uid}/{collection}`.
class CloudCollectionSnapshot {
  const CloudCollectionSnapshot({
    required this.collection,
    required this.documents,
  });

  final String collection;

  /// Map of `docId -> documentData` (where timestamp fields are UTC [DateTime]s).
  final Map<String, Map<String, dynamic>> documents;
}

/// Exception thrown by [CloudSyncStore] operations with a normalized error [code].
class CloudSyncException implements Exception {
  const CloudSyncException({
    required this.code,
    this.message,
  });

  /// Normalized error code (e.g. `'unavailable'`, `'permission-denied'`,
  /// `'network-request-failed'`, `'unauthenticated'`, `'unknown'`).
  final String code;
  final String? message;

  bool get isPermissionError =>
      code == 'permission-denied' || code == 'unauthenticated';

  bool get isOfflineError =>
      code == 'unavailable' ||
      code == 'network-request-failed' ||
      code == 'deadline-exceeded';

  @override
  String toString() => 'CloudSyncException(code: $code)';
}

/// Converts local JSON maps (ISO-8601 date strings) to cloud document maps
/// (UTC [DateTime] values stored as Firestore `Timestamp`s) and back.
class CloudSyncCodec {
  const CloudSyncCodec._();

  /// Field names across synced CAMP models that hold timestamps/dates.
  static const Set<String> dateFieldNames = {
    'createdAt',
    'updatedAt',
    'date',
    'startedAt',
    'endedAt',
    'dateRecorded',
    'dateTime',
    'lastDoneDate',
    'lastFuelUpdate',
    'lastUpdated',
    'recentActivityClearedAt',
    'checklistLastChecked',
    'lastChecked',
  };

  /// Recursively converts known date fields from ISO-8601 strings to UTC [DateTime]
  /// objects so [CloudSyncStore] stores dates as native Firestore timestamps.
  static Map<String, dynamic> toCloudMap(Map<String, dynamic> localJson) {
    final result = <String, dynamic>{};
    for (final entry in localJson.entries) {
      result[entry.key] = _valueToCloud(entry.key, entry.value);
    }
    return result;
  }

  static dynamic _valueToCloud(String? key, dynamic value) {
    if (value == null) return null;
    if (value is DateTime) return value.toUtc();
    if (value is String && key != null && dateFieldNames.contains(key)) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) return parsed.toUtc();
    }
    if (value is Map) {
      final map = <String, dynamic>{};
      for (final e in value.entries) {
        final k = e.key.toString();
        map[k] = _valueToCloud(k, e.value);
      }
      return map;
    }
    if (value is List) {
      return value.map((item) => _valueToCloud(null, item)).toList();
    }
    return value;
  }

  /// Recursively converts UTC [DateTime] fields from a cloud map back into
  /// ISO-8601 strings expected by local model `fromJson` factories.
  static Map<String, dynamic> toLocalJson(Map<String, dynamic> cloudMap) {
    final result = <String, dynamic>{};
    for (final entry in cloudMap.entries) {
      result[entry.key] = _valueToLocal(entry.value);
    }
    return result;
  }

  static dynamic _valueToLocal(dynamic value) {
    if (value == null) return null;
    if (value is DateTime) return value.toUtc().toIso8601String();
    if (value is Map) {
      final map = <String, dynamic>{};
      for (final e in value.entries) {
        map[e.key.toString()] = _valueToLocal(e.value);
      }
      return map;
    }
    if (value is List) {
      return value.map(_valueToLocal).toList();
    }
    return value;
  }

  /// Extracts a UTC [DateTime] from a local or cloud value (`DateTime` or ISO string).
  static DateTime? parseUpdatedAt(dynamic raw) {
    if (raw is DateTime) return raw.toUtc();
    if (raw is String) return DateTime.tryParse(raw)?.toUtc();
    return null;
  }
}

/// Abstract interface over Firestore for per-user document synchronization under
/// `users/{uid}/{collection}/{docId}`.
///
/// Production code uses `FirestoreCloudSyncStore`; unit and widget tests inject
/// `FakeCloudSyncStore` so tests run fast in memory without native Firebase.
abstract class CloudSyncStore {
  /// Fetches all documents in `users/{uid}/{collection}` as `docId -> cloudMap`.
  Future<Map<String, Map<String, dynamic>>> fetchCollection(
    String uid,
    String collection,
  );

  /// Commits a list of set/delete operations under `users/{uid}/...` in atomic batches.
  Future<void> commitBatch(
    String uid,
    List<CloudSyncBatchOperation> operations,
  );

  /// Listens to real-time changes on `users/{uid}/{collection}`.
  Stream<CloudCollectionSnapshot> watchCollection(
    String uid,
    String collection,
  );
}

