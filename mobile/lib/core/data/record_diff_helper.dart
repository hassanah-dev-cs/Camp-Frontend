/// Helpers for comparing persisted JSON records so repositories only bump
/// `updatedAt` when an item is newly added or actually changed, and always
/// preserve `createdAt` after initial creation.
library;

/// Parses an ISO-8601 timestamp string to UTC, returning `null` if invalid.
DateTime? parseStoredUtc(dynamic value) {
  if (value is String && value.isNotEmpty) {
    return DateTime.tryParse(value)?.toUtc();
  }
  return null;
}

/// Indexes a raw stored JSON list by each map entry's non-empty `'id'` field.
Map<String, Map<String, dynamic>> indexStoredJsonList(dynamic raw) {
  final result = <String, Map<String, dynamic>>{};
  if (raw is! List) return result;
  for (final entry in raw) {
    if (entry is Map) {
      final map = entry is Map<String, dynamic>
          ? entry
          : entry.cast<String, dynamic>();
      final id = map['id']?.toString().trim();
      if (id != null && id.isNotEmpty) {
        result[id] = map;
      }
    }
  }
  return result;
}

/// Deeply compares two persisted JSON objects while ignoring `createdAt` and
/// `updatedAt` metadata keys.
///
/// Missing keys and explicit `null` values are treated as equivalent so
/// optional omitted fields do not trigger false change detections.
bool storedContentEquals(
  Map<String, dynamic> previous,
  Map<String, dynamic> next,
) {
  final allKeys = <String>{...previous.keys, ...next.keys};
  for (final key in allKeys) {
    if (key == 'createdAt' || key == 'updatedAt') continue;
    if (!_jsonValueEquals(previous[key], next[key])) {
      return false;
    }
  }
  return true;
}

bool _jsonValueEquals(dynamic a, dynamic b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return a == b;
  if (a is num && b is num) return a == b;
  if (a is Map && b is Map) {
    final mapA = a is Map<String, dynamic> ? a : a.cast<String, dynamic>();
    final mapB = b is Map<String, dynamic> ? b : b.cast<String, dynamic>();
    final keys = <String>{...mapA.keys, ...mapB.keys};
    for (final k in keys) {
      if (!_jsonValueEquals(mapA[k], mapB[k])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (!_jsonValueEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Computes the `createdAt` and `updatedAt` timestamps to persist for a record.
///
/// - New record (`previousJson == null`): sets `createdAt` from
///   [modelCreatedAt] or [nowUtc], and `updatedAt` from [modelUpdatedAt] or
///   [nowUtc].
/// - Existing record (`previousJson != null`): preserves the stored
///   `createdAt` unconditionally, and only updates `updatedAt` to [nowUtc]
///   when [storedContentEquals] detects an actual field change.
({DateTime createdAt, DateTime updatedAt}) resolveRecordTimestamps({
  required Map<String, dynamic>? previousJson,
  required Map<String, dynamic> nextJson,
  required DateTime? modelCreatedAt,
  required DateTime? modelUpdatedAt,
  required DateTime nowUtc,
}) {
  if (previousJson == null) {
    final created = modelCreatedAt?.toUtc() ?? nowUtc;
    final updated = modelUpdatedAt?.toUtc() ?? nowUtc;
    return (createdAt: created, updatedAt: updated);
  }

  final prevCreated = parseStoredUtc(previousJson['createdAt']);
  final prevUpdated = parseStoredUtc(previousJson['updatedAt']);
  final created = prevCreated ?? modelCreatedAt?.toUtc() ?? nowUtc;
  final changed = !storedContentEquals(previousJson, nextJson);
  final updated = changed ? nowUtc : (prevUpdated ?? created);
  return (createdAt: created, updatedAt: updated);
}

