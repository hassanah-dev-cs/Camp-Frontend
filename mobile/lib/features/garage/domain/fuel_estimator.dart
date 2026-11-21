import 'dart:math' as math;

import '../../maintenance/controllers/post_ride_report_controller.dart';
import '../../maintenance/domain/post_ride_report.dart';
import 'bike_model.dart';

/// Breakdown of estimated fuel usage since fuel was last set on a [Bike].
class FuelEstimateBreakdown {
  const FuelEstimateBreakdown({
    required this.distanceSinceSetKm,
    required this.labelledDistanceKm,
    required this.remainingDistanceKm,
    required this.litersUsed,
    required this.remainingLiters,
    required this.hasUnlabelledRidesSinceSet,
  });

  /// Total distance traveled since fuel was last set (`max(0, currentOdometer - fuelLevelOdometerKm)`).
  final double distanceSinceSetKm;

  /// Distance covered by terrain-labelled rides since fuel was last set (capped at [distanceSinceSetKm]).
  final double labelledDistanceKm;

  /// Remaining distance (`distanceSinceSetKm - labelledDistanceKm`, never below zero) using the single km/L value.
  final double remainingDistanceKm;

  /// Total estimated fuel consumed in liters since fuel was last set.
  final double litersUsed;

  /// Estimated remaining fuel in the tank in liters, clamped to `[0, tankCapacity]`.
  final double? remainingLiters;

  /// True when at least one ride since fuel was last set has no city / highway / offroad label.
  final bool hasUnlabelledRidesSinceSet;
}

/// Pure logic for motorcycle fuel estimation and consumption calculations.
/// IMPORTANT: Contains NO Flutter UI imports.
class FuelEstimator {
  const FuelEstimator._();

  /// Minimum valid fuel efficiency in km/L accepted by UI sanity checks.
  static const double minKmPerLiter = 1.0;

  /// Maximum valid fuel efficiency in km/L accepted by UI sanity checks.
  static const double maxKmPerLiter = 100.0;

  /// Hint shown when there are unlabelled rides since fuel was last set.
  static const String unlabelledRideHint =
      'Label your rides to improve this estimate';

  /// Returns true when [value] is within `[minKmPerLiter, maxKmPerLiter]`.
  static bool isValidKmPerLiter(double? value) =>
      value != null &&
      value.isFinite &&
      value >= minKmPerLiter &&
      value <= maxKmPerLiter;

  /// Returns the rides for [bike] that occurred since fuel was last set.
  static List<PostRideReport> ridesSinceFuelSet(
    Bike bike, {
    List<PostRideReport>? rides,
  }) {
    final currentOdo = bike.preciseOdometerKm ?? bike.odometerKm.toDouble();
    final baseOdo = bike.fuelLevelOdometerKm ?? currentOdo;
    final distanceSinceSet = currentOdo - baseOdo;
    if (distanceSinceSet <= 1e-6) {
      return const <PostRideReport>[];
    }

    final candidates =
        rides ?? PostRideReportController.instance.getReportsForBike(bike.id);
    final matching = <PostRideReport>[];

    for (final r in candidates) {
      if (r.bikeId != bike.id || r.distanceKm <= 0) continue;
      if (r.preRideOdometerKm != null && bike.fuelLevelOdometerKm != null) {
        if (r.preRideOdometerKm! + r.distanceKm <= baseOdo + 1e-6) {
          continue;
        }
      } else if (bike.lastFuelUpdate != null) {
        final lastFuelUtc = bike.lastFuelUpdate!.toUtc();
        final explicitTime = r.updatedAt ?? r.endedAt ?? r.createdAt;
        if (explicitTime != null) {
          if (explicitTime.toUtc().isBefore(lastFuelUtc)) {
            continue;
          }
        } else {
          final rideLocal = r.date.toLocal();
          final fuelLocal = bike.lastFuelUpdate!.toLocal();
          final rideDay =
              DateTime(rideLocal.year, rideLocal.month, rideLocal.day);
          final fuelDay =
              DateTime(fuelLocal.year, fuelLocal.month, fuelLocal.day);
          if (rideDay.isBefore(fuelDay)) {
            continue;
          }
        }
      }
      matching.add(r);
    }
    return matching;
  }

  /// Returns true when at least one ride since fuel was last set on [bike] is unlabelled.
  static bool hasUnlabelledRidesSinceFuelSet(
    Bike? bike, {
    List<PostRideReport>? rides,
  }) {
    if (bike == null) return false;
    return describeEstimate(bike, rides: rides)?.hasUnlabelledRidesSinceSet ??
        false;
  }

  /// Computes the full fuel estimate breakdown for [bike] using terrain-labelled
  /// rides since fuel was last set and the single-number fallback for remaining km.
  static FuelEstimateBreakdown? describeEstimate(
    Bike? bike, {
    List<PostRideReport>? rides,
  }) {
    if (bike == null) return null;
    final currentOdo = bike.preciseOdometerKm ?? bike.odometerKm.toDouble();
    final baseOdo = bike.fuelLevelOdometerKm ?? currentOdo;
    final relevantRides = ridesSinceFuelSet(bike, rides: rides);

    return computeEstimateBreakdown(
      fuelRemainingLiters: bike.fuelRemainingLiters,
      currentOdometer: currentOdo,
      fuelLevelOdometerKm: baseOdo,
      fuelAverageKmPerLiter: bike.fuelAverageKmPerLiter,
      tankCapacity: bike.fuelTankCapacityLiters,
      cityKmPerLiter: bike.effectiveCityKmPerLiter,
      highwayKmPerLiter: bike.effectiveHighwayKmPerLiter,
      offroadKmPerLiter: bike.effectiveOffroadKmPerLiter,
      ridesSinceSet: relevantRides,
    );
  }

  /// Computes the current remaining fuel volume in liters from the bike's
  /// baseline fuel volume, baseline odometer reading, current odometer reading,
  /// and terrain-labelled rides since fuel was last set.
  static double? currentLiters(
    Bike? bike, {
    List<PostRideReport>? rides,
  }) {
    if (bike == null) return null;
    if (bike.fuelRemainingLiters == null) return null;
    return describeEstimate(bike, rides: rides)?.remainingLiters;
  }

  /// Pure mathematical computation of current fuel level and terrain breakdown:
  ///
  /// `litersUsed = sum_rides(rideKm * share_type / kmPerL_type) + remainingKm / singleKmPerL`
  /// where `remainingKm = max(0, (currentOdometer - fuelLevelOdometerKm) - labelledKm)`
  /// and any terrain type without a configured value falls back to [fuelAverageKmPerLiter].
  static FuelEstimateBreakdown computeEstimateBreakdown({
    required double? fuelRemainingLiters,
    required double? currentOdometer,
    required double? fuelLevelOdometerKm,
    required double? fuelAverageKmPerLiter,
    required double? tankCapacity,
    double? cityKmPerLiter,
    double? highwayKmPerLiter,
    double? offroadKmPerLiter,
    List<PostRideReport> ridesSinceSet = const <PostRideReport>[],
  }) {
    final currentOdo = currentOdometer ?? 0.0;
    final baseOdo = fuelLevelOdometerKm ?? currentOdo;
    final distanceSinceSet = math.max(0.0, currentOdo - baseOdo);

    final single =
        (fuelAverageKmPerLiter != null && fuelAverageKmPerLiter > 0)
            ? fuelAverageKmPerLiter
            : null;

    double? rateForType(String type) {
      switch (type) {
        case PostRideReport.terrainCity:
          return (cityKmPerLiter != null && cityKmPerLiter > 0)
              ? cityKmPerLiter
              : single;
        case PostRideReport.terrainHighway:
          return (highwayKmPerLiter != null && highwayKmPerLiter > 0)
              ? highwayKmPerLiter
              : single;
        case PostRideReport.terrainOffroad:
          return (offroadKmPerLiter != null && offroadKmPerLiter > 0)
              ? offroadKmPerLiter
              : single;
        default:
          return single;
      }
    }

    bool hasUnlabelled = false;
    double rawLabelledKm = 0.0;
    double rawLabelledLiters = 0.0;

    if (distanceSinceSet > 0) {
      for (final ride in ridesSinceSet) {
        if (ride.distanceKm <= 0) continue;
        final double effectiveRideKm =
            (ride.preRideOdometerKm != null && ride.preRideOdometerKm! < baseOdo)
                ? math.max(
                    0.0,
                    (ride.preRideOdometerKm! + ride.distanceKm) - baseOdo,
                  )
                : ride.distanceKm;
        if (effectiveRideKm <= 0) continue;

        final split = ride.effectiveTerrainSplit;
        if (split.isEmpty) {
          hasUnlabelled = true;
          continue;
        }

        double rideLabelledKm = 0.0;
        double rideLabelledLiters = 0.0;
        bool allTypesHaveRate = true;
        for (final entry in split.entries) {
          final rate = rateForType(entry.key);
          if (rate == null || rate <= 0) {
            allTypesHaveRate = false;
            break;
          }
          final typeKm = effectiveRideKm * entry.value;
          rideLabelledKm += typeKm;
          rideLabelledLiters += typeKm / rate;
        }

        if (allTypesHaveRate && rideLabelledKm > 0) {
          rawLabelledKm += rideLabelledKm;
          rawLabelledLiters += rideLabelledLiters;
        }
      }
    }

    final double labelledDistanceKm;
    final double labelledLiters;
    if (rawLabelledKm <= distanceSinceSet) {
      labelledDistanceKm = rawLabelledKm;
      labelledLiters = rawLabelledLiters;
    } else {
      // Scale proportionally if logged ride distances exceed the odometer delta
      // so labelledDistanceKm + remainingDistanceKm always equals distanceSinceSet.
      final scale = distanceSinceSet / rawLabelledKm;
      labelledDistanceKm = distanceSinceSet;
      labelledLiters = rawLabelledLiters * scale;
    }

    final remainingDistanceKm =
        math.max(0.0, distanceSinceSet - labelledDistanceKm);
    final remainingLitersUsed =
        (single != null && single > 0) ? (remainingDistanceKm / single) : 0.0;
    final totalLitersUsed = labelledLiters + remainingLitersUsed;

    if (fuelRemainingLiters == null) {
      return FuelEstimateBreakdown(
        distanceSinceSetKm: distanceSinceSet,
        labelledDistanceKm: labelledDistanceKm,
        remainingDistanceKm: remainingDistanceKm,
        litersUsed: totalLitersUsed,
        remainingLiters: null,
        hasUnlabelledRidesSinceSet: hasUnlabelled,
      );
    }

    final maxCap = (tankCapacity != null && tankCapacity > 0)
        ? tankCapacity
        : double.infinity;

    if (distanceSinceSet <= 0 ||
        (single == null && labelledLiters <= 0)) {
      final clampedInitial = fuelRemainingLiters.clamp(0.0, maxCap);
      return FuelEstimateBreakdown(
        distanceSinceSetKm: distanceSinceSet,
        labelledDistanceKm: labelledDistanceKm,
        remainingDistanceKm: remainingDistanceKm,
        litersUsed: 0.0,
        remainingLiters: clampedInitial,
        hasUnlabelledRidesSinceSet: hasUnlabelled,
      );
    }

    final remaining = (fuelRemainingLiters - totalLitersUsed).clamp(0.0, maxCap);
    return FuelEstimateBreakdown(
      distanceSinceSetKm: distanceSinceSet,
      labelledDistanceKm: labelledDistanceKm,
      remainingDistanceKm: remainingDistanceKm,
      litersUsed: totalLitersUsed,
      remainingLiters: remaining,
      hasUnlabelledRidesSinceSet: hasUnlabelled,
    );
  }

  /// Pure mathematical computation of current fuel level.
  static double? computeCurrentLiters({
    required double? fuelRemainingLiters,
    required double? currentOdometer,
    required double? fuelLevelOdometerKm,
    required double? fuelAverageKmPerLiter,
    required double? tankCapacity,
    double? cityKmPerLiter,
    double? highwayKmPerLiter,
    double? offroadKmPerLiter,
    List<PostRideReport> ridesSinceSet = const <PostRideReport>[],
  }) {
    return computeEstimateBreakdown(
      fuelRemainingLiters: fuelRemainingLiters,
      currentOdometer: currentOdometer,
      fuelLevelOdometerKm: fuelLevelOdometerKm,
      fuelAverageKmPerLiter: fuelAverageKmPerLiter,
      cityKmPerLiter: cityKmPerLiter,
      highwayKmPerLiter: highwayKmPerLiter,
      offroadKmPerLiter: offroadKmPerLiter,
      tankCapacity: tankCapacity,
      ridesSinceSet: ridesSinceSet,
    ).remainingLiters;
  }

  /// Applies distance traveled [km] to [currentLiters] given consumption [kmPerLiter].
  /// Returns updated fuel in liters, clamped to never fall below 0.0.
  /// If [currentLiters] is null, returns null.
  /// If [kmPerLiter] is null or <= 0, or [km] <= 0, returns [currentLiters].
  static double? applyDistance(
    double? currentLiters,
    double km,
    double? kmPerLiter,
  ) {
    if (currentLiters == null) return null;
    if (kmPerLiter == null || kmPerLiter <= 0 || km <= 0) return currentLiters;
    final consumed = km / kmPerLiter;
    final remaining = currentLiters - consumed;
    return remaining < 0.0 ? 0.0 : remaining;
  }

  /// Calculates estimated range in km: liters * kmPerLiter.
  /// Returns null when liters is null or kmPerLiter is missing/non-positive.
  static double? rangeKm(double? liters, double? kmPerLiter) {
    if (liters == null || kmPerLiter == null || kmPerLiter <= 0) return null;
    return liters * kmPerLiter;
  }

  /// Calculates fuel percentage (0.0 to 100.0) based on [liters] and [tankCapacityL].
  /// Returns null when liters is null or tankCapacityL is missing/non-positive.
  static double? percent(double? liters, double? tankCapacityL) {
    if (liters == null || tankCapacityL == null || tankCapacityL <= 0) {
      return null;
    }
    return ((liters / tankCapacityL) * 100.0).clamp(0.0, 100.0);
  }

  /// Computes actual fuel consumption efficiency (km/L) between two full refills:
  /// distance tracked between them / liters added.
  /// Returns null if distance or liters added is non-positive.
  static double? computeFullToFullEfficiency(
    double distanceKm,
    double litersAdded,
  ) {
    if (distanceKm <= 0 || litersAdded <= 0) return null;
    return distanceKm / litersAdded;
  }
}
