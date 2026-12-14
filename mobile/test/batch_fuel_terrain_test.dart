import 'dart:convert';

import 'package:camp/core/data/app_repositories.dart';
import 'package:camp/core/data/bike_repository.dart';
import 'package:camp/core/data/bike_repository_local.dart';
import 'package:camp/core/data/ride_report_repository_local.dart';
import 'package:camp/core/storage/local_store.dart';
import 'package:camp/features/dashboard/presentation/widgets/active_bike_card_widget.dart';
import 'package:camp/features/garage/controllers/active_bike_controller.dart';
import 'package:camp/features/garage/domain/bike_model.dart';
import 'package:camp/features/garage/domain/fuel_estimator.dart';
import 'package:camp/features/garage/presentation/screens/bike_profile_screen.dart';
import 'package:camp/features/garage/presentation/widgets/update_fuel_sheet.dart';
import 'package:camp/features/garage/services/fuel_notification_service.dart';
import 'package:camp/features/garage/services/fuel_tracker_service.dart';
import 'package:camp/features/maintenance/controllers/post_ride_report_controller.dart';
import 'package:camp/features/maintenance/domain/post_ride_report.dart';
import 'package:camp/features/maintenance/presentation/screens/post_ride_debrief_screen.dart';
import 'package:camp/features/navigation/domain/location_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_in_progress_ride_repository.dart';
import 'helpers/fake_location_service.dart';
import 'helpers/fake_maintenance_repository.dart';
import 'helpers/fake_ride_report_repository.dart';

class _InMemoryBikeRepository implements BikeRepository {
  List<Bike> _bikes = [];
  String? _activeBikeId;
  bool _firstRun = false;

  @override
  Future<bool> isFirstRun() async => _firstRun;

  @override
  Future<void> markFirstRunCompleted() async => _firstRun = false;

  @override
  Future<List<Bike>> loadBikes() async => List<Bike>.from(_bikes);

  @override
  Future<void> saveBikes(List<Bike> bikes) async =>
      _bikes = List<Bike>.from(bikes);

  @override
  Future<String?> loadActiveBikeId() async => _activeBikeId;

  @override
  Future<void> saveActiveBikeId(String? id) async => _activeBikeId = id;

  @override
  Future<void> deleteBike(String id) async =>
      _bikes.removeWhere((b) => b.id == id);

  @override
  Future<void> clear() async {
    _bikes = [];
    _activeBikeId = null;
  }

  @override
  Future<void> flush() async {}
}

class _NoopFuelNotificationService extends FuelNotificationService {
  @override
  Future<void> init() async {}

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> showLowFuelAlert({required int rangeKm}) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BATCH FUEL-TERRAIN & BATCH FUEL-TERRAIN-FIX', () {
    late ActiveBikeController bikeController;
    late PostRideReportController reportController;
    late FuelTrackerService fuelTracker;
    late FakeLocationService fakeLocation;

    const baseBike = Bike(
      id: 'bike-fuel-terrain',
      make: 'Honda',
      modelName: 'CB500X',
      modelYear: 2024,
      odometerKm: 1000,
      preciseOdometerKm: 1000.0,
      fuelLevelOdometerKm: 1000.0,
      fuelTankCapacityLiters: 17.5,
      fuelAverageKmPerLiter: 40.0,
      fuelRemainingLiters: 10.0,
    );

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      LocalStore.instance.resetForTesting();

      final inProgressRepo = FakeInProgressRideRepository();
      AppRepositories.resetWith(
        bikeRepository: _InMemoryBikeRepository(),
        rideReportRepository: FakeRideReportRepository(),
        inProgressRideRepository: inProgressRepo,
        maintenanceRepository: FakeMaintenanceRepository(),
      );

      bikeController = ActiveBikeController.instance;
      bikeController.resetForTesting();

      reportController = PostRideReportController.instance;
      reportController.repository = AppRepositories.instance.rideReportRepository;
      reportController.reset();

      bikeController.addBike(baseBike, setActive: true);
      await bikeController.flush();

      fakeLocation = FakeLocationService();
      fuelTracker = FuelTrackerService.instance;
      fuelTracker.resetForTesting();
      fuelTracker.setDependenciesForTesting(
        locationService: fakeLocation,
        bikeController: bikeController,
        notificationService: _NoopFuelNotificationService(),
        inProgressRideRepository: inProgressRepo,
      );
    });

    tearDown(() {
      fuelTracker.resetForTesting();
      fakeLocation.dispose();
    });

    test('1. with no type values set, estimate equals today single-number formula', () {
      final bike = baseBike.copyWith(
        odometerKm: 1080,
        preciseOdometerKm: 1080.0,
      );
      expect(bike.effectiveCityKmPerLiter, 40.0);
      expect(bike.effectiveHighwayKmPerLiter, 40.0);
      expect(bike.effectiveOffroadKmPerLiter, 40.0);

      final rides = [
        PostRideReport(
          id: 'r-city',
          bikeId: bike.id,
          date: DateTime(2026, 8, 1),
          distanceKm: 30.0,
          terrainTags: const ['City'],
        ),
        PostRideReport(
          id: 'r-offroad',
          bikeId: bike.id,
          date: DateTime(2026, 8, 1),
          distanceKm: 20.0,
          terrainTags: const ['Off-road'],
        ),
      ];

      // 80 km at 40 km/L = 2.0 L used -> 8.0 L remaining.
      final estimated = FuelEstimator.currentLiters(bike, rides: rides);
      expect(estimated, closeTo(8.0, 1e-9));
    });

    testWidgets('2. labelled ride (single choice and split) changes estimate by formula across card, sheet and range ("Approx. X km range")', (tester) async {
      final bike = baseBike.copyWith(
        odometerKm: 1100,
        preciseOdometerKm: 1100.0,
        cityKmPerLiter: 25.0,
        highwayKmPerLiter: 50.0,
        offroadKmPerLiter: 20.0,
      );
      bikeController.updateBike(bike);

      // Ride 1: 50 km 100% City -> 50 / 25 = 2.0 L
      reportController.addReport(
        PostRideReport(
          id: 'r-1',
          bikeId: bike.id,
          date: DateTime(2026, 8, 2),
          distanceKm: 50.0,
          terrainTags: const ['City'],
        ),
      );
      // Ride 2: 20 km split 50% Highway (10 / 50 = 0.2 L) + 50% Off-road (10 / 20 = 0.5 L) -> 0.7 L
      reportController.addReport(
        PostRideReport(
          id: 'r-2',
          bikeId: bike.id,
          date: DateTime(2026, 8, 2),
          distanceKm: 20.0,
          terrainTags: const ['Highway', 'Off-road'],
        ),
      );
      // Remaining km: 100 - 70 = 30 km at single 40 km/L -> 30 / 40 = 0.75 L
      // Total used = 2.0 + 0.7 + 0.75 = 3.45 L -> remaining = 10.0 - 3.45 = 6.55 L
      final breakdown = FuelEstimator.describeEstimate(bike)!;
      expect(breakdown.labelledDistanceKm, closeTo(70.0, 1e-9));
      expect(breakdown.remainingDistanceKm, closeTo(30.0, 1e-9));
      expect(breakdown.litersUsed, closeTo(3.45, 1e-9));
      expect(breakdown.remainingLiters, closeTo(6.55, 1e-9));
      expect(breakdown.hasUnlabelledRidesSinceSet, isFalse);

      final expectedRange = FuelEstimator.rangeKm(breakdown.remainingLiters, 40.0)!;
      expect(expectedRange, closeTo(262.0, 1e-9));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  const ActiveBikeCardWidget(),
                  UpdateFuelSheet(bike: bikeController.activeBike!),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // ActiveBikeCardWidget and UpdateFuelSheet use "Approx. X km range".
      expect(
        find.textContaining(
          '${breakdown.remainingLiters!.toStringAsFixed(1)} / 18 L  •  Approx. 262 km range',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Approx. 260 km range'), findsOneWidget);
      expect(find.text(FuelEstimator.unlabelledRideHint), findsNothing);
    });

    testWidgets('3. unlabelled ride uses single number and shows grey hint only when unlabelled rides exist since fuel set', (tester) async {
      final bike = baseBike.copyWith(
        odometerKm: 1040,
        preciseOdometerKm: 1040.0,
        cityKmPerLiter: 20.0,
      );
      bikeController.updateBike(bike);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ActiveBikeCardWidget(),
            ),
          ),
        ),
      );
      await tester.pump();

      // No rides logged yet -> no hint shown.
      expect(find.text(FuelEstimator.unlabelledRideHint), findsNothing);

      // Log an unlabelled 40 km ride -> uses single 40 km/L (1.0 L used -> 9.0 L left) and shows hint.
      reportController.addReport(
        PostRideReport(
          id: 'r-unlabelled',
          bikeId: bike.id,
          date: DateTime(2026, 8, 3),
          distanceKm: 40.0,
          terrainTags: const [],
        ),
      );
      await tester.pump();

      expect(FuelEstimator.currentLiters(bike), closeTo(9.0, 1e-9));
      expect(FuelEstimator.hasUnlabelledRidesSinceFuelSet(bike), isTrue);
      expect(find.text(FuelEstimator.unlabelledRideHint), findsOneWidget);
    });

    test('4. labelled km plus remainder always equals odometer now minus odometer at last set', () {
      for (final odoNow in <double>[1000.0, 1025.0, 1060.0, 1150.0]) {
        final bike = baseBike.copyWith(
          odometerKm: odoNow.round(),
          preciseOdometerKm: odoNow,
          cityKmPerLiter: 25.0,
          offroadKmPerLiter: 18.0,
        );
        final rides = [
          PostRideReport(
            id: 'r-a',
            bikeId: bike.id,
            date: DateTime(2026, 8, 4),
            distanceKm: 40.0,
            terrainTags: const ['City'],
          ),
          PostRideReport(
            id: 'r-b',
            bikeId: bike.id,
            date: DateTime(2026, 8, 4),
            distanceKm: 35.0,
            terrainTags: const ['Off-road'],
          ),
          PostRideReport(
            id: 'r-c',
            bikeId: bike.id,
            date: DateTime(2026, 8, 4),
            distanceKm: 20.0,
            terrainTags: const [],
          ),
        ];

        final breakdown = FuelEstimator.describeEstimate(bike, rides: rides)!;
        final expectedDelta = odoNow - 1000.0;
        expect(breakdown.remainingDistanceKm, greaterThanOrEqualTo(0.0));
        expect(
          breakdown.labelledDistanceKm + breakdown.remainingDistanceKm,
          closeTo(expectedDelta, 1e-9),
        );
      }
    });

    testWidgets('5. editing a debrief label recalculates the fuel estimate and clears the unlabelled hint', (tester) async {
      final bike = baseBike.copyWith(
        odometerKm: 1040,
        preciseOdometerKm: 1040.0,
        cityKmPerLiter: 25.0,
        offroadKmPerLiter: 20.0,
      );
      bikeController.updateBike(bike);

      final unlabelled = PostRideReport(
        id: 'rep-edit-terrain',
        bikeId: bike.id,
        date: DateTime(2026, 8, 5),
        distanceKm: 40.0,
        terrainTags: const [],
        source: 'tracked',
        trackedDistanceKm: 40.0,
        preRideOdometerKm: 1000.0,
      );
      reportController.addReport(unlabelled);

      // Initially unlabelled: 40 km / 40 km/L = 1.0 L used -> 9.0 L remaining.
      expect(FuelEstimator.currentLiters(bikeController.activeBike), closeTo(9.0, 1e-9));
      expect(FuelEstimator.hasUnlabelledRidesSinceFuelSet(bikeController.activeBike), isTrue);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PostRideDebriefScreen(
                      initialReport: unlabelled,
                      bikeId: bike.id,
                    ),
                  ),
                ),
                child: const Text('Open Debrief'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open Debrief'));
      await tester.pumpAndSettle();

      // Select 'Off-road' chip (20 km/L -> 40 / 20 = 2.0 L used -> 8.0 L remaining).
      await tester.tap(find.text('Off-road'));
      await tester.pumpAndSettle();

      final saveBtn = find.text('Save Post-Ride Report');
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(FuelEstimator.currentLiters(bikeController.activeBike), closeTo(8.0, 1e-9));
      expect(FuelEstimator.hasUnlabelledRidesSinceFuelSet(bikeController.activeBike), isFalse);
    });

    test('6. discarding a tracked ride keeps odometer and fuel estimate consistent', () async {
      bikeController.updateBike(
        baseBike.copyWith(offroadKmPerLiter: 20.0),
      );

      await fuelTracker.startRide(routeTitle: 'Trail Test');
      fakeLocation.emitPosition(PositionData(
        latitude: 34.00000,
        longitude: 73.00000,
        accuracy: 5.0,
        speed: 15.0,
        timestamp: DateTime(2026, 8, 6, 9, 0, 0),
      ));
      await pumpEventQueue();

      fakeLocation.emitPosition(PositionData(
        latitude: 34.05000,
        longitude: 73.00000,
        accuracy: 5.0,
        speed: 15.0,
        timestamp: DateTime(2026, 8, 6, 9, 5, 0),
      ));
      await pumpEventQueue();

      final report = await fuelTracker.finishRide();
      expect(report, isNotNull);

      // Label the finished ride as Off-road, then discard it.
      final labelled = report!.copyWith(terrainTags: const ['Off-road']);
      reportController.updateReport(labelled);
      expect(
        FuelEstimator.currentLiters(bikeController.activeBike),
        lessThan(10.0),
      );

      await fuelTracker.discardFinishedRideReport(labelled);

      expect(reportController.reports, isEmpty);
      expect(bikeController.activeBike!.preciseOdometerKm, 1000.0);
      expect(FuelEstimator.currentLiters(bikeController.activeBike), closeTo(10.0, 1e-9));
    });

    test('7. old persisted rides without terrain tags load as unlabelled', () async {
      SharedPreferences.setMockInitialValues({
        LocalStore.keyPostRideReports: jsonEncode([
          {
            'id': 'old-ride-unlabelled',
            'bikeId': baseBike.id,
            'date': '2026-04-10T10:00:00.000Z',
            'distanceKm': 40.0,
            'terrainTags': <String>[],
          },
        ]),
      });
      LocalStore.instance.resetForTesting();

      final repo = RideReportRepositoryLocal(LocalStore.instance);
      final loaded = await repo.loadReports();
      expect(loaded.length, 1);
      expect(loaded.first.isTerrainLabelled, isFalse);
      expect(loaded.first.effectiveTerrainSplit, isEmpty);

      final bike = baseBike.copyWith(
        odometerKm: 1040,
        preciseOdometerKm: 1040.0,
        cityKmPerLiter: 20.0,
      );
      // Because the old ride is unlabelled, it uses the single 40 km/L value (9.0 L remaining), not 20 km/L.
      expect(FuelEstimator.currentLiters(bike, rides: loaded), closeTo(9.0, 1e-9));
    });

    testWidgets('8. Active Rig: clear and retype in a field; a half-typed digit is not saved while typing; Reset to single value works', (tester) async {
      tester.view.physicalSize = const Size(1080, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MaterialApp(
          home: BikeProfileScreen(bike: bikeController.activeBike),
        ),
      );
      await tester.pumpAndSettle();

      final cityField = find.byKey(const ValueKey('active_rig_city_kmpl_field'));
      final highwayField =
          find.byKey(const ValueKey('active_rig_highway_kmpl_field'));
      final offroadField =
          find.byKey(const ValueKey('active_rig_offroad_kmpl_field'));

      // Focus City field, backspace "40" to "4", then clear to "", then retype "32.5".
      await tester.tap(cityField);
      await tester.pump();

      await tester.enterText(cityField, '4');
      await tester.pump();
      // Half-typed digit "4" must NOT be saved to the bike while the user is still typing!
      expect(bikeController.activeBike!.cityKmPerLiter, isNull);
      expect(tester.widget<TextField>(cityField).controller!.text, '4');

      // Clear completely to "" while typing -> stays empty and is NOT overwritten with "4" or "40"!
      await tester.enterText(cityField, '');
      await tester.pump();
      expect(tester.widget<TextField>(cityField).controller!.text, '');
      expect(bikeController.activeBike!.cityKmPerLiter, isNull);
      // No red error while empty and focused.
      expect(find.text('Enter one number, e.g. 38'), findsNothing);
      expect(find.text('Use 1 to 100 km/L'), findsNothing);

      // Retype "32.5" and submit.
      await tester.enterText(cityField, '32.5');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(bikeController.activeBike!.cityKmPerLiter, 32.5);

      // Focus Highway, type "45" and unfocus by tapping Off-road.
      await tester.tap(highwayField);
      await tester.pump();
      await tester.enterText(highwayField, '45');
      await tester.tap(offroadField);
      await tester.pump();
      expect(bikeController.activeBike!.highwayKmPerLiter, 45.0);

      // Type "25" in Off-road and submit.
      await tester.enterText(offroadField, '25');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(bikeController.activeBike!.offroadKmPerLiter, 25.0);

      // Tap "Reset to single value" -> clears overrides back to single 40 km/L.
      await tester.tap(find.byKey(const ValueKey('reset_terrain_kmpl_button')));
      await tester.pump();

      expect(bikeController.activeBike!.cityKmPerLiter, isNull);
      expect(bikeController.activeBike!.highwayKmPerLiter, isNull);
      expect(bikeController.activeBike!.offroadKmPerLiter, isNull);
      expect(tester.widget<TextField>(cityField).controller!.text, '40');
      expect(tester.widget<TextField>(highwayField).controller!.text, '40');
      expect(tester.widget<TextField>(offroadField).controller!.text, '40');
    });

    testWidgets('9. Active Rig: error wording and timing ("Single number, e.g. 38", "Enter one number, e.g. 38", "Use 1 to 100 km/L")', (tester) async {
      tester.view.physicalSize = const Size(1080, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MaterialApp(
          home: BikeProfileScreen(bike: bikeController.activeBike),
        ),
      );
      await tester.pumpAndSettle();

      final cityField = find.byKey(const ValueKey('active_rig_city_kmpl_field'));

      // 1) Grey helper text is shown while there is no error.
      expect(find.text('Single number, e.g. 38'), findsOneWidget);
      expect(find.text('Enter one number, e.g. 38'), findsNothing);
      expect(find.text('Use 1 to 100 km/L'), findsNothing);

      // 2) Typing "40-45" shows NO error while typing, then shows "Enter one number, e.g. 38" on submit and keeps "40-45".
      await tester.tap(cityField);
      await tester.pump();
      await tester.enterText(cityField, '40-45');
      await tester.pump();
      expect(find.text('Enter one number, e.g. 38'), findsNothing);

      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(find.text('Enter one number, e.g. 38'), findsOneWidget);
      expect(find.text('Single number, e.g. 38'), findsNothing);
      expect(tester.widget<TextField>(cityField).controller!.text, '40-45');
      expect(bikeController.activeBike!.cityKmPerLiter, isNull);

      // 3) Empty on submit also shows "Enter one number, e.g. 38".
      await tester.enterText(cityField, '');
      await tester.pump();
      // Typing clears the red error immediately while focused.
      expect(find.text('Enter one number, e.g. 38'), findsNothing);
      expect(find.text('Single number, e.g. 38'), findsOneWidget);

      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(find.text('Enter one number, e.g. 38'), findsOneWidget);
      expect(bikeController.activeBike!.cityKmPerLiter, isNull);

      // 4) Out-of-range numbers (0 or 150) show "Use 1 to 100 km/L" on submit/blur and keep typed text.
      await tester.enterText(cityField, '0');
      await tester.pump();
      expect(find.text('Use 1 to 100 km/L'), findsNothing);

      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(find.text('Use 1 to 100 km/L'), findsOneWidget);
      expect(tester.widget<TextField>(cityField).controller!.text, '0');
      expect(bikeController.activeBike!.cityKmPerLiter, isNull);

      await tester.enterText(cityField, '150');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(find.text('Use 1 to 100 km/L'), findsOneWidget);
      expect(tester.widget<TextField>(cityField).controller!.text, '150');
      expect(bikeController.activeBike!.cityKmPerLiter, isNull);
    });

    test('10. City=30 / Highway=45 / Off-road=25 persist after BikeRepositoryLocal reload and give three different fuel estimates', () async {
      await LocalStore.instance.markFirstRunCompleted();
      final localBikeRepo = BikeRepositoryLocal(LocalStore.instance);
      bikeController.repository = localBikeRepo;

      final configuredBike = baseBike.copyWith(
        odometerKm: 1090,
        preciseOdometerKm: 1090.0,
        cityKmPerLiter: 30.0,
        highwayKmPerLiter: 45.0,
        offroadKmPerLiter: 25.0,
      );
      bikeController.updateBike(configuredBike);
      await bikeController.save(localBikeRepo);
      await bikeController.flush();

      // Simulate app restart by resetting in-memory state and reloading from BikeRepositoryLocal.
      bikeController.resetForTesting();
      await bikeController.load(localBikeRepo);

      final reloaded = bikeController.activeBike!;
      expect(reloaded.cityKmPerLiter, 30.0);
      expect(reloaded.highwayKmPerLiter, 45.0);
      expect(reloaded.offroadKmPerLiter, 25.0);

      // Compare three 90 km rides labelled City (30 km/L -> 3.0 L used -> 7.0 L left),
      // Highway (45 km/L -> 2.0 L used -> 8.0 L left), and Off-road (25 km/L -> 3.6 L used -> 6.4 L left).
      final cityRide = [
        PostRideReport(
          id: 'ride-city-90',
          bikeId: reloaded.id,
          date: DateTime(2026, 8, 10),
          distanceKm: 90.0,
          terrainTags: const ['City'],
        ),
      ];
      final highwayRide = [
        PostRideReport(
          id: 'ride-hwy-90',
          bikeId: reloaded.id,
          date: DateTime(2026, 8, 10),
          distanceKm: 90.0,
          terrainTags: const ['Highway'],
        ),
      ];
      final offroadRide = [
        PostRideReport(
          id: 'ride-offroad-90',
          bikeId: reloaded.id,
          date: DateTime(2026, 8, 10),
          distanceKm: 90.0,
          terrainTags: const ['Off-road'],
        ),
      ];

      final estCity = FuelEstimator.currentLiters(reloaded, rides: cityRide)!;
      final estHighway =
          FuelEstimator.currentLiters(reloaded, rides: highwayRide)!;
      final estOffroad =
          FuelEstimator.currentLiters(reloaded, rides: offroadRide)!;

      expect(estCity, closeTo(7.0, 1e-9));
      expect(estHighway, closeTo(8.0, 1e-9));
      expect(estOffroad, closeTo(6.4, 1e-9));
      expect(estCity, isNot(equals(estHighway)));
      expect(estCity, isNot(equals(estOffroad)));
      expect(estHighway, isNot(equals(estOffroad)));
    });
  });
}
