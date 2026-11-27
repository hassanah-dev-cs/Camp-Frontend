import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../../features/dashboard/controllers/profile_controller.dart';
import '../../features/garage/controllers/active_bike_controller.dart';
import '../../features/garage/services/fuel_tracker_service.dart';
import '../../features/maintenance/controllers/maintenance_controller.dart';
import '../../features/maintenance/controllers/post_ride_report_controller.dart';
import '../../features/maintenance/controllers/service_visit_controller.dart';
import '../../features/maintenance/controllers/trip_budget_controller.dart';
import '../../features/mechanics/controllers/mechanic_controller.dart';
import '../../features/settings/controllers/settings_controller.dart';
import '../data/app_repositories.dart';
import '../storage/local_store.dart';
import 'cloud_sync_store.dart';
import 'firestore_cloud_sync_store.dart';

/// Collection names under `users/{uid}/{collection}` in Firestore.
class CloudSyncCollections {
  const CloudSyncCollections._();

  static const String profile = 'profile';
  static const String settings = 'settings';
  static const String bikes = 'bikes';
  static const String rides = 'rides';
  static const String expenses = 'expenses';
  static const String budgets = 'budgets';
  static const String maintenanceItems = 'maintenanceItems';
  static const String serviceSchedule = 'serviceSchedule';
  static const String serviceVisits = 'serviceVisits';
  static const String savedPlaces = 'savedPlaces';
  static const String mechanics = 'mechanics';
  static const String bikeExtras = 'bikeExtras';

  static const List<String> all = [
    profile,
    settings,
    bikes,
    rides,
    expenses,
    budgets,
    maintenanceItems,
    serviceSchedule,
    serviceVisits,
    savedPlaces,
    mechanics,
    bikeExtras,
  ];
}

/// Coordinates background two-way synchronization between [LocalStore] and
/// Firestore (`users/{uid}/...`) while keeping [LocalStore] as the immediate
/// offline-first source of truth for UI screens.
///
/// Key guarantees:
/// - Debounces local saves (~1 second) and pushes only added, modified (by
///   `updatedAt`), or deleted records in atomic batches.
/// - Coalesces linked records (`expenses`, `budgets`, `maintenanceItems`,
///   `serviceVisits`) changed in the same save window into a single batch.
/// - Never pushes to Firestore per GPS fix while [FuelTrackerService.isRiding]
///   is true; defers bike odometer pushes until the ride finishes.
/// - Never syncs in-progress ride, last known place, recent places, diagnostics,
///   caches, voice chats, or device-only photo file paths (`avatarPath`,
///   `imagePath`, `photoPath`).
/// - Merges remote documents by `updatedAt` (newest wins; ties keep local;
///   newer local items are never overwritten) and preserves device-only fields.
class CloudSyncService extends ChangeNotifier {
  CloudSyncService({
    CloudSyncStore? store,
    LocalStore? localStore,
    Duration? debounceDuration,
    Duration? retryDuration,
    bool Function()? isRideTrackingActive,
  })  : _storeOverride = store,
        _localStoreOverride = localStore,
        _debounceDuration = debounceDuration ?? const Duration(seconds: 1),
        _retryDuration = retryDuration ?? const Duration(seconds: 15),
        _isRideTrackingActiveOverride = isRideTrackingActive;

  /// Global singleton instance.
  static CloudSyncService instance = CloudSyncService();

  CloudSyncStore? _storeOverride;
  final LocalStore? _localStoreOverride;
  Duration _debounceDuration;
  Duration _retryDuration;
  bool Function()? _isRideTrackingActiveOverride;

  CloudSyncStore get _store => _storeOverride ??= FirestoreCloudSyncStore();
  LocalStore get _localStore => _localStoreOverride ?? LocalStore.instance;

  bool get _isRiding =>
      _isRideTrackingActiveOverride != null
          ? _isRideTrackingActiveOverride!()
          : FuelTrackerService.instance.isRiding;

  /// Internal per-user metadata key in [LocalStore] (not synced to cloud).
  static const String keySyncMetadata = 'camp_cloud_sync_meta';

  /// Honest user-facing error messages displayed in Settings.
  static const String offlineMessage =
      'Offline — changes will sync when back online.';
  static const String permissionErrorMessage =
      'Sync permission error — please sign in again.';
  static const String genericErrorMessage =
      'Could not sync right now. Try again later.';

  String? _activeUid;
  int _sessionEpoch = 0;
  bool _isSyncing = false;
  bool _isApplyingRemoteMerge = false;
  DateTime? _lastSyncedAt;
  String? _errorMessage;

  Timer? _debounceTimer;
  Timer? _retryTimer;
  final Set<String> _dirtyCollections = <String>{};
  final Set<String> _deferredDuringRideCollections = <String>{};
  final List<StreamSubscription<CloudCollectionSnapshot>> _subscriptions = [];

  /// In-memory mirror of `camp_cloud_sync_meta` for the active user.
  bool _firstSyncDone = false;
  final Map<String, Map<String, String>> _syncedUpdatedAtByCol = {};
  final Map<String, Map<String, dynamic>> _bikeExtrasMetaByBikeId = {};

  /// Future tracking any currently executing sync pass so callers can await it.
  Future<void>? _activeSyncFuture;

  // ── Public State Getters ───────────────────────────────────────────────────

  /// Currently active Firebase UID for cloud sync, or `null` when signed out.
  String? get activeUid => _activeUid;

  /// Whether a push or pull operation is currently running.
  bool get isSyncing => _isSyncing;

  /// UTC timestamp of the last successful sync for the active user.
  DateTime? get lastSyncedAt => _lastSyncedAt;

  /// Short, honest error message when the last sync hit an offline or permission error.
  String? get errorMessage => _errorMessage;

  /// Whether the initial sign-in merge has completed for the active user.
  bool get isFirstSyncDone => _firstSyncDone;

  /// Whether a cloud store is configured (either an injected test [CloudSyncStore]
  /// or an initialized Firebase app).
  bool get isConfigured => _storeOverride != null || Firebase.apps.isNotEmpty;

  /// Formatted "last synced" string for the Settings Cloud Sync row.
  String get formattedLastSyncedAt {
    final ts = _lastSyncedAt;
    if (ts == null) return 'Not synced yet';
    final local = ts.toLocal();
    final now = DateTime.now();
    final diff = now.difference(local);
    if (diff.inSeconds < 45 && diff.inSeconds >= -5) {
      return 'Just now';
    }
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final hour = local.hour;
    final minute = local.minute.toString().padLeft(2, '0');
    final period = hour >= 12 ? 'PM' : 'AM';
    final hour12 = hour == 0 ? 12 : (hour > 12 ? hour - 12 : hour);
    if (local.year == now.year &&
        local.month == now.month &&
        local.day == now.day) {
      return 'Today, $hour12:$minute $period';
    }
    return '${months[local.month - 1]} ${local.day}, $hour12:$minute $period';
  }

  /// Configures test dependencies on the singleton instance.
  @visibleForTesting
  void configureForTesting({
    CloudSyncStore? store,
    Duration? debounceDuration,
    Duration? retryDuration,
    bool Function()? isRideTrackingActive,
  }) {
    if (store != null) _storeOverride = store;
    if (debounceDuration != null) _debounceDuration = debounceDuration;
    if (retryDuration != null) _retryDuration = retryDuration;
    if (isRideTrackingActive != null) {
      _isRideTrackingActiveOverride = isRideTrackingActive;
    }
  }

  /// Resets sync service state for test harnesses.
  @visibleForTesting
  Future<void> resetForTesting() async {
    await stopSession();
    _storeOverride = null;
    _isRideTrackingActiveOverride = null;
    _debounceDuration = const Duration(seconds: 1);
    _retryDuration = const Duration(seconds: 15);
  }

  // ── Lifecycle: Sign-In, App Start, Sign-Out ────────────────────────────────

  /// Starts cloud synchronization for [uid]: loads per-user sync metadata,
  /// attaches the [LocalStore] write hook, runs the initial pull/merge/push,
  /// and starts real-time Firestore collection snapshot listeners.
  ///
  /// Safely no-ops in unit/widget test environments where neither a test
  /// [CloudSyncStore] nor `Firebase.initializeApp()` has been configured.
  Future<void> startSession(String uid) async {
    final cleanUid = uid.trim();
    if (cleanUid.isEmpty) return;
    if (_storeOverride == null && Firebase.apps.isEmpty) return;

    if (_activeUid == cleanUid && _subscriptions.isNotEmpty) {
      return;
    }

    await stopSession();
    _activeUid = cleanUid;
    final epoch = ++_sessionEpoch;

    _localStore.onUserKeyModified = _handleLocalKeyModified;
    await _loadSyncMetadata();
    if (_sessionEpoch != epoch || _activeUid != cleanUid) return;

    await syncNow();
    if (_sessionEpoch != epoch || _activeUid != cleanUid) return;

    _startSnapshotListeners(cleanUid, epoch);
  }

  /// Stops all Firestore snapshot listeners, cancels pending debounce/retry
  /// timers, and clears in-memory session state without deleting cloud or
  /// local user data.
  Future<void> stopSession() async {
    _sessionEpoch++;
    _activeUid = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _dirtyCollections.clear();
    _deferredDuringRideCollections.clear();

    final subs = List<StreamSubscription<CloudCollectionSnapshot>>.from(
      _subscriptions,
    );
    _subscriptions.clear();
    for (final sub in subs) {
      try {
        unawaited(sub.cancel());
      } catch (_) {}
    }

    _isSyncing = false;
    _lastSyncedAt = null;
    _errorMessage = null;
    _firstSyncDone = false;
    _syncedUpdatedAtByCol.clear();
    _bikeExtrasMetaByBikeId.clear();
    notifyListeners();
  }

  /// Immediately executes a full pull-merge and push of any pending local changes.
  /// Used on sign-in, app startup, and when the user taps "Sync now" in Settings.
  Future<bool> syncNow() async {
    final uid = _activeUid;
    if (uid == null || uid.isEmpty) return false;

    _debounceTimer?.cancel();
    _debounceTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;

    if (_activeSyncFuture != null) {
      try {
        await _activeSyncFuture;
      } catch (_) {}
    }

    final epoch = _sessionEpoch;
    final future = _performFullSync(uid, epoch);
    _activeSyncFuture = future;
    try {
      await future;
      return _errorMessage == null;
    } finally {
      if (identical(_activeSyncFuture, future)) {
        _activeSyncFuture = null;
      }
    }
  }

  /// Flushes any debounced local changes immediately (useful in tests or on ride finish).
  Future<bool> flushPendingPush() async {
    final uid = _activeUid;
    if (uid == null || uid.isEmpty) return false;

    _debounceTimer?.cancel();
    _debounceTimer = null;

    if (!_isRiding && _deferredDuringRideCollections.isNotEmpty) {
      _dirtyCollections.addAll(_deferredDuringRideCollections);
      _deferredDuringRideCollections.clear();
    }

    if (_dirtyCollections.isEmpty) return true;

    final epoch = _sessionEpoch;
    return _pushDirtyCollections(uid, epoch);
  }

  // ── LocalStore Write Hook & Debouncing ─────────────────────────────────────

  void _handleLocalKeyModified(String? uid, String baseKey) {
    if (_isApplyingRemoteMerge) return;
    if (uid == null || uid != _activeUid) return;
    if (baseKey == keySyncMetadata) return;

    final collections = _collectionsForLocalKey(baseKey);
    if (collections.isEmpty) return;

    // Rule: Live GPS tracking must never write to Firestore per fix.
    // While FuelTrackerService.isRiding is true, defer bike odometer and active-bike
    // writes until the ride finishes.
    if (_isRiding &&
        (baseKey == LocalStore.keyBikes ||
            baseKey == LocalStore.keyActiveBikeId)) {
      _deferredDuringRideCollections.addAll(collections);
      return;
    }

    if (!_isRiding && _deferredDuringRideCollections.isNotEmpty) {
      _dirtyCollections.addAll(_deferredDuringRideCollections);
      _deferredDuringRideCollections.clear();
    }

    _dirtyCollections.addAll(collections);
    _scheduleDebouncedPush();
  }

  static List<String> _collectionsForLocalKey(String baseKey) {
    switch (baseKey) {
      case LocalStore.keyProfile:
        return const [CloudSyncCollections.profile];
      case LocalStore.keySettings:
      case LocalStore.keyActiveBikeId:
        return const [CloudSyncCollections.settings];
      case LocalStore.keyBikes:
        return const [CloudSyncCollections.bikes];
      case LocalStore.keyPostRideReports:
        return const [CloudSyncCollections.rides];
      case LocalStore.keyTripExpenses:
        return const [CloudSyncCollections.expenses];
      case LocalStore.keyTripBudget:
        return const [CloudSyncCollections.budgets];
      case LocalStore.keyMaintenanceItems:
        return const [CloudSyncCollections.maintenanceItems];
      case LocalStore.keyServiceSchedule:
        return const [CloudSyncCollections.serviceSchedule];
      case LocalStore.keyServiceVisits:
        return const [CloudSyncCollections.serviceVisits];
      case LocalStore.keySavedPlaces:
        return const [CloudSyncCollections.savedPlaces];
      case LocalStore.keyMechanics:
        return const [CloudSyncCollections.mechanics];
      case LocalStore.keyHarshConditions:
      case LocalStore.keyJettingBaseline:
      case LocalStore.keyChecklist:
        return const [CloudSyncCollections.bikeExtras];
      default:
        // Never sync keyInProgressRide, keyLastKnownPlace, keyRecentPlaces,
        // keyVoiceConversations, or device-only keys.
        return const [];
    }
  }

  void _scheduleDebouncedPush() {
    _debounceTimer?.cancel();
    final uid = _activeUid;
    if (uid == null) return;
    final epoch = _sessionEpoch;
    _debounceTimer = Timer(_debounceDuration, () {
      if (_sessionEpoch != epoch || _activeUid != uid) return;
      _pushDirtyCollections(uid, epoch);
    });
  }

  void _scheduleRetry() {
    _retryTimer?.cancel();
    final uid = _activeUid;
    if (uid == null) return;
    final epoch = _sessionEpoch;
    _retryTimer = Timer(_retryDuration, () {
      if (_sessionEpoch != epoch || _activeUid != uid) return;
      _pushDirtyCollections(uid, epoch);
    });
  }

  // ── Full Sync (Pull + Merge + Push) ────────────────────────────────────────

  Future<void> _performFullSync(String uid, int epoch) async {
    _isSyncing = true;
    notifyListeners();

    try {
      await _localStore.flush();
      if (_sessionEpoch != epoch || _activeUid != uid) return;

      if (!_isRiding && _deferredDuringRideCollections.isNotEmpty) {
        _dirtyCollections.addAll(_deferredDuringRideCollections);
        _deferredDuringRideCollections.clear();
      }

      // 1. Fetch all 12 remote collections under users/{uid}/...
      final remoteByCol = <String, Map<String, Map<String, dynamic>>>{};
      for (final col in CloudSyncCollections.all) {
        remoteByCol[col] = await _store.fetchCollection(uid, col);
        if (_sessionEpoch != epoch || _activeUid != uid) return;
      }

      // 2. Merge remote collections into local storage (newest updatedAt wins,
      // ties keep local, newer local items are never overwritten, device-only
      // photo paths and cache fields are preserved).
      final changedLocalCollections = <String>{};
      for (final col in CloudSyncCollections.all) {
        final remoteDocs = remoteByCol[col] ?? const {};
        final didChangeLocal = await _mergeRemoteCollectionIntoLocal(
          collection: col,
          remoteDocs: remoteDocs,
          isInitialOrFullPull: true,
        );
        if (didChangeLocal) {
          changedLocalCollections.add(col);
        }
      }

      if (changedLocalCollections.isNotEmpty) {
        await _localStore.flush();
        await _reloadControllersForCollections(changedLocalCollections);
      }

      // 3. Push any local items that are new, newer than cloud, or locally deleted.
      final pushOps = <CloudSyncBatchOperation>[];
      final pendingSyncedUpdates = <String, Map<String, String?>>{};

      for (final col in CloudSyncCollections.all) {
        if (_isRiding && col == CloudSyncCollections.bikes) {
          continue;
        }
        await _collectPushOperationsForCollection(
          collection: col,
          operationsOut: pushOps,
          syncedUpdatesOut: pendingSyncedUpdates,
        );
      }

      if (pushOps.isNotEmpty) {
        await _store.commitBatch(uid, pushOps);
        if (_sessionEpoch != epoch || _activeUid != uid) return;
        _applyCommittedSyncedUpdates(pendingSyncedUpdates);
      }

      _dirtyCollections.clear();
      _firstSyncDone = true;
      _lastSyncedAt = DateTime.now().toUtc();
      _errorMessage = null;
      await _saveSyncMetadata();
    } on CloudSyncException catch (e) {
      _handleSyncException(e);
    } catch (_) {
      _errorMessage = genericErrorMessage;
      _scheduleRetry();
    } finally {
      if (_sessionEpoch == epoch) {
        _isSyncing = false;
        notifyListeners();
      }
    }
  }

  // ── Incremental Push (Debounced Local Save) ────────────────────────────────

  Future<bool> _pushDirtyCollections(String uid, int epoch) async {
    if (_sessionEpoch != epoch || _activeUid != uid) return false;

    if (!_isRiding && _deferredDuringRideCollections.isNotEmpty) {
      _dirtyCollections.addAll(_deferredDuringRideCollections);
      _deferredDuringRideCollections.clear();
    }

    final targetCollections = _dirtyCollections
        .where((col) => !(_isRiding && col == CloudSyncCollections.bikes))
        .toList();
    if (targetCollections.isEmpty) return true;

    _isSyncing = true;
    notifyListeners();

    try {
      await _localStore.flush();
      if (_sessionEpoch != epoch || _activeUid != uid) return false;

      final pushOps = <CloudSyncBatchOperation>[];
      final pendingSyncedUpdates = <String, Map<String, String?>>{};

      for (final col in targetCollections) {
        await _collectPushOperationsForCollection(
          collection: col,
          operationsOut: pushOps,
          syncedUpdatesOut: pendingSyncedUpdates,
        );
      }

      if (pushOps.isNotEmpty) {
        await _store.commitBatch(uid, pushOps);
        if (_sessionEpoch != epoch || _activeUid != uid) return false;
        _applyCommittedSyncedUpdates(pendingSyncedUpdates);
      }

      _dirtyCollections.removeAll(targetCollections);
      _lastSyncedAt = DateTime.now().toUtc();
      _errorMessage = null;
      await _saveSyncMetadata();
      return true;
    } on CloudSyncException catch (e) {
      _handleSyncException(e);
      return false;
    } catch (_) {
      _errorMessage = genericErrorMessage;
      _scheduleRetry();
      return false;
    } finally {
      if (_sessionEpoch == epoch) {
        _isSyncing = false;
        notifyListeners();
      }
    }
  }

  void _handleSyncException(CloudSyncException e) {
    if (e.isPermissionError) {
      _errorMessage = permissionErrorMessage;
    } else if (e.isOfflineError) {
      _errorMessage = offlineMessage;
      _scheduleRetry();
    } else {
      _errorMessage = genericErrorMessage;
      _scheduleRetry();
    }
  }

  // ── Real-Time Snapshot Listeners ───────────────────────────────────────────

  void _startSnapshotListeners(String uid, int epoch) {
    for (final col in CloudSyncCollections.all) {
      final sub = _store.watchCollection(uid, col).listen(
        (snapshot) async {
          if (_sessionEpoch != epoch || _activeUid != uid) return;
          final didChange = await _mergeRemoteCollectionIntoLocal(
            collection: snapshot.collection,
            remoteDocs: snapshot.documents,
            isInitialOrFullPull: false,
          );
          if (didChange && _sessionEpoch == epoch && _activeUid == uid) {
            await _localStore.flush();
            await _reloadControllersForCollections({snapshot.collection});
            _lastSyncedAt = DateTime.now().toUtc();
            _errorMessage = null;
            await _saveSyncMetadata();
            notifyListeners();
          }
        },
        onError: (Object error) {
          if (_sessionEpoch != epoch || _activeUid != uid) return;
          if (error is CloudSyncException) {
            _handleSyncException(error);
            notifyListeners();
          }
        },
      );
      _subscriptions.add(sub);
    }
  }

  // ── Diff & Build Push Operations ───────────────────────────────────────────

  Future<void> _collectPushOperationsForCollection({
    required String collection,
    required List<CloudSyncBatchOperation> operationsOut,
    required Map<String, Map<String, String?>> syncedUpdatesOut,
  }) async {
    final localDocs = await _readLocalCollectionDocs(collection);
    final syncedMap = _syncedUpdatedAtByCol[collection] ?? const {};
    final colUpdates = syncedUpdatesOut.putIfAbsent(collection, () => {});

    // 1. Check for added or modified local documents
    for (final entry in localDocs.entries) {
      final docId = entry.key;
      final localDoc = entry.value;
      final localUpdatedAt =
          CloudSyncCodec.parseUpdatedAt(localDoc['updatedAt']) ??
              DateTime.now().toUtc();
      final lastSyncedIso = syncedMap[docId];
      final lastSyncedAt = CloudSyncCodec.parseUpdatedAt(lastSyncedIso);

      if (lastSyncedAt == null || localUpdatedAt.isAfter(lastSyncedAt)) {
        final cloudPayload = _stripDeviceOnlyFields(collection, localDoc);
        operationsOut.add(
          CloudSyncBatchOperation.set(
            collection: collection,
            docId: docId,
            data: CloudSyncCodec.toCloudMap(cloudPayload),
          ),
        );
        colUpdates[docId] = localUpdatedAt.toIso8601String();
      }
    }

    // 2. Check for locally deleted documents that were previously synced
    for (final syncedDocId in syncedMap.keys) {
      if (!localDocs.containsKey(syncedDocId)) {
        operationsOut.add(
          CloudSyncBatchOperation.delete(
            collection: collection,
            docId: syncedDocId,
          ),
        );
        colUpdates[syncedDocId] = null;
      }
    }
  }

  void _applyCommittedSyncedUpdates(
    Map<String, Map<String, String?>> pendingSyncedUpdates,
  ) {
    for (final colEntry in pendingSyncedUpdates.entries) {
      final colMap = _syncedUpdatedAtByCol.putIfAbsent(colEntry.key, () => {});
      for (final docEntry in colEntry.value.entries) {
        if (docEntry.value == null) {
          colMap.remove(docEntry.key);
        } else {
          colMap[docEntry.key] = docEntry.value!;
        }
      }
    }
  }

  // ── Pull & Merge Remote Collection into LocalStore ─────────────────────────

  Future<bool> _mergeRemoteCollectionIntoLocal({
    required String collection,
    required Map<String, Map<String, dynamic>> remoteDocs,
    required bool isInitialOrFullPull,
  }) async {
    final localDocs = await _readLocalCollectionDocs(collection);
    final syncedMap = _syncedUpdatedAtByCol.putIfAbsent(collection, () => {});
    final mergedDocs = Map<String, Map<String, dynamic>>.from(localDocs);
    bool changedLocal = false;

    // 1. Evaluate each remote document against local
    for (final entry in remoteDocs.entries) {
      final docId = entry.key;
      final remoteCloudDoc = entry.value;
      final remoteLocalJson = CloudSyncCodec.toLocalJson(remoteCloudDoc);
      final remoteUpdatedAt =
          CloudSyncCodec.parseUpdatedAt(remoteCloudDoc['updatedAt']) ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

      final existingLocal = localDocs[docId];
      if (existingLocal == null) {
        // Check if this document was deleted locally since the last sync and is waiting to push
        final lastSyncedIso = syncedMap[docId];
        final lastSyncedAt = CloudSyncCodec.parseUpdatedAt(lastSyncedIso);
        final wasDeletedLocally =
            _firstSyncDone && lastSyncedAt != null && !remoteUpdatedAt.isAfter(lastSyncedAt);
        if (wasDeletedLocally) {
          // Keep local deletion; push phase will delete it from cloud.
          continue;
        }

        // New remote item (or modified remotely after local delete) -> adopt into local
        mergedDocs[docId] = _mergeDeviceOnlyFields(
          collection: collection,
          remoteJson: remoteLocalJson,
          localJson: null,
        );
        syncedMap[docId] = remoteUpdatedAt.toIso8601String();
        changedLocal = true;
      } else {
        final localUpdatedAt =
            CloudSyncCodec.parseUpdatedAt(existingLocal['updatedAt']) ??
                DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

        if (remoteUpdatedAt.isAfter(localUpdatedAt)) {
          // Remote is strictly newer -> merge remote into local, preserving device-only fields
          mergedDocs[docId] = _mergeDeviceOnlyFields(
            collection: collection,
            remoteJson: remoteLocalJson,
            localJson: existingLocal,
          );
          syncedMap[docId] = remoteUpdatedAt.toIso8601String();
          changedLocal = true;
        } else if (localUpdatedAt.isAfter(remoteUpdatedAt)) {
          // Local is strictly newer -> never overwrite local!
          // Set syncedMap[docId] to remoteUpdatedAt so the push pass uploads the newer local version.
          syncedMap[docId] = remoteUpdatedAt.toIso8601String();
        } else {
          // Tie -> keep local (no overwrite, already in sync).
          syncedMap[docId] = localUpdatedAt.toIso8601String();
        }
      }
    }

    // 2. Handle remote deletions when receiving snapshot updates (or full pull after firstSyncDone)
    if (_firstSyncDone && !isInitialOrFullPull) {
      for (final localId in localDocs.keys.toList()) {
        if (!remoteDocs.containsKey(localId) && syncedMap.containsKey(localId)) {
          final localUpdatedAt =
              CloudSyncCodec.parseUpdatedAt(localDocs[localId]?['updatedAt']);
          final syncedUpdatedAt =
              CloudSyncCodec.parseUpdatedAt(syncedMap[localId]);
          // Only remove locally if the local item was not edited after the last sync
          if (localUpdatedAt == null ||
              syncedUpdatedAt == null ||
              !localUpdatedAt.isAfter(syncedUpdatedAt)) {
            mergedDocs.remove(localId);
            syncedMap.remove(localId);
            changedLocal = true;
          }
        }
      }
    }

    if (changedLocal) {
      await _writeMergedCollectionToLocal(collection, mergedDocs);
    }

    return changedLocal;
  }

  // ── Device-Only Field Stripping & Preservation ─────────────────────────────

  static Map<String, dynamic> _stripDeviceOnlyFields(
    String collection,
    Map<String, dynamic> localDoc,
  ) {
    final copy = Map<String, dynamic>.from(localDoc);
    switch (collection) {
      case CloudSyncCollections.profile:
        copy.remove('avatarPath');
        break;
      case CloudSyncCollections.settings:
        copy.remove('cachedPacksSizeGb');
        copy.remove('cachedPacksSubtitle');
        copy.remove('localCacheSizeGb');
        break;
      case CloudSyncCollections.bikes:
        copy.remove('imagePath');
        break;
      case CloudSyncCollections.mechanics:
        copy.remove('photoPath');
        copy.remove('photo');
        break;
    }
    return copy;
  }

  static Map<String, dynamic> _mergeDeviceOnlyFields({
    required String collection,
    required Map<String, dynamic> remoteJson,
    required Map<String, dynamic>? localJson,
  }) {
    final merged = Map<String, dynamic>.from(remoteJson);
    if (localJson == null) return merged;

    switch (collection) {
      case CloudSyncCollections.profile:
        if (localJson['avatarPath'] != null) {
          merged['avatarPath'] = localJson['avatarPath'];
        }
        break;
      case CloudSyncCollections.settings:
        if (localJson.containsKey('cachedPacksSizeGb')) {
          merged['cachedPacksSizeGb'] = localJson['cachedPacksSizeGb'];
        }
        if (localJson.containsKey('cachedPacksSubtitle')) {
          merged['cachedPacksSubtitle'] = localJson['cachedPacksSubtitle'];
        }
        if (localJson.containsKey('localCacheSizeGb')) {
          merged['localCacheSizeGb'] = localJson['localCacheSizeGb'];
        }
        break;
      case CloudSyncCollections.bikes:
        if (localJson['imagePath'] != null) {
          merged['imagePath'] = localJson['imagePath'];
        }
        break;
      case CloudSyncCollections.mechanics:
        if (localJson['photoPath'] != null) {
          merged['photoPath'] = localJson['photoPath'];
        }
        break;
    }
    return merged;
  }

  // ── Reading & Writing LocalStore Collections ───────────────────────────────

  Future<Map<String, Map<String, dynamic>>> _readLocalCollectionDocs(
    String collection,
  ) async {
    switch (collection) {
      case CloudSyncCollections.profile:
        final raw = await _localStore.readJson(LocalStore.keyProfile);
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          return {'main': map};
        }
        return {};

      case CloudSyncCollections.settings:
        final raw = await _localStore.readJson(LocalStore.keySettings);
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final activeBikeId =
              await _localStore.readString(LocalStore.keyActiveBikeId);
          if (activeBikeId != null && activeBikeId.isNotEmpty) {
            map['activeBikeId'] = activeBikeId;
          }
          return {'main': map};
        }
        return {};

      case CloudSyncCollections.bikes:
        return _readLocalListById(LocalStore.keyBikes);

      case CloudSyncCollections.rides:
        return _readLocalListById(LocalStore.keyPostRideReports);

      case CloudSyncCollections.expenses:
        return _readLocalListById(LocalStore.keyTripExpenses);

      case CloudSyncCollections.budgets:
        final raw = await _localStore.readJson(LocalStore.keyTripBudget);
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final tripName = map['tripName']?.toString().trim() ?? '';
          final capAmount = (map['capAmount'] as num?)?.toDouble() ?? 0.0;
          if (tripName.isEmpty && capAmount <= 0) {
            return {};
          }
          final id = (map['id']?.toString().trim().isNotEmpty ?? false)
              ? map['id'].toString().trim()
              : 'budget-active';
          map['id'] = id;
          return {id: map};
        }
        return {};

      case CloudSyncCollections.maintenanceItems:
        return _readLocalListById(LocalStore.keyMaintenanceItems);

      case CloudSyncCollections.serviceSchedule:
        final raw = await _localStore.readJson(LocalStore.keyServiceSchedule);
        if (raw is! Map) return {};
        final out = <String, Map<String, dynamic>>{};
        for (final entry in raw.entries) {
          final bikeId = entry.key.toString();
          final list = entry.value;
          if (list is List) {
            for (final item in list) {
              if (item is Map) {
                final map = Map<String, dynamic>.from(item);
                final rawId = map['id']?.toString().trim() ?? '';
                if (rawId.isEmpty) continue;
                map['bikeId'] ??= bikeId;
                out[rawId] = map;
              }
            }
          }
        }
        return out;

      case CloudSyncCollections.serviceVisits:
        return _readLocalListById(LocalStore.keyServiceVisits);

      case CloudSyncCollections.savedPlaces:
        return _readLocalListById(LocalStore.keySavedPlaces);

      case CloudSyncCollections.mechanics:
        return _readLocalListById(LocalStore.keyMechanics);

      case CloudSyncCollections.bikeExtras:
        return _readLocalBikeExtrasDocs();

      default:
        return {};
    }
  }

  Future<Map<String, Map<String, dynamic>>> _readLocalListById(
    String key,
  ) async {
    final raw = await _localStore.readJson(key);
    if (raw is! List) return {};
    final out = <String, Map<String, dynamic>>{};
    for (final item in raw) {
      if (item is Map) {
        final map = Map<String, dynamic>.from(item);
        final id = map['id']?.toString().trim() ?? '';
        if (id.isNotEmpty) {
          out[id] = map;
        }
      }
    }
    return out;
  }

  Future<Map<String, Map<String, dynamic>>> _readLocalBikeExtrasDocs() async {
    final harshRaw = await _localStore.readJson(LocalStore.keyHarshConditions);
    final jettingRaw =
        await _localStore.readJson(LocalStore.keyJettingBaseline);
    final checklistRaw = await _localStore.readJson(LocalStore.keyChecklist);

    final harshMap = harshRaw is Map
        ? Map<String, dynamic>.from(harshRaw)
        : <String, dynamic>{};
    final jettingMap = jettingRaw is Map
        ? Map<String, dynamic>.from(jettingRaw)
        : <String, dynamic>{};
    final checklistMap = checklistRaw is Map
        ? Map<String, dynamic>.from(checklistRaw)
        : <String, dynamic>{};

    final bikeIds = <String>{
      ...harshMap.keys.map((k) => k.toString()),
      ...jettingMap.keys.map((k) => k.toString()),
      ...checklistMap.keys
          .map((k) => k.toString())
          .where((k) => k != 'customChecks' && k != 'lastChecked'),
    };

    final nowIso = DateTime.now().toUtc().toIso8601String();
    final out = <String, Map<String, dynamic>>{};

    for (final bikeId in bikeIds) {
      if (bikeId.trim().isEmpty) continue;
      final bool isHarsh = harshMap[bikeId] == true;
      final Map<String, dynamic>? jetting = jettingMap[bikeId] is Map
          ? Map<String, dynamic>.from(jettingMap[bikeId] as Map)
          : null;

      Map<String, bool> checklistItems = {};
      String? lastCheckedIso;
      List<String> customChecks = [];

      final rawCheck = checklistMap[bikeId];
      if (rawCheck is Map) {
        final checkData = Map<String, dynamic>.from(rawCheck);
        if (checkData['items'] is Map) {
          checklistItems = (checkData['items'] as Map).map(
            (k, v) => MapEntry(k.toString(), v == true),
          );
        }
        if (checkData['lastChecked'] is String) {
          lastCheckedIso = checkData['lastChecked'] as String;
        }
        if (checkData['customChecks'] is List) {
          customChecks = (checkData['customChecks'] as List)
              .map((e) => e.toString())
              .toList();
        }
      }

      final payloadWithoutDates = <String, dynamic>{
        'id': bikeId,
        'bikeId': bikeId,
        'harshConditions': isHarsh,
        'jettingBaseline': jetting,
        'checklist': checklistItems,
        'checklistLastChecked': lastCheckedIso,
        'customChecks': customChecks,
      };
      final fingerprint = jsonEncode(payloadWithoutDates);
      final existingMeta = _bikeExtrasMetaByBikeId[bikeId];

      String createdAtIso;
      String updatedAtIso;
      if (existingMeta == null) {
        createdAtIso = nowIso;
        updatedAtIso = nowIso;
        _bikeExtrasMetaByBikeId[bikeId] = {
          'createdAt': createdAtIso,
          'updatedAt': updatedAtIso,
          'fingerprint': fingerprint,
        };
      } else if (existingMeta['fingerprint'] != fingerprint) {
        createdAtIso = existingMeta['createdAt'] as String? ?? nowIso;
        updatedAtIso = nowIso;
        _bikeExtrasMetaByBikeId[bikeId] = {
          'createdAt': createdAtIso,
          'updatedAt': updatedAtIso,
          'fingerprint': fingerprint,
        };
      } else {
        createdAtIso = existingMeta['createdAt'] as String? ?? nowIso;
        updatedAtIso = existingMeta['updatedAt'] as String? ?? nowIso;
      }

      out[bikeId] = {
        ...payloadWithoutDates,
        'createdAt': createdAtIso,
        'updatedAt': updatedAtIso,
      };
    }

    return out;
  }

  Future<void> _writeMergedCollectionToLocal(
    String collection,
    Map<String, Map<String, dynamic>> mergedDocs,
  ) async {
    _isApplyingRemoteMerge = true;
    try {
      switch (collection) {
        case CloudSyncCollections.profile:
          final mainDoc = mergedDocs['main'];
          if (mainDoc != null) {
            await _localStore.writeJson(LocalStore.keyProfile, mainDoc);
          }
          break;

        case CloudSyncCollections.settings:
          final mainDoc = mergedDocs['main'];
          if (mainDoc != null) {
            final copy = Map<String, dynamic>.from(mainDoc);
            final activeBikeId = copy.remove('activeBikeId') as String?;
            await _localStore.writeJson(LocalStore.keySettings, copy);
            if (activeBikeId != null && activeBikeId.isNotEmpty) {
              await _localStore.writeString(
                LocalStore.keyActiveBikeId,
                activeBikeId,
              );
            }
          }
          break;

        case CloudSyncCollections.bikes:
          await _localStore.writeJson(
            LocalStore.keyBikes,
            mergedDocs.values.toList(),
          );
          break;

        case CloudSyncCollections.rides:
          await _localStore.writeJson(
            LocalStore.keyPostRideReports,
            mergedDocs.values.toList(),
          );
          break;

        case CloudSyncCollections.expenses:
          await _localStore.writeJson(
            LocalStore.keyTripExpenses,
            mergedDocs.values.toList(),
          );
          break;

        case CloudSyncCollections.budgets:
          final firstBudget =
              mergedDocs.values.isNotEmpty ? mergedDocs.values.first : null;
          await _localStore.writeJson(LocalStore.keyTripBudget, firstBudget);
          break;

        case CloudSyncCollections.maintenanceItems:
          await _localStore.writeJson(
            LocalStore.keyMaintenanceItems,
            mergedDocs.values.toList(),
          );
          break;

        case CloudSyncCollections.serviceSchedule:
          final grouped = <String, List<Map<String, dynamic>>>{};
          for (final doc in mergedDocs.values) {
            final bikeId = doc['bikeId']?.toString().trim() ?? '';
            if (bikeId.isEmpty) continue;
            grouped.putIfAbsent(bikeId, () => []).add(doc);
          }
          await _localStore.writeJson(LocalStore.keyServiceSchedule, grouped);
          break;

        case CloudSyncCollections.serviceVisits:
          await _localStore.writeJson(
            LocalStore.keyServiceVisits,
            mergedDocs.values.toList(),
          );
          break;

        case CloudSyncCollections.savedPlaces:
          await _localStore.writeJson(
            LocalStore.keySavedPlaces,
            mergedDocs.values.toList(),
          );
          break;

        case CloudSyncCollections.mechanics:
          await _localStore.writeJson(
            LocalStore.keyMechanics,
            mergedDocs.values.toList(),
          );
          break;

        case CloudSyncCollections.bikeExtras:
          await _writeMergedBikeExtrasToLocal(mergedDocs);
          break;
      }
    } finally {
      _isApplyingRemoteMerge = false;
    }
  }

  Future<void> _writeMergedBikeExtrasToLocal(
    Map<String, Map<String, dynamic>> mergedDocs,
  ) async {
    final harshMap = <String, dynamic>{};
    final jettingMap = <String, dynamic>{};
    final checklistMap = <String, dynamic>{};

    for (final entry in mergedDocs.entries) {
      final bikeId = entry.key;
      final doc = entry.value;
      final bool isHarsh = doc['harshConditions'] == true;
      harshMap[bikeId] = isHarsh;

      if (doc['jettingBaseline'] is Map) {
        jettingMap[bikeId] =
            Map<String, dynamic>.from(doc['jettingBaseline'] as Map);
      }

      final checklistItems = doc['checklist'] is Map
          ? (doc['checklist'] as Map).map(
              (k, v) => MapEntry(k.toString(), v == true),
            )
          : <String, bool>{};
      final lastCheckedIso = doc['checklistLastChecked']?.toString();
      final customChecks = doc['customChecks'] is List
          ? (doc['customChecks'] as List).map((e) => e.toString()).toList()
          : <String>[];

      checklistMap[bikeId] = <String, dynamic>{
        'items': checklistItems,
        'lastChecked': lastCheckedIso,
        'customChecks': customChecks,
      };

      final payloadWithoutDates = <String, dynamic>{
        'id': bikeId,
        'bikeId': bikeId,
        'harshConditions': isHarsh,
        'jettingBaseline': jettingMap[bikeId],
        'checklist': checklistItems,
        'checklistLastChecked': lastCheckedIso,
        'customChecks': customChecks,
      };
      _bikeExtrasMetaByBikeId[bikeId] = {
        'createdAt': doc['createdAt']?.toString() ??
            DateTime.now().toUtc().toIso8601String(),
        'updatedAt': doc['updatedAt']?.toString() ??
            DateTime.now().toUtc().toIso8601String(),
        'fingerprint': jsonEncode(payloadWithoutDates),
      };
    }

    await _localStore.writeJson(LocalStore.keyHarshConditions, harshMap);
    await _localStore.writeJson(LocalStore.keyJettingBaseline, jettingMap);
    await _localStore.writeJson(LocalStore.keyChecklist, checklistMap);
  }

  Future<void> _reloadControllersForCollections(
    Set<String> collections,
  ) async {
    final repos = AppRepositories.instance;
    if (collections.contains(CloudSyncCollections.profile)) {
      try {
        await ProfileController.instance.load(repos.profileRepository);
      } catch (_) {}
    }
    if (collections.contains(CloudSyncCollections.settings)) {
      try {
        await SettingsController.instance.load(repos.settingsRepository);
      } catch (_) {}
    }
    if (collections.contains(CloudSyncCollections.bikes) ||
        collections.contains(CloudSyncCollections.settings)) {
      try {
        await ActiveBikeController.instance.load(repos.bikeRepository);
      } catch (_) {}
    }
    if (collections.contains(CloudSyncCollections.rides)) {
      try {
        await PostRideReportController.instance.load(
          repos.rideReportRepository,
        );
      } catch (_) {}
    }
    if (collections.contains(CloudSyncCollections.expenses) ||
        collections.contains(CloudSyncCollections.budgets)) {
      try {
        await TripBudgetController.instance.load(repos.financeRepository);
      } catch (_) {}
    }
    if (collections.contains(CloudSyncCollections.maintenanceItems)) {
      try {
        await MaintenanceController.instance.loadMaintenanceItems();
      } catch (_) {}
    }
    if (collections.contains(CloudSyncCollections.serviceSchedule) ||
        collections.contains(CloudSyncCollections.bikeExtras)) {
      try {
        for (final bike in ActiveBikeController.instance.bikes) {
          await MaintenanceController.instance.loadSchedule(bike.id);
          await MaintenanceController.instance.loadCustomChecks(bike.id);
        }
      } catch (_) {}
    }
    if (collections.contains(CloudSyncCollections.serviceVisits)) {
      try {
        await ServiceVisitController.instance.load(
          repos.serviceVisitRepository,
        );
      } catch (_) {}
    }
    if (collections.contains(CloudSyncCollections.mechanics)) {
      try {
        await MechanicController.instance.load(repos.mechanicRepository);
      } catch (_) {}
    }
  }

  // ── Sync Metadata Persistence ──────────────────────────────────────────────

  Future<void> _loadSyncMetadata() async {
    _firstSyncDone = false;
    _lastSyncedAt = null;
    _syncedUpdatedAtByCol.clear();
    _bikeExtrasMetaByBikeId.clear();

    final raw = await _localStore.readJson(keySyncMetadata);
    if (raw is! Map) return;

    _firstSyncDone = raw['firstSyncDone'] == true;
    if (raw['lastSyncedAt'] is String) {
      _lastSyncedAt = DateTime.tryParse(raw['lastSyncedAt'] as String)?.toUtc();
    }

    final rawSynced = raw['syncedState'];
    if (rawSynced is Map) {
      for (final colEntry in rawSynced.entries) {
        if (colEntry.value is Map) {
          final docMap = <String, String>{};
          for (final docEntry in (colEntry.value as Map).entries) {
            if (docEntry.value is String) {
              docMap[docEntry.key.toString()] = docEntry.value as String;
            }
          }
          _syncedUpdatedAtByCol[colEntry.key.toString()] = docMap;
        }
      }
    }

    final rawExtrasMeta = raw['bikeExtrasMeta'];
    if (rawExtrasMeta is Map) {
      for (final entry in rawExtrasMeta.entries) {
        if (entry.value is Map) {
          _bikeExtrasMetaByBikeId[entry.key.toString()] =
              Map<String, dynamic>.from(entry.value as Map);
        }
      }
    }
  }

  Future<void> _saveSyncMetadata() async {
    if (_activeUid == null) return;
    _isApplyingRemoteMerge = true;
    try {
      await _localStore.writeJson(keySyncMetadata, {
        'firstSyncDone': _firstSyncDone,
        'lastSyncedAt': _lastSyncedAt?.toUtc().toIso8601String(),
        'syncedState': _syncedUpdatedAtByCol,
        'bikeExtrasMeta': _bikeExtrasMetaByBikeId,
      });
    } finally {
      _isApplyingRemoteMerge = false;
    }
  }
}
