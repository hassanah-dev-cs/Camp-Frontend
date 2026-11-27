import 'package:flutter/foundation.dart';

import '../../../core/utils/id_generator.dart';

/// Domain model representing a user-logged post-ride debrief.
/// Used to compute real-world wear multipliers and ride pattern insights.
@immutable
class PostRideReport {
  const PostRideReport({
    required this.id,
    required this.bikeId,
    required this.date,
    required this.distanceKm,
    required this.terrainTags,
    this.durationHours,
    this.notes,
    this.flaggedIssues,
    String? routeTitle,
    this.source = 'manual',
    this.trackedDistanceKm,
    this.preRideOdometerKm,
    this.terrainSplit,
    this.isLegacyUnlabelled = false,
    this.startedAt,
    this.endedAt,
    this.createdAt,
    this.updatedAt,
  }) : explicitRouteTitle = routeTitle;

  factory PostRideReport.fromJson(Map<String, dynamic> json) {
    DateTime? parseUtc(dynamic val) {
      if (val == null) return null;
      if (val is String) return DateTime.tryParse(val)?.toUtc();
      return null;
    }

    final rawId = json['id'] as String?;
    final effectiveId = (rawId != null && rawId.trim().isNotEmpty)
        ? rawId.trim()
        : generateId('rep');

    final reportDate =
        DateTime.tryParse(json['date'] as String? ?? '') ?? DateTime.now();
    final createdUtc = parseUtc(json['createdAt']) ?? reportDate.toUtc();
    final updatedUtc = parseUtc(json['updatedAt']) ?? createdUtc;

    final double? parsedDuration = (json['durationHours'] as num?)?.toDouble() ??
        (json['durationMinutes'] != null
            ? (json['durationMinutes'] as num).toDouble() / 60.0
            : null);

    final bool hasExplicitSplit = json.containsKey('terrainSplit');
    Map<String, double>? parsedSplit;
    if (hasExplicitSplit && json['terrainSplit'] is Map) {
      final rawMap = json['terrainSplit'] as Map;
      final temp = <String, double>{};
      for (final entry in rawMap.entries) {
        final numVal = entry.value;
        if (numVal is num) {
          temp[entry.key.toString()] = numVal.toDouble();
        }
      }
      parsedSplit = normalizeTerrainSplit(temp);
    }

    return PostRideReport(
      id: effectiveId,
      createdAt: createdUtc,
      updatedAt: updatedUtc,
      bikeId: json['bikeId'] as String? ?? 'unknown-bike',
      date: reportDate,
      distanceKm: (json['distanceKm'] as num?)?.toDouble() ?? 0.0,
      durationHours: parsedDuration,
      terrainTags: (json['terrainTags'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      notes: json['notes'] as String?,
      flaggedIssues: json['flaggedIssues'] as String?,
      routeTitle: json['routeTitle'] as String?,
      source: json['source'] as String? ?? 'manual',
      trackedDistanceKm: (json['trackedDistanceKm'] as num?)?.toDouble(),
      preRideOdometerKm: (json['preRideOdometerKm'] as num?)?.toDouble(),
      terrainSplit: parsedSplit,
      startedAt: parseUtc(json['startedAt']),
      endedAt: parseUtc(json['endedAt']),
    );
  }

  /// Canonical terrain type keys used by [FuelEstimator].
  static const String terrainCity = 'city';
  static const String terrainHighway = 'highway';
  static const String terrainOffroad = 'offroad';

  /// Maps a raw terrain tag or key to one of [terrainCity], [terrainHighway],
  /// or [terrainOffroad], or returns `null` if unrecognized.
  static String? normalizeTerrainKey(String raw) {
    final normalized = raw.trim().toLowerCase();
    switch (normalized) {
      case 'city':
      case 'urban':
        return terrainCity;
      case 'highway':
      case 'motorway':
      case 'freeway':
        return terrainHighway;
      case 'off-road':
      case 'offroad':
      case 'off road':
      case 'mountain':
      case 'trail':
      case 'gravel':
      case 'dirt':
        return terrainOffroad;
      default:
        return null;
    }
  }

  /// Computes a normalized terrain split (summing to 1.0) from debrief [tags].
  ///
  /// - Single recognized choice -> 100% (`1.0`) to that terrain type.
  /// - Multiple recognized choices -> equal shares across the distinct types.
  /// - No recognized choice -> empty map (unlabelled).
  static Map<String, double> splitFromTags(Iterable<String> tags) {
    final types = <String>[];
    for (final tag in tags) {
      final canonical = normalizeTerrainKey(tag);
      if (canonical != null && !types.contains(canonical)) {
        types.add(canonical);
      }
    }
    if (types.isEmpty) return const <String, double>{};
    final share = 1.0 / types.length;
    return Map<String, double>.unmodifiable({
      for (final t in types) t: share,
    });
  }

  /// Normalizes an explicit [raw] terrain split map so keys are canonical
  /// (`city`, `highway`, `offroad`) and positive shares sum to `1.0`.
  static Map<String, double> normalizeTerrainSplit(Map<String, double>? raw) {
    if (raw == null || raw.isEmpty) return const <String, double>{};
    final accum = <String, double>{};
    for (final entry in raw.entries) {
      final key = normalizeTerrainKey(entry.key);
      final val = entry.value;
      if (key != null && val.isFinite && val > 0) {
        accum[key] = (accum[key] ?? 0.0) + val;
      }
    }
    final total = accum.values.fold<double>(0.0, (a, b) => a + b);
    if (total <= 0) return const <String, double>{};
    return Map<String, double>.unmodifiable({
      for (final entry in accum.entries) entry.key: entry.value / total,
    });
  }

  /// Unique identifier for this report log.
  final String id;

  String get effectiveId => id;

  /// Timestamp when report was created (UTC).
  final DateTime? createdAt;

  /// Timestamp when report was last updated (UTC).
  final DateTime? updatedAt;

  DateTime get effectiveCreatedAt => createdAt?.toUtc() ?? date.toUtc();
  DateTime get effectiveUpdatedAt => updatedAt?.toUtc() ?? effectiveCreatedAt;

  /// Identifier of the bike used on the expedition.
  final String bikeId;

  /// Date and time when the ride took place.
  final DateTime date;

  /// Distance covered during the ride in kilometers.
  final double distanceKm;

  /// Riding duration in hours (optional).
  final double? durationHours;

  /// Terrain classifications encountered (e.g., 'City', 'Highway', 'Off-road', 'Mountain').
  final List<String> terrainTags;

  /// General rider notes or trail observations.
  final String? notes;

  /// Optional specific mechanical symptoms or issues flagged during ride.
  final String? flaggedIssues;

  /// Explicit custom or destination route title.
  final String? explicitRouteTitle;

  /// Source provenance: 'tracked' (from FuelTrackerService) or 'manual' (from debrief).
  final String source;

  /// Original live GPS-tracked distance (km) applied to the odometer for `'tracked'` rides.
  final double? trackedDistanceKm;

  /// Bike odometer reading (km) captured just before a `'tracked'` ride updated it live.
  /// Used to ensure downward edits never push the odometer below the pre-ride baseline.
  final double? preRideOdometerKm;

  /// Optional explicit terrain split (`city`, `highway`, `offroad` -> share in `0..1`).
  final Map<String, double>? terrainSplit;

  /// True when loaded from legacy JSON that had no `terrainSplit` field.
  final bool isLegacyUnlabelled;

  /// Normalized terrain split (`city`, `highway`, `offroad` shares summing to `1.0`),
  /// or empty map when the ride is unlabelled (including legacy rides).
  Map<String, double> get effectiveTerrainSplit {
    if (isLegacyUnlabelled) return const <String, double>{};
    if (terrainSplit != null && terrainSplit!.isNotEmpty) {
      return normalizeTerrainSplit(terrainSplit);
    }
    return splitFromTags(terrainTags);
  }

  /// Whether this ride has a city / highway / offroad label or split for fuel estimation.
  bool get isTerrainLabelled => effectiveTerrainSplit.isNotEmpty;

  /// Wall-clock timestamp when tracking started (optional).
  final DateTime? startedAt;

  /// Wall-clock timestamp when tracking finished (optional).
  final DateTime? endedAt;

  /// Whether this report originated from live GPS ride tracking.
  bool get isTracked => source == 'tracked';

  /// Whether this report was manually logged by the rider.
  bool get isManual => source != 'tracked';

  /// Convenience getter for combined notes or flagged issues.
  String? get combinedNotes {
    if (notes != null && notes!.isNotEmpty && flaggedIssues != null && flaggedIssues!.isNotEmpty) {
      return '$notes ($flaggedIssues)';
    }
    return notes ?? flaggedIssues;
  }

  /// Formatted date string in the phone's local time (e.g., 'Oct 14, 2026').
  String get formattedDate {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final local = date.toLocal();
    return '${months[local.month - 1]} ${local.day}, ${local.year}';
  }

  /// Primary terrain tag or 'Mixed'.
  String get terrain => terrainTags.isNotEmpty ? terrainTags.first : 'Mixed';

  /// Primary route title: uses explicit route title if set, or notes snippet, or date fallback.
  String get routeTitle {
    if (explicitRouteTitle != null && explicitRouteTitle!.trim().isNotEmpty) {
      return explicitRouteTitle!.trim();
    }
    if (notes != null && notes!.trim().isNotEmpty) {
      final firstLine = notes!.trim().split('\n').first;
      return firstLine.length > 40 ? '${firstLine.substring(0, 40)}...' : firstLine;
    }
    return 'Ride on $formattedDate';
  }

  /// Duration in minutes (computed from durationHours).
  int? get durationMinutes => durationHours != null ? (durationHours! * 60).round() : null;

  PostRideReport copyWith({
    String? id,
    String? bikeId,
    DateTime? date,
    double? distanceKm,
    double? durationHours,
    List<String>? terrainTags,
    String? notes,
    String? flaggedIssues,
    String? routeTitle,
    String? source,
    double? trackedDistanceKm,
    double? preRideOdometerKm,
    Map<String, double>? terrainSplit,
    bool? isLegacyUnlabelled,
    DateTime? startedAt,
    DateTime? endedAt,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    final nextTags = terrainTags ?? this.terrainTags;
    final nextSplit = terrainSplit ??
        (terrainTags != null ? splitFromTags(terrainTags) : this.terrainSplit);
    final nextLegacyUnlabelled = isLegacyUnlabelled ??
        ((terrainTags != null || terrainSplit != null)
            ? false
            : this.isLegacyUnlabelled);

    return PostRideReport(
      id: id ?? this.id,
      bikeId: bikeId ?? this.bikeId,
      date: date ?? this.date,
      distanceKm: distanceKm ?? this.distanceKm,
      durationHours: durationHours ?? this.durationHours,
      terrainTags: nextTags,
      notes: notes ?? this.notes,
      flaggedIssues: flaggedIssues ?? this.flaggedIssues,
      routeTitle: routeTitle ?? explicitRouteTitle,
      source: source ?? this.source,
      trackedDistanceKm: trackedDistanceKm ?? this.trackedDistanceKm,
      preRideOdometerKm: preRideOdometerKm ?? this.preRideOdometerKm,
      terrainSplit: nextSplit,
      isLegacyUnlabelled: nextLegacyUnlabelled,
      startedAt: startedAt ?? this.startedAt,
      endedAt: endedAt ?? this.endedAt,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? DateTime.now().toUtc(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PostRideReport &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          bikeId == other.bikeId &&
          date == other.date &&
          distanceKm == other.distanceKm &&
          durationHours == other.durationHours &&
          listEquals(terrainTags, other.terrainTags) &&
          notes == other.notes &&
          flaggedIssues == other.flaggedIssues &&
          explicitRouteTitle == other.explicitRouteTitle &&
          source == other.source &&
          trackedDistanceKm == other.trackedDistanceKm &&
          preRideOdometerKm == other.preRideOdometerKm &&
          mapEquals(effectiveTerrainSplit, other.effectiveTerrainSplit) &&
          startedAt == other.startedAt &&
          endedAt == other.endedAt;

  @override
  int get hashCode => Object.hash(
        id,
        bikeId,
        date,
        distanceKm,
        durationHours,
        Object.hashAll(terrainTags),
        notes,
        flaggedIssues,
        explicitRouteTitle,
        source,
        trackedDistanceKm,
        preRideOdometerKm,
        Object.hashAll(
          effectiveTerrainSplit.entries
              .map((e) => Object.hash(e.key, e.value)),
        ),
        startedAt,
        endedAt,
      );

  @override
  String toString() =>
      'PostRideReport(id: $id, bike: $bikeId, title: $routeTitle, dist: ${distanceKm}km, tracked: ${trackedDistanceKm}km, duration: ${durationHours}h, source: $source, terrain: $terrainTags)';

  Map<String, dynamic> toJson() => {
        'id': id,
        'createdAt': effectiveCreatedAt.toIso8601String(),
        'updatedAt': effectiveUpdatedAt.toIso8601String(),
        'bikeId': bikeId,
        'date': date.toIso8601String(),
        'distanceKm': distanceKm,
        'durationHours': durationHours,
        'terrainTags': terrainTags,
        'terrainSplit': effectiveTerrainSplit,
        'notes': notes,
        'flaggedIssues': flaggedIssues,
        'routeTitle': explicitRouteTitle,
        'source': source,
        if (trackedDistanceKm != null) 'trackedDistanceKm': trackedDistanceKm,
        if (preRideOdometerKm != null) 'preRideOdometerKm': preRideOdometerKm,
        'startedAt': startedAt?.toUtc().toIso8601String(),
        'endedAt': endedAt?.toUtc().toIso8601String(),
      };
}
