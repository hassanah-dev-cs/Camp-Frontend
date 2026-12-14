import 'dart:async';

import 'package:camp/core/data/app_repositories.dart';
import 'package:camp/core/data/bike_repository.dart';
import 'package:camp/core/storage/local_store.dart';
import 'package:camp/features/dashboard/presentation/widgets/active_bike_card_widget.dart';
import 'package:camp/features/garage/controllers/active_bike_controller.dart';
import 'package:camp/features/garage/domain/bike_model.dart';
import 'package:camp/features/garage/services/fuel_notification_service.dart';
import 'package:camp/features/garage/services/fuel_tracker_service.dart';
import 'package:camp/features/garage/services/tracking_diagnostics.dart';
import 'package:camp/features/maintenance/controllers/post_ride_report_controller.dart';
import 'package:camp/features/navigation/controllers/current_place_controller.dart';
import 'package:camp/features/navigation/controllers/navigation_controller.dart';
import 'package:camp/features/navigation/domain/geocoding_service.dart';
import 'package:camp/features/navigation/domain/location_service.dart';
import 'package:camp/features/settings/controllers/settings_controller.dart';
import 'package:camp/features/settings/presentation/screens/settings_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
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

class _ConfigurableNotificationService extends FuelNotificationService {
  _ConfigurableNotificationService({this.grantPermission = true});

  bool grantPermission;
  int requestCount = 0;

  @override
  Future<void> init() async {}

  @override
  Future<bool> requestPermission() async {
    requestCount++;
    return grantPermission;
  }

  @override
  Future<void> showLowFuelAlert({required int rangeKm}) async {}
}

class _ManagedTestLocationService extends GeolocatorLocationService {
  _ManagedTestLocationService({
    required PositionStreamCoordinator coordinator,
  }) : super(coordinator: coordinator);

  int openAppSettingsCalls = 0;

  @override
  Future<bool> isLocationServiceEnabled() async => true;

  @override
  Future<bool> checkPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<PositionData?> getCurrentPosition() async => null;

  @override
  Future<PositionData?> getLastKnownPosition() async => null;

  @override
  Future<bool> openAppSettings() async {
    openAppSettingsCalls++;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BATCH BG-TRACK', () {
    late ActiveBikeController bikeController;
    late PostRideReportController reportController;
    late FuelTrackerService tracker;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      LocalStore.instance.resetForTesting();

      AppRepositories.resetWith(
        bikeRepository: _InMemoryBikeRepository(),
        rideReportRepository: FakeRideReportRepository(),
        inProgressRideRepository: FakeInProgressRideRepository(),
        placeRepository: FakePlaceRepository(),
        lastKnownPlaceRepository: FakeLastKnownPlaceRepository(),
      );

      SettingsController.instance.resetForTesting();
      bikeController = ActiveBikeController.instance;
      bikeController.resetForTesting();

      reportController = PostRideReportController.instance;
      reportController.repository = AppRepositories.instance.rideReportRepository;
      reportController.reset();

      bikeController.addBike(
        const Bike(
          id: 'bike-bg-track',
          make: 'Suzuki',
          modelName: 'DR650',
          modelYear: 2024,
          odometerKm: 2000,
          preciseOdometerKm: 2000.0,
          fuelLevelOdometerKm: 2000.0,
          fuelTankCapacityLiters: 13.0,
          fuelAverageKmPerLiter: 22.0,
          fuelRemainingLiters: 9.0,
        ),
        setActive: true,
      );
      await bikeController.flush();

      TrackingDiagnostics.instance.clear();
      tracker = FuelTrackerService.instance;
      tracker.resetForTesting();
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tracker.resetForTesting();
      SettingsController.instance.resetForTesting();
      TrackingDiagnostics.instance.clear();
    });

    test(
      '1. tracker settings include foreground notification only while a ride is active and drop back to light after finish or discard',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final List<LocationSettings> openedSettings = <LocationSettings>[];
        final List<StreamController<PositionData>> controllers =
            <StreamController<PositionData>>[];
        addTearDown(() async {
          for (final c in controllers) {
            if (!c.isClosed) await c.close();
          }
        });

        final coordinator = PositionStreamCoordinator(
          openUpstream: (settings) {
            openedSettings.add(settings);
            final c = StreamController<PositionData>();
            controllers.add(c);
            return c.stream;
          },
        );
        final managedLocation = _ManagedTestLocationService(
          coordinator: coordinator,
        );

        tracker.setDependenciesForTesting(
          locationService: managedLocation,
          bikeController: bikeController,
          notificationService: _ConfigurableNotificationService(),
          inProgressRideRepository: FakeInProgressRideRepository(),
        );

        // Home / place controller and idle + preview navigation must stay in light mode without notification.
        final placeController = CurrentPlaceController(
          locationService: managedLocation,
          geocodingService: FakeGeocodingService(),
        );
        await placeController.initialize();
        await Future<void>.delayed(Duration.zero);

        expect(coordinator.activeModeLabel, 'light');
        final lightInitial = openedSettings.last as AndroidSettings;
        expect(lightInitial.foregroundNotificationConfig, isNull);

        final nav = NavigationController(
          locationService: managedLocation,
          routingService: FakeRoutingService(),
          bikeController: bikeController,
          currentPlaceController: placeController,
          placeRepository: FakePlaceRepository(),
        );
        await nav.openRoutePreview(const PlaceSearchResult(
          name: 'Babusar Top',
          displayName: 'Babusar Pass',
          location: LatLng(35.14, 74.04),
        ));
        await Future<void>.delayed(Duration.zero);

        expect(coordinator.activeModeLabel, 'light');
        expect(
          (coordinator.activeSettings as AndroidSettings)
              .foregroundNotificationConfig,
          isNull,
        );

        // Starting the ride promotes upstream to 1 s bestForNavigation with the foreground notification.
        final started = await tracker.startRide(routeTitle: 'Babusar Top');
        expect(started, isTrue);
        await Future<void>.delayed(Duration.zero);

        expect(coordinator.activeModeLabel, 'tracking');
        final trackingSettings = openedSettings.last as AndroidSettings;
        expect(trackingSettings.accuracy, LocationAccuracy.bestForNavigation);
        expect(trackingSettings.distanceFilter, 0);
        expect(trackingSettings.intervalDuration, const Duration(seconds: 1));
        final fgConfig = trackingSettings.foregroundNotificationConfig;
        expect(fgConfig, isNotNull);
        expect(fgConfig!.notificationTitle, 'CAMP Ride Tracking');
        expect(fgConfig.notificationText, 'CAMP is tracking this ride');
        expect(fgConfig.notificationChannelName, 'CAMP Ride Tracking');
        expect(fgConfig.notificationIcon.name, 'ic_launcher');
        expect(fgConfig.notificationIcon.defType, 'mipmap');
        expect(fgConfig.enableWakeLock, isTrue);
        expect(fgConfig.setOngoing, isTrue);

        // Finishing the ride drops upstream back to light mode and removes the notification config.
        await tracker.finishRide();
        await Future<void>.delayed(Duration.zero);

        expect(coordinator.activeModeLabel, 'light');
        final afterFinish = openedSettings.last as AndroidSettings;
        expect(afterFinish.foregroundNotificationConfig, isNull);

        // Starting again and discarding also drops back to light mode without notification.
        await tracker.startRide();
        await Future<void>.delayed(Duration.zero);
        expect(
          (openedSettings.last as AndroidSettings).foregroundNotificationConfig,
          isNotNull,
        );

        await tracker.discardSavedRide();
        await Future<void>.delayed(Duration.zero);
        expect(coordinator.activeModeLabel, 'light');
        expect(
          (openedSettings.last as AndroidSettings).foregroundNotificationConfig,
          isNull,
        );

        nav.dispose();
        placeController.dispose();
        await coordinator.reset();
      },
    );

    testWidgets(
      '2. notification permission denied still tracks ride and shows honest warning line',
      (tester) async {
        final fakeLocation = FakeLocationService();
        addTearDown(fakeLocation.dispose);
        final notifService = _ConfigurableNotificationService(
          grantPermission: false,
        );

        tracker.setDependenciesForTesting(
          locationService: fakeLocation,
          bikeController: bikeController,
          notificationService: notifService,
          inProgressRideRepository: FakeInProgressRideRepository(),
        );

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

        // Short explanation is visible before starting a ride.
        expect(
          find.text(FuelTrackerService.notificationPermissionRationale),
          findsOneWidget,
        );

        final started = await tracker.startRide();
        await tester.pump();

        expect(started, isTrue);
        expect(notifService.requestCount, 1);
        expect(tracker.isRiding, isTrue);
        expect(tracker.notificationPermissionGranted, isFalse);
        expect(
          tracker.notificationWarningMessage,
          FuelTrackerService.notificationOffWarning,
        );
        expect(
          find.text(FuelTrackerService.notificationOffWarning),
          findsOneWidget,
        );

        // Emit fixes to verify tracking still accumulates distance when notification permission is denied.
        fakeLocation.emitPosition(PositionData(
          latitude: 34.0000,
          longitude: 73.0000,
          accuracy: 5.0,
          speed: 14.0,
          timestamp: DateTime(2026, 8, 1, 10, 0, 0),
        ));
        await tester.pump();

        fakeLocation.emitPosition(PositionData(
          latitude: 34.0100,
          longitude: 73.0000,
          accuracy: 5.0,
          speed: 14.0,
          timestamp: DateTime(2026, 8, 1, 10, 2, 0),
        ));
        await tester.pump();

        expect(tracker.rideDistanceKm, greaterThan(1.0));
        expect(bikeController.activeBike!.preciseOdometerKm, greaterThan(2001.0));

        await tracker.stopRide();
        await tester.pump();
      },
    );

    test(
      '3. foreground service-start failure logs [STREAM] error and falls back to fgNotif=false without going silent',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final List<LocationSettings> openedSettings = <LocationSettings>[];
        final List<StreamController<PositionData>> controllers =
            <StreamController<PositionData>>[];
        StreamController<PositionData>? activeController;
        addTearDown(() async {
          for (final c in controllers) {
            if (!c.isClosed) await c.close();
          }
        });

        final diagnostics = TrackingDiagnostics.instance;
        final coordinator = PositionStreamCoordinator(
          openUpstream: (settings) {
            openedSettings.add(settings);
            final c = StreamController<PositionData>();
            controllers.add(c);
            activeController = c;
            return c.stream;
          },
          logStreamEvent: ({
            required String action,
            required String owner,
            required String mode,
            required String settingsSummary,
          }) {
            diagnostics.recordStreamEvent(
              action: action,
              owner: owner,
              mode: mode,
              settingsSummary: settingsSummary,
            );
          },
        );

        final managedLocation = _ManagedTestLocationService(
          coordinator: coordinator,
        );
        tracker.setDependenciesForTesting(
          locationService: managedLocation,
          bikeController: bikeController,
          notificationService: _ConfigurableNotificationService(),
          inProgressRideRepository: FakeInProgressRideRepository(),
        );

        await tracker.startRide();
        await Future<void>.delayed(Duration.zero);

        expect(openedSettings.length, 1);
        expect(
          (openedSettings.first as AndroidSettings).foregroundNotificationConfig,
          isNotNull,
        );

        // Simulate Android failing to start the foreground service on the initial stream.
        activeController!.addError(
          StateError('ForegroundServiceStartNotAllowedException'),
        );
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);

        // Coordinator must have logged [STREAM] error and immediately reopened in tracking mode with fgNotif=false.
        expect(openedSettings.length, 2);
        final fallbackSettings = openedSettings.last as AndroidSettings;
        expect(fallbackSettings.accuracy, LocationAccuracy.bestForNavigation);
        expect(fallbackSettings.foregroundNotificationConfig, isNull);

        final log = diagnostics.formatLogAsPlainText(oldestFirst: true);
        expect(
          log,
          contains(
            '[STREAM] error | owner=native | mode=tracking | error=Bad state: ForegroundServiceStartNotAllowedException',
          ),
        );

        // Verify fixes on the fallback stream still accumulate distance on the tracker.
        activeController!.add(PositionData(
          latitude: 33.7000,
          longitude: 73.0500,
          accuracy: 4.0,
          speed: 12.0,
          timestamp: DateTime(2026, 8, 1, 11, 0, 0),
        ));
        activeController!.add(PositionData(
          latitude: 33.7100,
          longitude: 73.0500,
          accuracy: 4.0,
          speed: 12.0,
          timestamp: DateTime(2026, 8, 1, 11, 2, 0),
        ));
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(tracker.rideDistanceKm, greaterThan(1.0));

        await tracker.stopRide();
        await coordinator.reset();
      },
    );

    testWidgets(
      '4. watchdog resets on app resume so "No location updates" clears when the screen unlocks',
      (tester) async {
        final List<StreamController<PositionData>> controllers =
            <StreamController<PositionData>>[];
        addTearDown(() async {
          for (final c in controllers) {
            if (!c.isClosed) await c.close();
          }
        });

        final coordinator = PositionStreamCoordinator(
          watchdogTimeout: const Duration(milliseconds: 40),
          openUpstream: (settings) {
            final c = StreamController<PositionData>();
            controllers.add(c);
            return c.stream;
          },
        );
        final managedLocation = _ManagedTestLocationService(
          coordinator: coordinator,
        );

        tracker.setDependenciesForTesting(
          locationService: managedLocation,
          bikeController: bikeController,
          notificationService: _ConfigurableNotificationService(),
          inProgressRideRepository: FakeInProgressRideRepository(),
        );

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

        await tracker.startRide();
        await tester.pump();

        // Advance past both 40 ms watchdog windows so "No location updates" appears.
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));
        expect(tracker.hasNoLocationUpdates, isTrue);
        expect(find.text('No location updates'), findsOneWidget);

        // Simulate screen unlock (AppLifecycleState.resumed) -> watchdog resets and UI recovers.
        tracker.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await tester.pump();

        expect(coordinator.hasNoLocationUpdates, isFalse);
        expect(tracker.hasNoLocationUpdates, isFalse);
        expect(find.text('No location updates'), findsNothing);
        expect(find.text('0.0 km tracked'), findsOneWidget);

        await tracker.stopRide();
        await coordinator.reset();
        await tester.pump();
      },
    );

    testWidgets(
      '5. SettingsScreen renders Ride tracking tips section and Open app settings button',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 4000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        final coordinator = PositionStreamCoordinator(
          openUpstream: (_) => const Stream<PositionData>.empty(),
        );
        final managedLocation = _ManagedTestLocationService(
          coordinator: coordinator,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SettingsScreen(locationService: managedLocation),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('RIDE TRACKING TIPS'), findsOneWidget);
        expect(find.text('Ride tracking tips'), findsOneWidget);
        expect(
          find.textContaining('Google Location Accuracy on'),
          findsOneWidget,
        );
        expect(find.textContaining('Battery saver off'), findsOneWidget);
        expect(
          find.textContaining('CAMP set to "No restrictions" in battery settings'),
          findsOneWidget,
        );
        expect(find.textContaining('Autostart on for Xiaomi'), findsOneWidget);
        expect(find.textContaining('Precise location on'), findsOneWidget);

        final openBtn = find.byKey(
          const ValueKey('settings_open_app_settings_button'),
        );
        expect(openBtn, findsOneWidget);
        expect(find.text('Open app settings'), findsOneWidget);

        await tester.tap(openBtn);
        await tester.pump();
        expect(managedLocation.openAppSettingsCalls, 1);

        await coordinator.reset();
      },
    );
  });
}

