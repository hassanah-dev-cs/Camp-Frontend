import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Lightweight wrapper around [SharedPreferences] providing typed JSON storage,
/// schema versioning, first-run detection, per-user key namespacing, and
/// ordered write sequencing for CAMP offline persistence.
class LocalStore {
  LocalStore([this._prefs]);

  static LocalStore instance = LocalStore();

  SharedPreferences? _prefs;
  Future<void>? _writeQueue;
  String? _userScope;

  /// Optional listener notified after a user-scoped key is written or removed.
  /// Used by `CloudSyncService` to schedule debounced background pushes without
  /// rewriting local repositories.
  void Function(String? userScope, String baseKey)? onUserKeyModified;

  static const String schemaVersionKey = 'camp_schema_version';
  static const int currentSchemaVersion = 1;

  static const String keyBikes = 'camp_bikes';
  static const String keyActiveBikeId = 'camp_active_bike_id';
  static const String keySettings = 'camp_settings';
  static const String keyPostRideReports = 'camp_post_ride_reports';
  static const String keyTripBudget = 'camp_trip_budget';
  static const String keyTripExpenses = 'camp_trip_expenses';
  static const String keyProfile = 'camp_profile';
  static const String keyMechanics = 'camp_mechanics';
  static const String keyMaintenanceItems = 'camp_maintenance_items';
  static const String keyServiceSchedule = 'camp_service_schedule';
  static const String keyHarshConditions = 'camp_service_harsh_conditions';
  static const String keyServiceVisits = 'camp_service_visits';
  static const String keyJettingBaseline = 'camp_jetting_baseline';
  static const String keyChecklist = 'camp_safety_checklist';
  static const String keySavedPlaces = 'camp_saved_places';
  static const String keyRecentPlaces = 'camp_recent_places';
  static const String keyFirstRunCompleted = 'camp_first_run_completed';
  static const String keyVoiceConversations = 'camp_voice_conversations';
  static const String keyLastKnownPlace = 'camp_last_known_place';
  static const String keyInProgressRide = 'camp_in_progress_ride';
  static const String keyCloudSyncMeta = 'camp_cloud_sync_meta';

  /// Global flag marking that pre-Firebase unscoped data was adopted once.
  static const String keyLegacyDataAdopted = 'camp_legacy_data_adopted';

  /// Legacy local-auth keys removed in FIREBASE-1 (cleaned up once on startup).
  static const String _legacyKeyAccounts = 'camp_accounts';
  static const String _legacyKeyCurrentAccountId = 'camp_current_account_id';

  /// Keys whose contents belong to a single signed-in rider and are namespaced
  /// under `u_<uid>_<key>` whenever [userScope] is set.
  ///
  /// Device-only keys (`camp_schema_version`, `camp_first_run_completed`,
  /// `camp_last_used_country_code`, `camp_legacy_data_adopted`) intentionally
  /// stay global.
  static const Set<String> userScopedKeys = {
    keyBikes,
    keyActiveBikeId,
    keySettings,
    keyPostRideReports,
    keyTripBudget,
    keyTripExpenses,
    keyProfile,
    keyMechanics,
    keyMaintenanceItems,
    keyServiceSchedule,
    keyHarshConditions,
    keyServiceVisits,
    keyJettingBaseline,
    keyChecklist,
    keySavedPlaces,
    keyRecentPlaces,
    keyVoiceConversations,
    keyLastKnownPlace,
    keyInProgressRide,
    keyCloudSyncMeta,
  };

  /// Active Firebase UID namespace, or `null` when unscoped (signed out).
  String? get userScope => _userScope;

  /// Sets the active per-user namespace. Pass `null` on sign-out.
  void setUserScope(String? uid) {
    final trimmed = uid?.trim();
    _userScope = (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
  }

  /// Resolves [key] to `u_<uid>_<key>` for user-scoped keys when a user is
  /// active, leaving device-only keys untouched.
  String resolveKey(String key) {
    final uid = _userScope;
    if (uid != null && uid.isNotEmpty && userScopedKeys.contains(key)) {
      return 'u_${uid}_$key';
    }
    return key;
  }

  /// Removes legacy local-account keys (`camp_accounts`,
  /// `camp_current_account_id`) once when migrating to Firebase Auth.
  Future<void> cleanupLegacyAuthKeys() {
    return _enqueueWrite(() async {
      final p = await prefs;
      if (p.containsKey(_legacyKeyAccounts)) {
        await p.remove(_legacyKeyAccounts);
      }
      if (p.containsKey(_legacyKeyCurrentAccountId)) {
        await p.remove(_legacyKeyCurrentAccountId);
      }
    });
  }

  /// Moves any pre-Firebase unscoped user data into `u_<uid>_...` for the
  /// first account that signs in on this device, and marks adoption complete
  /// so subsequent accounts start with clean, isolated storage.
  Future<bool> adoptLegacyDataForUser(String uid) {
    final cleanUid = uid.trim();
    if (cleanUid.isEmpty) return Future.value(false);

    return _enqueueWrite(() async {
      final p = await prefs;
      // Always strip deprecated local-auth keys if still present.
      if (p.containsKey(_legacyKeyAccounts)) {
        await p.remove(_legacyKeyAccounts);
      }
      if (p.containsKey(_legacyKeyCurrentAccountId)) {
        await p.remove(_legacyKeyCurrentAccountId);
      }

      if (p.getBool(keyLegacyDataAdopted) == true) {
        return false;
      }

      bool movedAny = false;
      for (final baseKey in userScopedKeys) {
        if (!p.containsKey(baseKey)) continue;
        final scopedKey = 'u_${cleanUid}_$baseKey';
        final rawString = p.getString(baseKey);
        if (rawString != null && !p.containsKey(scopedKey)) {
          await p.setString(scopedKey, rawString);
          movedAny = true;
        }
        await p.remove(baseKey);
      }

      await p.setBool(keyLegacyDataAdopted, true);
      return movedAny;
    });
  }

  Future<SharedPreferences> get prefs async {
    final p = _prefs;
    if (p != null) return p;
    final resolved = await SharedPreferences.getInstance();
    _prefs = resolved;
    return resolved;
  }

  /// Initialize local store.
  Future<void> init([SharedPreferences? customPrefs]) async {
    _prefs = customPrefs ?? await SharedPreferences.getInstance();
  }

  /// Reset internal preferences reference, user scope, and write queue for test harnesses.
  void resetForTesting([SharedPreferences? mockPrefs]) {
    _prefs = mockPrefs;
    _userScope = null;
    _writeQueue = null;
  }

  /// Queue an asynchronous write action so all writes execute in strict order.
  Future<T> _enqueueWrite<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final previous = _writeQueue;
    late final Future<void> tracked;
    tracked = (previous == null
            ? Future<T>.sync(action)
            : previous.then((_) => action(), onError: (_) => action()))
        .then((result) {
      completer.complete(result);
    }).catchError((Object error, StackTrace stackTrace) {
      completer.completeError(error, stackTrace);
    }).whenComplete(() {
      if (identical(_writeQueue, tracked)) {
        _writeQueue = null;
      }
    });
    _writeQueue = tracked;
    return completer.future;
  }

  /// Await completion of all pending queued writes.
  Future<void> flush() async {
    final pending = _writeQueue;
    if (pending != null) {
      await pending;
    }
  }

  /// Read raw string value for [key] (namespaced if user-scoped).
  Future<String?> readString(String key) async {
    final p = await prefs;
    return p.getString(resolveKey(key));
  }

  /// Write raw string [value] for [key] in strictly queued order.
  Future<bool> writeString(String key, String value) {
    final activeScope = _userScope;
    final targetKey = resolveKey(key);
    return _enqueueWrite(() async {
      final p = await prefs;
      final ok = await p.setString(targetKey, value);
      onUserKeyModified?.call(activeScope, key);
      return ok;
    });
  }

  /// Read and parse JSON from string stored at [key].
  /// Returns null if key does not exist or if content is corrupted.
  Future<dynamic> readJson(String key) async {
    try {
      final raw = await readString(key);
      if (raw == null || raw.isEmpty) return null;
      return jsonDecode(raw);
    } catch (_) {
      // Gracefully handle malformed or corrupted JSON without crashing
      return null;
    }
  }

  /// Encode [value] to JSON string and store at [key] in queued order.
  Future<bool> writeJson(String key, dynamic value) async {
    final encoded = jsonEncode(value);
    return writeString(key, encoded);
  }

  /// Atomically reads the current JSON value at [key], computes the next value
  /// with [builder], and writes it back inside the ordered write queue.
  ///
  /// Enqueuing the read-modify-write as a single queued operation guarantees
  /// that [flush] waits for it and prevents rapid back-to-back saves from
  /// racing on stale stored snapshots.
  Future<bool> writeJsonWith(
    String key,
    dynamic Function(dynamic previous) builder,
  ) {
    final activeScope = _userScope;
    final targetKey = resolveKey(key);
    return _enqueueWrite(() async {
      final p = await prefs;
      dynamic previous;
      try {
        final raw = p.getString(targetKey);
        if (raw != null && raw.isNotEmpty) {
          previous = jsonDecode(raw);
        }
      } catch (_) {
        previous = null;
      }
      final nextValue = builder(previous);
      final ok = await p.setString(targetKey, jsonEncode(nextValue));
      onUserKeyModified?.call(activeScope, key);
      return ok;
    });
  }

  /// Remove entry by [key] in queued order.
  Future<bool> remove(String key) {
    final activeScope = _userScope;
    final targetKey = resolveKey(key);
    return _enqueueWrite(() async {
      final p = await prefs;
      final ok = await p.remove(targetKey);
      onUserKeyModified?.call(activeScope, key);
      return ok;
    });
  }

  /// Check whether this is the application's first run.
  Future<bool> isFirstRun() async {
    final p = await prefs;
    return !p.containsKey(keyFirstRunCompleted) &&
        !p.containsKey(schemaVersionKey);
  }

  /// Mark first-run initialization as completed in queued order.
  Future<void> markFirstRunCompleted() {
    return _enqueueWrite(() async {
      final p = await prefs;
      await p.setBool(keyFirstRunCompleted, true);
      await p.setInt(schemaVersionKey, currentSchemaVersion);
    });
  }

  /// Read stored schema version, if present.
  Future<int?> getSchemaVersion() async {
    final p = await prefs;
    return p.getInt(schemaVersionKey);
  }

  /// Write schema version integer in queued order.
  Future<bool> setSchemaVersion(int version) {
    return _enqueueWrite(() async {
      final p = await prefs;
      return p.setInt(schemaVersionKey, version);
    });
  }

  /// Clear all stored keys in [SharedPreferences] in queued order.
  Future<bool> clear() {
    return _enqueueWrite(() async {
      final p = await prefs;
      return p.clear();
    });
  }
}
