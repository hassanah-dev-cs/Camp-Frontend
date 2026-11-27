import 'dart:convert';
import 'dart:math';

/// Cryptographically secure random number generator shared by ID helpers.
final Random _secureRandom = Random.secure();

/// Generates a random RFC 4122 version-4 UUID string
/// (e.g. `550e8400-e29b-41d4-a716-446655440000`).
///
/// Safe for use as a Firestore document ID (lowercase hex and hyphens only).
String generateUuidV4() {
  final bytes = List<int>.generate(16, (_) => _secureRandom.nextInt(256));

  // Set version to 4 (0100xxxx) and RFC 4122 variant (10xxxxxx).
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;

  String hex(int start, int end) => bytes
      .sublist(start, end)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();

  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

/// Generates a Firestore-safe random unique identifier, optionally prefixed
/// with [prefix] (e.g. `generateId('bike')` -> `'bike-<uuid-v4>'`).
String generateId([String? prefix]) {
  final uuid = generateUuidV4();
  final cleanPrefix = prefix?.trim();
  if (cleanPrefix == null || cleanPrefix.isEmpty) {
    return uuid;
  }
  return '$cleanPrefix-$uuid';
}

/// Returns `true` if [id] is a valid Firestore document ID:
/// non-empty, not `.` or `..`, not matching reserved `__.*__`,
/// contains no `/` or `\` or ASCII control characters, and <= 1500 UTF-8 bytes.
bool isFirestoreSafeId(String id) {
  if (id.isEmpty || id == '.' || id == '..') return false;
  if (RegExp(r'^__.*__$').hasMatch(id)) return false;
  if (id.contains('/') || id.contains('\\')) return false;
  if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(id)) return false;
  if (utf8.encode(id).length > 1500) return false;
  return true;
}

/// Converts a legacy or arbitrary [raw] identifier into a Firestore-safe ID.
///
/// If [raw] is already valid per [isFirestoreSafeId], it is returned unchanged
/// so existing saved IDs keep working. Otherwise disallowed characters are
/// replaced deterministically, or a fresh random ID with [prefix] is generated
/// if the sanitized result would still be invalid.
String sanitizeFirestoreId(String raw, {String prefix = 'place'}) {
  final trimmed = raw.trim();
  if (isFirestoreSafeId(trimmed)) {
    return trimmed;
  }
  if (trimmed.isEmpty) {
    return generateId(prefix);
  }

  // Replace slashes, backslashes, and control characters with underscores.
  var sanitized = trimmed
      .replaceAll(RegExp(r'[/\\]'), '_')
      .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '_')
      .trim();

  // Avoid Firestore reserved __...__ names and dot-only names.
  if (RegExp(r'^__.*__$').hasMatch(sanitized)) {
    sanitized = 'id_$sanitized';
  }
  if (sanitized.isEmpty || sanitized == '.' || sanitized == '..') {
    return generateId(prefix);
  }

  // Enforce Firestore's 1500-byte UTF-8 document ID limit.
  while (utf8.encode(sanitized).length > 1500) {
    sanitized = sanitized.substring(0, sanitized.length - 1);
  }

  return isFirestoreSafeId(sanitized) ? sanitized : generateId(prefix);
}

