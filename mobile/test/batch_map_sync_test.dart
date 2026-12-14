import 'dart:convert';

import 'package:camp/app/routes.dart';
import 'package:camp/app/theme/app_colors.dart';
import 'package:camp/core/storage/local_store.dart';
import 'package:camp/features/garage/services/fuel_notification_service.dart';
import 'package:camp/features/garage/services/fuel_tracker_service.dart';
import 'package:camp/features/mechanics/controllers/mechanic_controller.dart';
import 'package:camp/features/mechanics/domain/mechanic_model.dart';
import 'package:camp/features/mechanics/presentation/screens/mechanics_home_screen.dart';
import 'package:camp/features/navigation/controllers/navigation_controller.dart';
import 'package:camp/features/navigation/domain/geocoding_service.dart';
import 'package:camp/features/navigation/domain/location_service.dart';
import 'package:camp/features/navigation/presentation/screens/navigation_map_screen.dart';
import 'package:camp/features/navigation/presentation/widgets/nav_map_view.dart';
import 'package:camp/features/navigation/presentation/widgets/nav_permission_banner.dart';
import 'package:camp/features/navigation/presentation/widgets/topographic_map_canvas.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_geocoding_service.dart';
import 'helpers/fake_location_service.dart';
import 'helpers/fake_routing_service.dart';

class _TestFuelNotificationService extends FuelNotificationService {
  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> showLowFuelAlert({required int rangeKm}) async {}
}

class _TestTileProvider extends TileProvider {
  _TestTileProvider();

  static const String _whiteTile =
      'iVBORw0KGgoAAAANSUhEUgAAAQAAAAEAAQMAAABmvDolAAAAAXNSR0IB2cksfwAAAAlwSFlzAAALEwAACxMBAJqcGAAAAANQTFRF////p8QbyAAAAB9JREFUeJztwQENAAAAwqD3T20ON6AAAAAAAAAAAL4NIQAAAfFnIe4AAAAASUVORK5CYII=';
  static final _whiteTileBytes = base64Decode(_whiteTile);

  @override
  ImageProvider<Object> getImage(TileCoordinates coordinates, TileLayer options) {
    return MemoryImage(_whiteTileBytes);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Widget wrapNoAnim(Widget home, {Map<String, WidgetBuilder>? routes}) {
    return MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: MaterialApp(
        routes: routes ?? const {},
        home: home,
      ),
    );
  }

  Mechanic sampleMechanic({
    String id = 'mech-sync-01',
    String name = 'Khan Motors',
    double? latitude = 31.4820,
    double? longitude = 74.3120,
    String? address = 'Jail Road, Lahore',
  }) {
    return Mechanic(
      id: id,
      name: name,
      distance: '1.8 km away',
      durationOrLocation: address ?? 'Nearby',
      badgeType: BadgeType.verified,
      badgeLabel: 'Verified Shop',
      beaconStatus: 'Active',
      beaconColor: AppColors.statusGreen,
      categoryTitle1: 'SPECIALTIES',
      tags1: const ['Engine', 'Chains'],
      categoryTitle2: 'BIKES',
      tags2: const ['Universal'],
      rating: 4.8,
      reviewCount: 24,
      openStatus: 'OPEN NOW',
      phone: '+92 300 5551234',
      latitude: latitude,
      longitude: longitude,
      address: address,
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    LocalStore.instance = LocalStore(prefs);
    MechanicController.instance.resetForTesting();
    FuelTrackerService.instance.resetForTesting();
  });

  tearDown(() {
    FuelTrackerService.instance.resetForTesting();
    MechanicController.instance.resetForTesting();
  });

  group('Maps Auto-Locate on Open (#83)', () {
    testWidgets('Centres once on first open when permission granted and position known', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeLocation = FakeLocationService(
        initialPosition: PositionData(
          latitude: 31.4800,
          longitude: 74.3100,
          accuracy: 8.0,
          timestamp: DateTime.now(),
        ),
        hasPermission: true,
        serviceEnabled: true,
      );
      final controller = NavigationController(
        locationService: fakeLocation,
        routingService: FakeRoutingService(),
        geocodingService: FakeGeocodingService(),
      );

      await tester.pumpWidget(
        wrapNoAnim(
          NavigationMapScreen(
            controller: controller,
            locationService: fakeLocation,
            tileProvider: _TestTileProvider(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(controller.hasAutoCenteredOnOpen, isTrue);
      expect(controller.sharedCameraCenter.latitude, closeTo(31.4800, 0.0005));
      expect(controller.sharedCameraCenter.longitude, closeTo(74.3100, 0.0005));
      expect(controller.sharedCameraZoom, NavigationController.defaultMapZoom);

      // Simulate user panning elsewhere, then a fresh GPS fix arriving: must NOT recenter.
      controller.updateCameraState(
        const LatLng(31.5900, 74.4100),
        13.0,
        fromUserGesture: true,
      );
      fakeLocation.emitPosition(
        PositionData(
          latitude: 31.4950,
          longitude: 74.3250,
          accuracy: 7.0,
          timestamp: DateTime.now(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(controller.isScreenCentered, isFalse);
      expect(controller.sharedCameraCenter.latitude, closeTo(31.5900, 0.0005));
      expect(controller.sharedCameraCenter.longitude, closeTo(74.4100, 0.0005));
      expect(controller.sharedCameraZoom, closeTo(13.0, 0.01));

      controller.dispose();
      fakeLocation.dispose();
    });

    testWidgets('Does not override an existing user pan when position arrives later', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeLocation = FakeLocationService(
        nullInitialPosition: true,
        hasPermission: true,
        serviceEnabled: true,
      );
      final controller = NavigationController(
        locationService: fakeLocation,
        routingService: FakeRoutingService(),
        geocodingService: FakeGeocodingService(),
      );

      await tester.pumpWidget(
        wrapNoAnim(
          NavigationMapScreen(
            controller: controller,
            locationService: fakeLocation,
            tileProvider: _TestTileProvider(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Rider pans before first GPS fix lands.
      controller.updateCameraState(
        const LatLng(33.7100, 73.0600),
        12.0,
        fromUserGesture: true,
      );
      await tester.pump();

      fakeLocation.emitPosition(
        PositionData(
          latitude: 31.4800,
          longitude: 74.3100,
          accuracy: 8.0,
          timestamp: DateTime.now(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(controller.hasAutoCenteredOnOpen, isFalse);
      expect(controller.isScreenCentered, isFalse);
      expect(controller.sharedCameraCenter.latitude, closeTo(33.7100, 0.0005));
      expect(controller.sharedCameraZoom, closeTo(12.0, 0.01));

      controller.dispose();
      fakeLocation.dispose();
    });

    testWidgets('Does not auto-center during route preview or when destination is set', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeLocation = FakeLocationService(
        initialPosition: PositionData(
          latitude: 31.4800,
          longitude: 74.3100,
          accuracy: 8.0,
          timestamp: DateTime.now(),
        ),
      );
      final controller = NavigationController(
        locationService: fakeLocation,
        routingService: FakeRoutingService(),
        geocodingService: FakeGeocodingService(),
      );

      await tester.pumpWidget(
        wrapNoAnim(
          NavigationMapScreen(
            controller: controller,
            locationService: fakeLocation,
            tileProvider: _TestTileProvider(),
            initialDestination: const PlaceSearchResult(
              name: 'Liberty Market',
              displayName: 'Liberty Market, Lahore',
              location: LatLng(31.5110, 74.3440),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(controller.state, NavigationState.previewing);
      expect(controller.hasAutoCenteredOnOpen, isFalse);

      controller.dispose();
      fakeLocation.dispose();
    });

    testWidgets('Does not auto-center while an active ride is running', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeLocation = FakeLocationService(
        initialPosition: PositionData(
          latitude: 31.4800,
          longitude: 74.3100,
          accuracy: 8.0,
          timestamp: DateTime.now(),
        ),
      );
      FuelTrackerService.instance.setDependenciesForTesting(
        locationService: fakeLocation,
        notificationService: _TestFuelNotificationService(),
      );
      await tester.runAsync(() => FuelTrackerService.instance.startRide());
      expect(FuelTrackerService.instance.isRiding, isTrue);

      final controller = NavigationController(
        locationService: fakeLocation,
        routingService: FakeRoutingService(),
        geocodingService: FakeGeocodingService(),
      );

      await tester.pumpWidget(
        wrapNoAnim(
          NavigationMapScreen(
            controller: controller,
            locationService: fakeLocation,
            tileProvider: _TestTileProvider(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(controller.hasAutoCenteredOnOpen, isFalse);

      await tester.runAsync(() => FuelTrackerService.instance.stopRide());
      controller.dispose();
      fakeLocation.dispose();
    });

    testWidgets('Denied permission leaves camera untouched and hides rider pin', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeLocation = FakeLocationService(
        hasPermission: false,
        serviceEnabled: true,
      );
      final controller = NavigationController(
        locationService: fakeLocation,
        routingService: FakeRoutingService(),
        geocodingService: FakeGeocodingService(),
      );

      await tester.pumpWidget(
        wrapNoAnim(
          NavigationMapScreen(
            controller: controller,
            locationService: fakeLocation,
            tileProvider: _TestTileProvider(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(controller.permissionDenied, isTrue);
      expect(controller.currentPosition, isNull);
      expect(controller.hasAutoCenteredOnOpen, isFalse);
      expect(
        controller.sharedCameraCenter,
        NavigationController.defaultFallbackCenter,
      );
      expect(find.byType(NavPermissionBanner), findsOneWidget);

      controller.dispose();
      fakeLocation.dispose();
    });
  });

  group('Shared Camera State Between Maps and Mechanics (#85)', () {
    testWidgets('Switching between Maps and Mechanics shares center and zoom, mechanic pins stay on Mechanics only', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);

      final mechanic = sampleMechanic();
      MechanicController.instance.addMechanic(mechanic);

      final fakeLocation = FakeLocationService(
        initialPosition: PositionData(
          latitude: 31.4800,
          longitude: 74.3100,
          accuracy: 8.0,
          timestamp: DateTime.now(),
        ),
      );
      final controller = NavigationController(
        locationService: fakeLocation,
        routingService: FakeRoutingService(),
        geocodingService: FakeGeocodingService(),
      );
      await controller.checkLocationPermissionAndStart();

      // 1. Open Mechanics screen and switch to Map View.
      await tester.pumpWidget(
        wrapNoAnim(
          MechanicsHomeScreen(
            navigationController: controller,
            tileProvider: _TestTileProvider(),
          ),
          routes: {
            CampRoutes.navigationMap: (_) => NavigationMapScreen(
                  controller: controller,
                  locationService: fakeLocation,
                  tileProvider: _TestTileProvider(),
                ),
          },
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.text('Map View'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(TopographicMapCanvas), findsOneWidget);
      // Mechanic marker present on Mechanics map, along with real rider pin.
      expect(find.text(mechanic.name), findsOneWidget);
      expect(find.text('MY VEHICLE LOCATION'), findsOneWidget);

      // Update camera on Mechanics side (simulating pan + zoom).
      controller.updateCameraState(
        const LatLng(31.5600, 74.3900),
        13.25,
        fromUserGesture: true,
      );
      await tester.pump();

      // Switch to Maps screen via "Open Full Expedition Route".
      await tester.tap(find.text('Open Full Expedition Route'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(NavMapView), findsOneWidget);
      final navFlutterMap = tester.widget<FlutterMap>(
        find.descendant(
          of: find.byType(NavMapView),
          matching: find.byType(FlutterMap),
        ),
      );
      expect(navFlutterMap.options.initialCenter.latitude, closeTo(31.5600, 0.0005));
      expect(navFlutterMap.options.initialCenter.longitude, closeTo(74.3900, 0.0005));
      expect(navFlutterMap.options.initialZoom, closeTo(13.25, 0.01));
      // Mechanic markers stay on Mechanics map only.
      expect(
        find.descendant(
          of: find.byType(NavMapView),
          matching: find.text(mechanic.name),
        ),
        findsNothing,
      );

      // Pan/zoom inside Maps, then return to Mechanics map.
      controller.updateCameraState(
        const LatLng(31.5050, 74.3350),
        16.25,
        fromUserGesture: true,
      );
      Navigator.of(tester.element(find.byType(NavigationMapScreen))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Remains in Map View and shared camera reflects the Maps view.
      expect(find.byType(TopographicMapCanvas), findsOneWidget);
      expect(controller.sharedCameraCenter.latitude, closeTo(31.5050, 0.0005));
      expect(controller.sharedCameraCenter.longitude, closeTo(74.3350, 0.0005));
      expect(controller.sharedCameraZoom, closeTo(16.25, 0.01));

      controller.dispose();
      fakeLocation.dispose();
    });

    testWidgets('Denied permission hides rider marker on Mechanics map', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeLocation = FakeLocationService(
        hasPermission: false,
        serviceEnabled: true,
      );
      final controller = NavigationController(
        locationService: fakeLocation,
        routingService: FakeRoutingService(),
        geocodingService: FakeGeocodingService(),
      );
      await controller.checkLocationPermissionAndStart();

      await tester.pumpWidget(
        wrapNoAnim(
          MechanicsHomeScreen(
            navigationController: controller,
            tileProvider: _TestTileProvider(),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Map View'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(TopographicMapCanvas), findsOneWidget);
      expect(find.text('MY VEHICLE LOCATION'), findsNothing);

      controller.dispose();
      fakeLocation.dispose();
    });
  });

  group('Mechanics Google Maps Shop URL & Button', () {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('buildGoogleMapsShopUrl uses coordinates when available, else shop name/address', () {
      expect(
        NavigationController.buildGoogleMapsShopUrl(
          latitude: 31.512345,
          longitude: 74.321,
          name: 'Khan Motorcycles',
          address: 'Jail Road, Lahore',
        ),
        'https://www.google.com/maps/search/?api=1&query=31.512345,74.321000',
      );

      expect(
        NavigationController.buildGoogleMapsShopUrl(
          name: 'Khan Motorcycles',
          address: 'Jail Road, Lahore',
        ),
        'https://www.google.com/maps/search/?api=1&query=Khan+Motorcycles%2C+Jail+Road%2C+Lahore',
      );

      expect(
        NavigationController.buildGoogleMapsShopUrl(name: '   ', address: ''),
        isNull,
      );

      expect(
        NavigationController.buildGoogleMapsShopGeoUri(
          latitude: 31.512345,
          longitude: 74.321,
          name: 'Khan Motors',
        ),
        'geo:31.512345,74.321000?q=31.512345,74.321000(Khan%20Motors)',
      );
    });

    testWidgets('Google Maps button launches shop URL and falls back to honest message on failure', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);

      final launchedUrls = <String>[];
      var allowLaunch = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments;
        if (args is Map && args['url'] is String) {
          launchedUrls.add(args['url'] as String);
        } else if (args is String) {
          launchedUrls.add(args);
        }
        if (call.method == 'canLaunch') return allowLaunch;
        return allowLaunch;
      });

      final mechanic = sampleMechanic(
        latitude: 31.512345,
        longitude: 74.321000,
      );
      MechanicController.instance.addMechanic(mechanic);

      await tester.pumpWidget(
        wrapNoAnim(
          MechanicsHomeScreen(tileProvider: _TestTileProvider()),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Map View'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.text('Google Maps'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        launchedUrls.any(
          (u) => u == 'https://www.google.com/maps/search/?api=1&query=31.512345,74.321000',
        ),
        isTrue,
      );

      // Now simulate no external app able to open either https or geo intent.
      launchedUrls.clear();
      allowLaunch = false;
      await tester.tap(find.text('Google Maps'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        launchedUrls,
        containsAllInOrder([
          'https://www.google.com/maps/search/?api=1&query=31.512345,74.321000',
          'geo:31.512345,74.321000?q=31.512345,74.321000(Khan%20Motors)',
        ]),
      );
      expect(find.text('Could not open Google Maps'), findsOneWidget);
    });

    testWidgets('Google Maps button shows honest message when no mechanic shops exist', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        wrapNoAnim(
          MechanicsHomeScreen(tileProvider: _TestTileProvider()),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Map View'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.text('Google Maps'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        find.text('No mechanic shop available to open in Google Maps'),
        findsOneWidget,
      );
    });
  });
}
