import 'package:camp/core/data/app_repositories.dart';
import 'package:camp/core/data/bike_repository.dart';
import 'package:camp/core/storage/local_store.dart';
import 'package:camp/features/garage/controllers/active_bike_controller.dart';
import 'package:camp/features/garage/domain/bike_model.dart';
import 'package:camp/features/garage/services/fuel_notification_service.dart';
import 'package:camp/features/garage/services/fuel_tracker_service.dart';
import 'package:camp/features/navigation/controllers/current_place_controller.dart';
import 'package:camp/features/navigation/controllers/navigation_controller.dart';
import 'package:camp/features/navigation/domain/geocoding_service.dart';
import 'package:camp/features/navigation/domain/location_service.dart';
import 'package:camp/features/navigation/presentation/widgets/nav_search_bar.dart';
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

  const homePlace = PlaceSearchResult(
    id: 'saved-home',
    name: 'Home',
    displayName: 'Home, Model Town, Lahore',
    location: LatLng(31.4832, 74.3258),
  );
  const workPlace = PlaceSearchResult(
    id: 'saved-work',
    name: 'Work',
    displayName: 'Work, Gulberg, Lahore',
    location: LatLng(31.5105, 74.3487),
  );
  const originPlace = PlaceSearchResult(
    id: 'origin-custom',
    name: 'Liberty Market',
    displayName: 'Liberty Market, Lahore',
    location: LatLng(31.5112, 74.3418),
  );
  const searchDestination = PlaceSearchResult(
    id: 'search-shogran',
    name: 'Shogran Meadow',
    displayName: 'Shogran Meadow, Kaghan Valley',
    location: LatLng(34.6401, 73.4612),
  );

  group('BATCH NAV-ENTRY', () {
    late FakeLocationService fakeLocation;
    late FakeRoutingService fakeRouting;
    late FakeGeocodingService fakeGeocoding;
    late FakePlaceRepository fakePlaceRepo;
    late ActiveBikeController bikeController;
    late CurrentPlaceController currentPlace;
    late NavigationController nav;
    late FuelTrackerService fuelTracker;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      LocalStore.instance.resetForTesting();

      fakePlaceRepo = FakePlaceRepository();
      await fakePlaceRepo.saveSavedPlaces([homePlace, workPlace]);
      AppRepositories.resetWith(
        bikeRepository: _InMemoryBikeRepository(),
        rideReportRepository: FakeRideReportRepository(),
        inProgressRideRepository: FakeInProgressRideRepository(),
        placeRepository: fakePlaceRepo,
        lastKnownPlaceRepository: FakeLastKnownPlaceRepository(),
      );

      bikeController = ActiveBikeController.instance;
      bikeController.resetForTesting();
      bikeController.addBike(
        const Bike(
          id: 'bike-nav-entry',
          make: 'Honda',
          modelName: 'CD 70',
          modelYear: 2024,
          odometerKm: 1000,
          preciseOdometerKm: 1000.0,
          fuelLevelOdometerKm: 1000.0,
          fuelTankCapacityLiters: 8.5,
          fuelAverageKmPerLiter: 40.0,
          fuelRemainingLiters: 5.0,
        ),
        setActive: true,
      );
      await bikeController.flush();

      fakeLocation = FakeLocationService(
        initialPosition: PositionData(
          latitude: 31.5204,
          longitude: 74.3587,
          accuracy: 5.0,
          speed: 0.0,
          timestamp: DateTime.utc(2026, 11, 19, 10, 0, 0),
        ),
      );
      fakeRouting = FakeRoutingService();
      fakeGeocoding = FakeGeocodingService(
        searchResults: const [searchDestination],
      );

      fuelTracker = FuelTrackerService.instance;
      fuelTracker.resetForTesting();
      fuelTracker.setDependenciesForTesting(
        bikeController: bikeController,
        locationService: fakeLocation,
        notificationService: _NoopFuelNotificationService(),
        inProgressRideRepository: FakeInProgressRideRepository(),
      );

      currentPlace = CurrentPlaceController(
        locationService: fakeLocation,
        geocodingService: fakeGeocoding,
        placeRepository: fakePlaceRepo,
      );
      nav = NavigationController(
        locationService: fakeLocation,
        routingService: fakeRouting,
        geocodingService: fakeGeocoding,
        bikeController: bikeController,
        currentPlaceController: currentPlace,
        placeRepository: fakePlaceRepo,
      );
    });

    tearDown(() {
      fuelTracker.resetForTesting();
      nav.dispose();
      currentPlace.dispose();
      fakeLocation.dispose();
    });

    test('previewRoute succeeds without from using current/last-known location',
        () async {
      final result = await nav.previewRoute(workPlace);

      expect(result.isSuccess, isTrue);
      expect(result.status, RoutePreviewStatus.success);
      expect(result.route, isNotNull);
      expect(result.destination, workPlace);
      expect(nav.state, NavigationState.previewing);
      expect(nav.destination, workPlace);
      expect(nav.customOrigin, isNull);
      expect(fakeRouting.lastWaypoints, isNotNull);
      expect(fakeRouting.lastWaypoints!.first.latitude, closeTo(31.5204, 1e-4));
      expect(fakeRouting.lastWaypoints!.last, workPlace.location);
    });

    test('previewRoute succeeds with explicit from even when GPS is absent',
        () async {
      final noGpsLocation = FakeLocationService(
        serviceEnabled: false,
        hasPermission: false,
        nullInitialPosition: true,
      );
      final noGpsPlace = CurrentPlaceController(
        locationService: noGpsLocation,
        geocodingService: fakeGeocoding,
        placeRepository: fakePlaceRepo,
      );
      final noGpsNav = NavigationController(
        locationService: noGpsLocation,
        routingService: fakeRouting,
        geocodingService: fakeGeocoding,
        bikeController: bikeController,
        currentPlaceController: noGpsPlace,
        placeRepository: fakePlaceRepo,
      );

      final result = await noGpsNav.previewRoute(
        workPlace,
        from: originPlace,
      );

      expect(result.isSuccess, isTrue);
      expect(result.status, RoutePreviewStatus.success);
      expect(noGpsNav.state, NavigationState.previewing);
      expect(noGpsNav.customOrigin, originPlace);
      expect(fakeRouting.lastWaypoints, isNotNull);
      expect(fakeRouting.lastWaypoints!.first, originPlace.location);
      expect(fakeRouting.lastWaypoints!.last, workPlace.location);

      noGpsNav.dispose();
      noGpsPlace.dispose();
      noGpsLocation.dispose();
    });

    test('saved-place name lookup finds case-insensitive match via PlaceRepository',
        () async {
      final result = await nav.previewRouteBySavedPlaceName('home');

      expect(result.isSuccess, isTrue);
      expect(result.status, RoutePreviewStatus.success);
      expect(result.destination?.name, 'Home');
      expect(nav.state, NavigationState.previewing);
      expect(nav.destination?.location, homePlace.location);
    });

    test('saved-place name lookup returns placeNotFound when no match exists',
        () async {
      final result = await nav.previewRouteBySavedPlaceName('Nonexistent');

      expect(result.isSuccess, isFalse);
      expect(result.status, RoutePreviewStatus.placeNotFound);
      expect(nav.state, NavigationState.idle);
      expect(nav.destination, isNull);
    });

    test('saved-place name lookup returns all matches without guessing',
        () async {
      const officeNorth = PlaceSearchResult(
        id: 'office-1',
        name: 'Office North',
        displayName: 'Office North, Lahore',
        location: LatLng(31.55, 74.35),
      );
      const officeSouth = PlaceSearchResult(
        id: 'office-2',
        name: 'Office South',
        displayName: 'Office South, Lahore',
        location: LatLng(31.45, 74.31),
      );
      await fakePlaceRepo.saveSavedPlaces([
        homePlace,
        officeNorth,
        officeSouth,
      ]);

      final result = await nav.previewRouteBySavedPlaceName('office');

      expect(result.isSuccess, isFalse);
      expect(result.status, RoutePreviewStatus.multipleMatches);
      expect(result.matches, hasLength(2));
      expect(
        result.matches.map((p) => p.name),
        containsAll(['Office North', 'Office South']),
      );
      expect(nav.state, NavigationState.idle);
      expect(nav.destination, isNull);
    });

    test(
        'previewRoute without from and with no current or last-known location returns noCurrentLocation and shows Location unavailable state',
        () async {
      final noGpsLocation = FakeLocationService(
        serviceEnabled: false,
        hasPermission: false,
        nullInitialPosition: true,
      );
      final noGpsPlace = CurrentPlaceController(
        locationService: noGpsLocation,
        geocodingService: fakeGeocoding,
        placeRepository: fakePlaceRepo,
      );
      final noGpsNav = NavigationController(
        locationService: noGpsLocation,
        routingService: fakeRouting,
        geocodingService: fakeGeocoding,
        bikeController: bikeController,
        currentPlaceController: noGpsPlace,
        placeRepository: fakePlaceRepo,
      );

      final result = await noGpsNav.previewRoute(workPlace);

      expect(result.isSuccess, isFalse);
      expect(result.status, RoutePreviewStatus.noCurrentLocation);
      expect(noGpsNav.state, NavigationState.previewing);
      expect(noGpsNav.route, isNull);
      expect(noGpsNav.routeError, contains('Location unavailable'));

      noGpsNav.dispose();
      noGpsPlace.dispose();
      noGpsLocation.dispose();
    });

    test('previewRoute returns routeFailed when OSRM routing throws', () async {
      fakeRouting.shouldThrow = true;
      fakeRouting.errorMessage = 'Route needs an internet connection';

      final result = await nav.previewRoute(workPlace);

      expect(result.isSuccess, isFalse);
      expect(result.status, RoutePreviewStatus.routeFailed);
      expect(result.errorMessage, contains('internet connection'));
      expect(nav.route, isNull);
    });

    test(
        'refuses with navigationAlreadyActive when turn-by-turn navigation is active and leaves current route untouched',
        () async {
      final initial = await nav.previewRoute(homePlace);
      expect(initial.isSuccess, isTrue);
      final initialRoute = nav.route;

      await nav.startNavigation();
      expect(nav.state, NavigationState.navigating);

      final refusedDirect = await nav.previewRoute(workPlace);
      expect(
        refusedDirect.status,
        RoutePreviewStatus.navigationAlreadyActive,
      );
      expect(
        refusedDirect.errorMessage,
        'Finish or stop your current navigation first',
      );
      expect(nav.state, NavigationState.navigating);
      expect(nav.destination, homePlace);
      expect(nav.route, same(initialRoute));

      final refusedByName = await nav.previewRouteBySavedPlaceName('work');
      expect(
        refusedByName.status,
        RoutePreviewStatus.navigationAlreadyActive,
      );
      expect(nav.state, NavigationState.navigating);
      expect(nav.destination, homePlace);
      expect(nav.route, same(initialRoute));
    });

    test('preview opens normally during a free ride started from Home',
        () async {
      // Free ride: tracker is active with no route title, navigation is idle.
      final started = await fuelTracker.startRide();
      expect(started, isTrue);
      expect(fuelTracker.isRiding, isTrue);
      expect(fuelTracker.routeTitle, isNull);
      expect(nav.state, NavigationState.idle);

      final direct = await nav.previewRoute(workPlace);
      expect(direct.isSuccess, isTrue);
      expect(direct.status, RoutePreviewStatus.success);
      expect(nav.state, NavigationState.previewing);
      expect(nav.destination, workPlace);

      final byName = await nav.previewRouteBySavedPlaceName('home');
      expect(byName.isSuccess, isTrue);
      expect(byName.status, RoutePreviewStatus.success);
      expect(nav.state, NavigationState.previewing);
      expect(nav.destination, homePlace);
    });

    test(
        'Start during a free ride attaches to the running ride without creating a second ride or resetting distance',
        () async {
      final started = await fuelTracker.startRide();
      expect(started, isTrue);
      final originalStartTime = fuelTracker.rideStartedAt;

      // Accumulate distance on the free ride before opening navigation.
      final t0 = DateTime.utc(2026, 11, 21, 10, 0, 0);
      fakeLocation.emitPosition(PositionData(
        latitude: 31.5204,
        longitude: 74.3587,
        accuracy: 5.0,
        speed: 12.0,
        timestamp: t0,
      ));
      fakeLocation.emitPosition(PositionData(
        latitude: 31.5294, // ~1.0 km north
        longitude: 74.3587,
        accuracy: 5.0,
        speed: 12.0,
        timestamp: t0.add(const Duration(seconds: 80)),
      ));
      await Future<void>.delayed(Duration.zero);
      final distanceBeforeNav = fuelTracker.rideDistanceKm;
      expect(distanceBeforeNav, greaterThan(0.5));
      expect(fuelTracker.routeTitle, isNull);

      final preview = await nav.previewRoute(workPlace);
      expect(preview.isSuccess, isTrue);

      await nav.startNavigation();
      expect(nav.state, NavigationState.navigating);
      expect(fuelTracker.isRiding, isTrue);
      expect(fuelTracker.rideStartedAt, originalStartTime);
      expect(fuelTracker.rideDistanceKm, closeTo(distanceBeforeNav, 1e-6));
      expect(fuelTracker.routeTitle, 'Work');
    });

    test('replaces an already-open preview cleanly', () async {
      final first = await nav.previewRoute(homePlace, from: originPlace);
      expect(first.isSuccess, isTrue);
      nav.addStop(searchDestination);
      expect(nav.stops, hasLength(1));

      final second = await nav.previewRoute(workPlace);
      expect(second.isSuccess, isTrue);
      expect(nav.state, NavigationState.previewing);
      expect(nav.destination, workPlace);
      expect(nav.customOrigin, isNull);
      expect(nav.stops, isEmpty);
    });

    test('previewRoute never starts tracking or active navigation by itself',
        () async {
      final result = await nav.previewRoute(homePlace);

      expect(result.isSuccess, isTrue);
      expect(nav.state, NavigationState.previewing);
      expect(fuelTracker.isRiding, isFalse);

      final byName = await nav.previewRouteBySavedPlaceName('work');
      expect(byName.isSuccess, isTrue);
      expect(nav.state, NavigationState.previewing);
      expect(fuelTracker.isRiding, isFalse);
    });

    testWidgets(
        'tapping a saved place and tapping a search result in NavSearchBar still open route preview',
        (tester) async {
      await nav.initialize();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NavSearchBar(
              controller: nav,
              onOpenProfile: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Focus search bar (empty) -> saved places appear -> tap "Home".
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);

      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();

      expect(nav.state, NavigationState.previewing);
      expect(nav.destination?.name, 'Home');
      expect(fuelTracker.isRiding, isFalse);

      // 2. Cancel preview, submit a search query -> tap search result "Shogran Meadow".
      nav.cancelRoutePreview();
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'Shogran');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(find.text('Shogran Meadow'), findsOneWidget);
      await tester.tap(find.text('Shogran Meadow'));
      await tester.pumpAndSettle();

      expect(nav.state, NavigationState.previewing);
      expect(nav.destination?.name, 'Shogran Meadow');
      expect(fuelTracker.isRiding, isFalse);
    });

    testWidgets(
        'tapping a place during active navigation shows refusal message and never the empty-destinations hint',
        (tester) async {
      await nav.initialize();
      final initial = await nav.previewRoute(homePlace);
      expect(initial.isSuccess, isTrue);
      await nav.startNavigation();
      expect(nav.state, NavigationState.navigating);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NavSearchBar(
              controller: nav,
              onOpenProfile: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      expect(find.text('Work'), findsOneWidget);

      await tester.tap(find.text('Work'));
      await tester.pumpAndSettle();

      expect(nav.state, NavigationState.navigating);
      expect(nav.destination, homePlace);
      expect(
        find.text('Finish or stop your current navigation first'),
        findsOneWidget,
      );
      expect(
        find.text('Search or select a destination to preview route'),
        findsNothing,
      );

      // Cancel active tracker timers before testWidgets checks pending timers.
      await fuelTracker.stopRide();
    });
  });
}
