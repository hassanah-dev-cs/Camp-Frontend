import 'dart:convert';

import 'package:camp/core/data/app_repositories.dart';
import 'package:camp/core/data/bike_repository.dart';
import 'package:camp/core/data/place_repository_local.dart';
import 'package:camp/core/data/ride_report_repository_local.dart';
import 'package:camp/core/storage/local_store.dart';
import 'package:camp/features/garage/controllers/active_bike_controller.dart';
import 'package:camp/features/garage/domain/bike_model.dart';
import 'package:camp/features/garage/services/fuel_notification_service.dart';
import 'package:camp/features/garage/services/fuel_tracker_service.dart';
import 'package:camp/features/maintenance/controllers/post_ride_report_controller.dart';
import 'package:camp/features/maintenance/domain/post_ride_report.dart';
import 'package:camp/features/maintenance/presentation/screens/post_ride_debrief_screen.dart';
import 'package:camp/features/navigation/controllers/current_place_controller.dart';
import 'package:camp/features/navigation/controllers/navigation_controller.dart';
import 'package:camp/features/navigation/domain/geocoding_service.dart';
import 'package:camp/features/navigation/domain/location_service.dart';
import 'package:camp/features/navigation/presentation/widgets/nav_arrived_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_geocoding_service.dart';
import 'helpers/fake_in_progress_ride_repository.dart';
import 'helpers/fake_last_known_place_repository.dart';
import 'helpers/fake_location_service.dart';
import 'helpers/fake_place_repository.dart';
import 'helpers/fake_ride_report_repository.dart';
import 'helpers/fake_routing_service.dart';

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

  group('BATCH RIDE-LOG', () {
    late FakeLocationService fakeLocation;
    late FakeInProgressRideRepository fakeInProgressRepo;
    late ActiveBikeController bikeController;
    late PostRideReportController reportController;
    late FuelTrackerService fuelTracker;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      LocalStore.instance.resetForTesting();

      fakeInProgressRepo = FakeInProgressRideRepository();
      AppRepositories.resetWith(
        bikeRepository: _InMemoryBikeRepository(),
        rideReportRepository: FakeRideReportRepository(),
        inProgressRideRepository: fakeInProgressRepo,
        placeRepository: FakePlaceRepository(),
        lastKnownPlaceRepository: FakeLastKnownPlaceRepository(),
      );

      bikeController = ActiveBikeController.instance;
      bikeController.resetForTesting();

      reportController = PostRideReportController.instance;
      reportController.repository = AppRepositories.instance.rideReportRepository;
      reportController.reset();

      const testBike = Bike(
        id: 'bike-ride-log',
        make: 'Honda',
        modelName: 'CRF300L',
        modelYear: 2025,
        odometerKm: 5000,
        preciseOdometerKm: 5000.0,
        fuelLevelOdometerKm: 5000.0,
        fuelTankCapacityLiters: 7.8,
        fuelAverageKmPerLiter: 25.0,
        fuelRemainingLiters: 6.0,
      );
      bikeController.addBike(testBike, setActive: true);
      await bikeController.flush();

      fakeLocation = FakeLocationService();
      fuelTracker = FuelTrackerService.instance;
      fuelTracker.resetForTesting();
      fuelTracker.setDependenciesForTesting(
        locationService: fakeLocation,
        bikeController: bikeController,
        notificationService: _NoopFuelNotificationService(),
        inProgressRideRepository: fakeInProgressRepo,
      );
    });

    tearDown(() {
      fuelTracker.resetForTesting();
      fakeLocation.dispose();
    });

    test('saved places load old LocalStore entries and persist via PlaceRepository', () async {
      // Seed legacy saved places JSON missing id/createdAt/updatedAt alongside
      // an existing recent place.
      SharedPreferences.setMockInitialValues({
        LocalStore.keySavedPlaces: jsonEncode([
          {
            'name': 'Home Cabin',
            'displayName': 'Margalla Hills, Islamabad',
            'lat': 33.741,
            'lng': 73.061,
            'category': 'saved',
          },
        ]),
        LocalStore.keyRecentPlaces: jsonEncode([
          {
            'id': 'rec-1',
            'name': 'Kiwai',
            'displayName': 'Kaghan Valley',
            'lat': 34.62,
            'lng': 73.45,
          },
        ]),
      });
      LocalStore.instance.resetForTesting();

      final placeRepo = PlaceRepositoryLocal(LocalStore.instance);
      final fakeLastKnown = FakeLastKnownPlaceRepository();

      // Construct CurrentPlaceController before swapping AppRepositories so we
      // also verify dynamic resolution against AppRepositories.instance.
      final currentPlace = CurrentPlaceController(
        locationService: fakeLocation,
        geocodingService: FakeGeocodingService(),
      );

      AppRepositories.resetWith(
        bikeRepository: _InMemoryBikeRepository(),
        rideReportRepository: FakeRideReportRepository(),
        inProgressRideRepository: fakeInProgressRepo,
        placeRepository: placeRepo,
        lastKnownPlaceRepository: fakeLastKnown,
      );

      final nav = NavigationController(
        locationService: fakeLocation,
        routingService: FakeRoutingService(),
        bikeController: bikeController,
        currentPlaceController: currentPlace,
      );

      await nav.loadPlaces();
      expect(nav.savedPlaces.length, 1);
      expect(nav.savedPlaces.first.name, 'Home Cabin');
      expect(nav.savedPlaces.first.effectiveId, isNotEmpty);
      expect(nav.recentPlaces.length, 1);
      expect(nav.recentPlaces.first.name, 'Kiwai');

      // Toggle an additional saved place and confirm recent places remain intact
      // and PlaceRepository persisted both saved places.
      nav.toggleSavedPlace(const PlaceSearchResult(
        name: 'Summit Fuel',
        displayName: 'Naran Road',
        location: LatLng(34.91, 73.65),
        category: 'saved',
      ));
      await pumpEventQueue();

      final persistedSaved = await placeRepo.loadSavedPlaces();
      final persistedRecent = await placeRepo.loadRecentPlaces();
      expect(persistedSaved.map((p) => p.name), containsAll(['Home Cabin', 'Summit Fuel']));
      expect(persistedRecent.map((p) => p.name), ['Kiwai']);

      nav.dispose();
      currentPlace.dispose();
    });

    testWidgets('tracker starts on navigation, not on route preview, and arrival keeps Finish ride / Keep tracking', (tester) async {
      final currentPlace = CurrentPlaceController(
        locationService: fakeLocation,
        geocodingService: FakeGeocodingService(),
      );
      final nav = NavigationController(
        locationService: fakeLocation,
        routingService: FakeRoutingService(),
        bikeController: bikeController,
        currentPlaceController: currentPlace,
        placeRepository: FakePlaceRepository(),
      );

      await nav.openRoutePreview(const PlaceSearchResult(
        name: 'Shogran Meadow',
        displayName: 'Shogran, Kaghan',
        location: LatLng(34.64, 73.46),
      ));
      expect(nav.state, NavigationState.previewing);
      expect(fuelTracker.isRiding, isFalse);

      await nav.startNavigation();
      expect(nav.state, NavigationState.navigating);
      expect(fuelTracker.isRiding, isTrue);
      expect(fuelTracker.routeTitle, 'Shogran Meadow');

      var keepTrackingTapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NavArrivedSheet(
              controller: nav,
              onDone: () {
                keepTrackingTapped = true;
                nav.dismissArrived();
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Finish ride'), findsOneWidget);
      expect(find.text('Keep tracking'), findsOneWidget);

      await tester.tap(find.text('Keep tracking'));
      await tester.pumpAndSettle();

      expect(keepTrackingTapped, isTrue);
      expect(nav.state, NavigationState.idle);
      expect(fuelTracker.isRiding, isTrue);

      await fuelTracker.stopRide();
      nav.dispose();
      currentPlace.dispose();
    });

    testWidgets('tracked debrief counts ride once on confirm and applies only delta (with pre-ride floor) on edit', (tester) async {
      await fuelTracker.startRide(routeTitle: 'Lalazar Loop');

      fakeLocation.emitPosition(PositionData(
        latitude: 34.00000,
        longitude: 73.00000,
        accuracy: 5.0,
        speed: 15.0,
        timestamp: DateTime(2026, 7, 1, 9, 0, 0),
      ));
      await tester.pump();

      // Move north ~5.56 km (0.05 deg lat).
      fakeLocation.emitPosition(PositionData(
        latitude: 34.05000,
        longitude: 73.00000,
        accuracy: 5.0,
        speed: 15.0,
        timestamp: DateTime(2026, 7, 1, 9, 6, 0),
      ));
      await tester.pump();

      final liveOdo = bikeController.activeBike!.preciseOdometerKm!;
      expect(liveOdo, greaterThan(5005.0));

      final trackedReport = await fuelTracker.finishRide();
      expect(trackedReport, isNotNull);
      expect(trackedReport!.source, 'tracked');
      expect(trackedReport.trackedDistanceKm, isNotNull);
      expect(trackedReport.preRideOdometerKm, 5000.0);

      Future<void> openDebriefAndSave(PostRideReport initial, {String? newKm}) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () => Navigator.of(ctx).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PostRideDebriefScreen(
                        initialReport: initial,
                        bikeId: initial.bikeId,
                      ),
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        if (newKm != null) {
          await tester.enterText(find.byType(TextField).first, newKm);
          await tester.pumpAndSettle();
        }

        final saveBtn = find.text('Save Post-Ride Report');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();
      }

      // 1) Confirm without editing -> zero extra km added.
      await openDebriefAndSave(trackedReport);
      expect(bikeController.activeBike!.preciseOdometerKm, closeTo(liveOdo, 1e-6));

      // 2) Edit distance UP (e.g. 5.6 -> 10.0, diff = +4.4) -> only delta added.
      final savedUnedited = reportController.reports.first;
      final expectedUp = liveOdo + (10.0 - savedUnedited.distanceKm);
      await openDebriefAndSave(savedUnedited, newKm: '10');
      expect(bikeController.activeBike!.preciseOdometerKm, closeTo(expectedUp, 1e-6));
      final savedUp = reportController.reports.first;
      expect(savedUp.distanceKm, 10.0);
      expect(savedUp.trackedDistanceKm, savedUnedited.trackedDistanceKm);
      expect(savedUp.preRideOdometerKm, 5000.0);

      // 3) Edit distance DOWN (10.0 -> 2.0, diff = -8.0) -> subtracts 8.0 only.
      final expectedDown = expectedUp - 8.0;
      await openDebriefAndSave(savedUp, newKm: '2');
      expect(bikeController.activeBike!.preciseOdometerKm, closeTo(expectedDown, 1e-6));

      // 4) Edit down beyond pre-ride odometer floor -> clamps at preRideOdometerKm (5000.0).
      final overReported = PostRideReport(
        id: 'rep-tracked-floor',
        bikeId: 'bike-ride-log',
        date: DateTime(2026, 7, 1),
        distanceKm: 12.0,
        terrainTags: const [],
        source: 'tracked',
        trackedDistanceKm: 12.0,
        preRideOdometerKm: 5000.0,
      );
      reportController.addReport(overReported);
      // Currently preciseOdometerKm is around 5001.95; subtracting 11.0 (12 -> 1)
      // must clamp cleanly at 5000.0 rather than dropping to 4990.95.
      await openDebriefAndSave(overReported, newKm: '1');
      expect(bikeController.activeBike!.preciseOdometerKm, 5000.0);
      expect(bikeController.activeBike!.odometerKm, 5000);
    });

    testWidgets('manual debrief adds ride distance once and applies delta on edit', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const PostRideDebriefScreen(bikeId: 'bike-ride-log'),
                  ),
                ),
                child: const Text('Open New'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open New'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, '42');
      await tester.pumpAndSettle();

      final saveBtn = find.text('Save Post-Ride Report');
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(bikeController.activeBike!.preciseOdometerKm, 5042.0);
      final manual = reportController.reports.first;
      expect(manual.source, 'manual');
      expect(manual.trackedDistanceKm, isNull);

      // Editing manual report applies only the difference (+8 km).
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PostRideDebriefScreen(
                      initialReport: manual,
                      bikeId: 'bike-ride-log',
                    ),
                  ),
                ),
                child: const Text('Edit Manual'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Edit Manual'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, '50');
      await tester.pumpAndSettle();

      final saveEditBtn = find.text('Save Post-Ride Report');
      await tester.ensureVisible(saveEditBtn);
      await tester.tap(saveEditBtn);
      await tester.pumpAndSettle();

      expect(bikeController.activeBike!.preciseOdometerKm, 5050.0);
    });

    test('old saved rides without source load as manual', () async {
      SharedPreferences.setMockInitialValues({
        LocalStore.keyPostRideReports: jsonEncode([
          {
            'id': 'legacy-ride-1',
            'bikeId': 'bike-ride-log',
            'date': '2026-05-10T08:00:00.000Z',
            'distanceKm': 37.5,
            'terrainTags': ['Gravel'],
            'notes': 'Legacy ride before source field',
          },
        ]),
      });
      LocalStore.instance.resetForTesting();

      final repo = RideReportRepositoryLocal(LocalStore.instance);
      final loaded = await repo.loadReports();

      expect(loaded.length, 1);
      expect(loaded.first.id, 'legacy-ride-1');
      expect(loaded.first.source, 'manual');
      expect(loaded.first.isManual, isTrue);
      expect(loaded.first.isTracked, isFalse);
      expect(loaded.first.trackedDistanceKm, isNull);
      expect(loaded.first.preRideOdometerKm, isNull);
    });
  });
}
