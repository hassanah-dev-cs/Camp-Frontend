import 'package:camp/core/data/app_repositories.dart';
import 'package:camp/core/storage/local_store.dart';
import 'package:camp/core/sync/cloud_sync_service.dart';
import 'package:camp/core/sync/cloud_sync_store.dart';
import 'package:camp/features/auth/controllers/auth_controller.dart';
import 'package:camp/features/dashboard/controllers/profile_controller.dart';
import 'package:camp/features/garage/controllers/active_bike_controller.dart';
import 'package:camp/features/garage/domain/bike_model.dart';
import 'package:camp/features/garage/services/fuel_notification_service.dart';
import 'package:camp/features/garage/services/fuel_tracker_service.dart';
import 'package:camp/features/maintenance/controllers/maintenance_controller.dart';
import 'package:camp/features/maintenance/controllers/post_ride_report_controller.dart';
import 'package:camp/features/maintenance/controllers/service_visit_controller.dart';
import 'package:camp/features/maintenance/controllers/trip_budget_controller.dart';
import 'package:camp/features/maintenance/domain/maintenance_item_model.dart';
import 'package:camp/features/maintenance/domain/post_ride_report.dart';
import 'package:camp/features/maintenance/domain/service_schedule_item.dart';
import 'package:camp/features/maintenance/domain/service_visit_model.dart';
import 'package:camp/features/maintenance/domain/trip_budget_model.dart';
import 'package:camp/features/mechanics/controllers/mechanic_controller.dart';
import 'package:camp/features/mechanics/domain/mechanic_model.dart';
import 'package:camp/features/navigation/domain/geocoding_service.dart';
import 'package:camp/features/navigation/domain/location_service.dart';
import 'package:camp/features/settings/controllers/settings_controller.dart';
import 'package:camp/features/settings/presentation/screens/settings_screen.dart';
import 'package:camp/features/voice_copilot/controllers/voice_chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_auth_service.dart';
import 'helpers/fake_cloud_sync_store.dart';
import 'helpers/fake_location_service.dart';

class _NoOpFuelNotificationService extends FuelNotificationService {
  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> showLowFuelAlert({required int rangeKm}) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeAuthService fakeAuth;
  late FakeCloudSyncStore fakeCloud;
  late FakeLocationService fakeLocation;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    LocalStore.instance.resetForTesting(prefs);
    AppRepositories.resetToDefault();

    fakeAuth = FakeAuthService();
    fakeCloud = FakeCloudSyncStore();
    fakeLocation = FakeLocationService();

    await CloudSyncService.instance.resetForTesting();
    CloudSyncService.instance.configureForTesting(
      store: fakeCloud,
      debounceDuration: const Duration(milliseconds: 20),
      retryDuration: const Duration(milliseconds: 50),
    );

    AuthController.instance = AuthController(authService: fakeAuth);
    ActiveBikeController.instance.resetForTesting();
    PostRideReportController.instance.reset();
    TripBudgetController.instance.resetForTesting();
    ProfileController.instance.resetForTesting();
    SettingsController.instance.resetForTesting();
    MechanicController.instance.resetForTesting();
    MaintenanceController.instance.resetForTesting();
    ServiceVisitController.instance.reset();
    VoiceChatController.instance.reset();

    FuelTrackerService.instance.resetForTesting();
    FuelTrackerService.instance.setDependenciesForTesting(
      locationService: fakeLocation,
      bikeController: ActiveBikeController.instance,
      notificationService: _NoOpFuelNotificationService(),
    );
  });

  tearDown(() async {
    FuelTrackerService.instance.resetForTesting();
    await AuthController.instance.signOut();
    await CloudSyncService.instance.resetForTesting();
    AppRepositories.resetToDefault();
  });

  group('BATCH FIREBASE-2A — Core Firestore Sync Tests', () {
    test(
      '1. Push only changed items, strip photo paths, and store dates as timestamps',
      () async {
        await AuthController.instance.signUp(
          fullName: 'Tariq Mahmood',
          email: 'tariq@camp.pk',
          phone: '+923001112233',
          password: 'Password123!',
        );
        final uid = AuthController.instance.currentUser!.id;

        final t0 = DateTime.utc(2026, 10, 1, 10, 0);
        final bike1 = Bike(
          id: 'bike-1',
          make: 'Honda',
          modelName: 'CB150F',
          modelYear: 2024,
          odometerKm: 1500,
          imagePath: '/data/user/0/com.camp.fyp/app_flutter/bike1.jpg',
          createdAt: t0,
          updatedAt: t0,
        );
        final bike2 = Bike(
          id: 'bike-2',
          make: 'Yamaha',
          modelName: 'YBR125G',
          modelYear: 2023,
          odometerKm: 4200,
          imagePath: '/data/user/0/com.camp.fyp/app_flutter/bike2.jpg',
          createdAt: t0,
          updatedAt: t0,
        );

        await AppRepositories.instance.bikeRepository.saveBikes([bike1, bike2]);
        await CloudSyncService.instance.flushPendingPush();

        // Both bikes pushed; imagePath stripped; createdAt & updatedAt stored as DateTime timestamps
        final cloudBike1 = fakeCloud.getDocument(
          uid,
          CloudSyncCollections.bikes,
          'bike-1',
        );
        final cloudBike2 = fakeCloud.getDocument(
          uid,
          CloudSyncCollections.bikes,
          'bike-2',
        );
        expect(cloudBike1, isNotNull);
        expect(cloudBike2, isNotNull);
        expect(cloudBike1!.containsKey('imagePath'), isFalse);
        expect(cloudBike2!.containsKey('imagePath'), isFalse);
        expect(cloudBike1['createdAt'], isA<DateTime>());
        expect(cloudBike1['updatedAt'], isA<DateTime>());

        // Clear batch history, then edit ONLY bike-1's odometer
        fakeCloud.committedBatches.clear();
        final bike1Edited = bike1.copyWith(odometerKm: 1650);
        await AppRepositories.instance.bikeRepository.saveBikes([
          bike1Edited,
          bike2,
        ]);
        await CloudSyncService.instance.flushPendingPush();

        expect(fakeCloud.committedBatches.length, 1);
        final ops = fakeCloud.committedBatches.single.operations;
        // Only bike-1 was modified; bike-2 must NOT be re-pushed
        expect(ops.length, 1);
        expect(ops.single.collection, CloudSyncCollections.bikes);
        expect(ops.single.docId, 'bike-1');
        expect(ops.single.type, CloudBatchOpType.set);
        expect(ops.single.data!['odometerKm'], 1650);
      },
    );

    test('2. Local deletion pushes delete operation to Firestore', () async {
      await AuthController.instance.signUp(
        fullName: 'Delete Tester',
        email: 'delete@camp.pk',
        phone: '+923001112233',
        password: 'Password123!',
      );
      final uid = AuthController.instance.currentUser!.id;

      ActiveBikeController.instance.addBike(
        const Bike(
          id: 'bike-to-keep',
          make: 'Suzuki',
          modelName: 'GD110S',
          modelYear: 2024,
          odometerKm: 500,
        ),
      );
      ActiveBikeController.instance.addBike(
        const Bike(
          id: 'bike-to-delete',
          make: 'Honda',
          modelName: 'CD70',
          modelYear: 2022,
          odometerKm: 9000,
        ),
      );
      await AppRepositories.instance.flush();
      await CloudSyncService.instance.flushPendingPush();

      expect(
        fakeCloud.getDocument(
          uid,
          CloudSyncCollections.bikes,
          'bike-to-delete',
        ),
        isNotNull,
      );

      // Delete bike-to-delete locally
      fakeCloud.committedBatches.clear();
      ActiveBikeController.instance.removeBike('bike-to-delete');
      await AppRepositories.instance.flush();
      await CloudSyncService.instance.flushPendingPush();

      expect(
        fakeCloud.getDocument(
          uid,
          CloudSyncCollections.bikes,
          'bike-to-delete',
        ),
        isNull,
      );
      expect(
        fakeCloud.getDocument(uid, CloudSyncCollections.bikes, 'bike-to-keep'),
        isNotNull,
      );
      expect(
        fakeCloud.committedBatches.single.operations.any(
          (op) =>
              op.type == CloudBatchOpType.delete &&
              op.collection == CloudSyncCollections.bikes &&
              op.docId == 'bike-to-delete',
        ),
        isTrue,
      );
    });

    test(
      '3. Pull merges newest-wins and preserves device-only fields (photo paths & cache sizes)',
      () async {
        await AuthController.instance.signUp(
          fullName: 'Merge Tester',
          email: 'merge@camp.pk',
          phone: '+923001112233',
          password: 'Password123!',
        );
        final uid = AuthController.instance.currentUser!.id;

        final tOld = DateTime.utc(2026, 10, 10, 8, 0);
        final tNew = DateTime.utc(2026, 10, 10, 12, 0);

        // Save local bike with local imagePath and older updatedAt
        await AppRepositories.instance.bikeRepository.saveBikes([
          Bike(
            id: 'bike-merge',
            make: 'BMW',
            modelName: 'G310GS',
            modelYear: 2024,
            odometerKm: 3000,
            imagePath: '/local/docs/bike_photos/g310gs.jpg',
            createdAt: tOld,
            updatedAt: tOld,
          ),
        ]);
        await AppRepositories.instance.mechanicRepository.saveMechanics([
          Mechanic(
            id: 'mech-merge',
            name: 'Karakoram Workshop',
            durationOrLocation: 'Gilgit',
            photoPath: '/local/docs/mech_photos/kk.jpg',
            createdAt: tOld,
            updatedAt: tOld,
          ),
        ]);
        await CloudSyncService.instance.flushPendingPush();

        // Simulate remote device updating bike-merge and mech-merge with newer updatedAt (and no photo paths)
        fakeCloud.seedRemoteDocument(
          uid,
          CloudSyncCollections.bikes,
          'bike-merge',
          {
            'id': 'bike-merge',
            'make': 'BMW',
            'modelName': 'G310GS',
            'modelYear': 2024,
            'odometerKm': 3450,
            'preciseOdometerKm': 3450.0,
            'createdAt': tOld.toIso8601String(),
            'updatedAt': tNew.toIso8601String(),
          },
        );
        fakeCloud.seedRemoteDocument(
          uid,
          CloudSyncCollections.mechanics,
          'mech-merge',
          {
            'id': 'mech-merge',
            'name': 'Karakoram Pro Workshop',
            'durationOrLocation': 'Gilgit City',
            'createdAt': tOld.toIso8601String(),
            'updatedAt': tNew.toIso8601String(),
          },
        );

        await Future<void>.delayed(const Duration(milliseconds: 40));
        await AppRepositories.instance.flush();

        final loadedBikes =
            await AppRepositories.instance.bikeRepository.loadBikes();
        expect(loadedBikes.single.odometerKm, 3450);
        // Local device-only imagePath must be preserved!
        expect(
          loadedBikes.single.imagePath,
          '/local/docs/bike_photos/g310gs.jpg',
        );

        final loadedMechs =
            await AppRepositories.instance.mechanicRepository.loadMechanics();
        expect(loadedMechs.single.name, 'Karakoram Pro Workshop');
        expect(loadedMechs.single.photoPath, '/local/docs/mech_photos/kk.jpg');
      },
    );

    test(
      '4. A newer local item is never overwritten by an older or tied remote item',
      () async {
        await AuthController.instance.signUp(
          fullName: 'Local Newer',
          email: 'localnewer@camp.pk',
          phone: '+923001112233',
          password: 'Password123!',
        );
        final uid = AuthController.instance.currentUser!.id;

        final tOld = DateTime.utc(2026, 10, 1, 9, 0);
        final tNewerLocal = DateTime.utc(2026, 10, 5, 18, 0);

        await AppRepositories.instance.bikeRepository.saveBikes([
          Bike(
            id: 'bike-local-newer',
            make: 'Honda',
            modelName: 'CG125',
            modelYear: 2024,
            odometerKm: 5000,
            nickname: 'Local Newer Nickname',
            createdAt: tOld,
            updatedAt: tNewerLocal,
          ),
        ]);
        await CloudSyncService.instance.flushPendingPush();

        // Remote emits an older version (e.g. stale device coming online with tOld)
        fakeCloud.seedRemoteDocument(
          uid,
          CloudSyncCollections.bikes,
          'bike-local-newer',
          {
            'id': 'bike-local-newer',
            'make': 'Honda',
            'modelName': 'CG125',
            'modelYear': 2024,
            'odometerKm': 2000,
            'nickname': 'Stale Remote Nickname',
            'createdAt': tOld.toIso8601String(),
            'updatedAt': tOld.toIso8601String(),
          },
        );
        await Future<void>.delayed(const Duration(milliseconds: 40));

        // Local must NOT be overwritten
        final bikesAfterStale =
            await AppRepositories.instance.bikeRepository.loadBikes();
        expect(bikesAfterStale.single.odometerKm, 5000);
        expect(bikesAfterStale.single.nickname, 'Local Newer Nickname');

        // Remote emits a tied timestamp (same updatedAt) with different text -> ties keep local
        fakeCloud.seedRemoteDocument(
          uid,
          CloudSyncCollections.bikes,
          'bike-local-newer',
          {
            'id': 'bike-local-newer',
            'make': 'Honda',
            'modelName': 'CG125',
            'modelYear': 2024,
            'odometerKm': 9999,
            'nickname': 'Tied Remote Nickname',
            'createdAt': tOld.toIso8601String(),
            'updatedAt': tNewerLocal.toIso8601String(),
          },
        );
        await Future<void>.delayed(const Duration(milliseconds: 40));

        final bikesAfterTie =
            await AppRepositories.instance.bikeRepository.loadBikes();
        expect(bikesAfterTie.single.odometerKm, 5000);
        expect(bikesAfterTie.single.nickname, 'Local Newer Nickname');
      },
    );

    test(
      '5a. First sign-in when cloud is empty uploads all local data once and remembers firstSyncDone',
      () async {
        // Seed pre-Firebase local data before signing in
        final t0 = DateTime.utc(2026, 9, 15, 10, 0);
        await LocalStore.instance.writeJson(LocalStore.keyBikes, [
          Bike(
            id: 'adopted-bike',
            make: 'Suzuki',
            modelName: 'GS150',
            modelYear: 2022,
            odometerKm: 8200,
            createdAt: t0,
            updatedAt: t0,
          ).toJson(),
        ]);
        await LocalStore.instance.writeJson(LocalStore.keySavedPlaces, [
          PlaceSearchResult(
            id: 'place_babusar',
            name: 'Babusar Top',
            displayName: 'Babusar Pass, Kaghan Valley',
            location: const LatLng(35.1462, 74.0482),
            createdAt: t0,
            updatedAt: t0,
          ).toJson(),
        ]);
        await LocalStore.instance.writeJson(LocalStore.keyHarshConditions, {
          'adopted-bike': true,
        });
        await LocalStore.instance.flush();

        await AuthController.instance.signUp(
          fullName: 'First Uploader',
          email: 'uploader@camp.pk',
          phone: '+923009998877',
          password: 'Password123!',
        );
        final uid = AuthController.instance.currentUser!.id;

        expect(CloudSyncService.instance.isFirstSyncDone, isTrue);
        expect(
          fakeCloud.getDocument(
            uid,
            CloudSyncCollections.bikes,
            'adopted-bike',
          )?['odometerKm'],
          8200,
        );
        expect(
          fakeCloud.getDocument(
            uid,
            CloudSyncCollections.savedPlaces,
            'place_babusar',
          )?['name'],
          'Babusar Top',
        );
        expect(
          fakeCloud.getDocument(
            uid,
            CloudSyncCollections.bikeExtras,
            'adopted-bike',
          )?['harshConditions'],
          isTrue,
        );
      },
    );

    test(
      '5b. First sign-in when cloud has data and local is empty downloads cloud data',
      () async {
        // Create account on "Phone 1", then sign out and wipe local storage to simulate "Phone 2"
        await AuthController.instance.signUp(
          fullName: 'Cloud Rider',
          email: 'cloudrider@camp.pk',
          phone: '+923004445566',
          password: 'Password123!',
        );
        final uid = AuthController.instance.currentUser!.id;
        await AuthController.instance.signOut();

        // Wipe local storage completely to simulate a brand new phone
        SharedPreferences.setMockInitialValues({});
        final freshPrefs = await SharedPreferences.getInstance();
        LocalStore.instance.resetForTesting(freshPrefs);

        final tCloud = DateTime.utc(2026, 10, 20, 14, 0);
        fakeCloud.seedRemoteDocument(
          uid,
          CloudSyncCollections.bikes,
          'cloud-bike-1',
          {
            'id': 'cloud-bike-1',
            'make': 'Yamaha',
            'modelName': 'YBR125',
            'modelYear': 2024,
            'odometerKm': 6400,
            'createdAt': tCloud.toIso8601String(),
            'updatedAt': tCloud.toIso8601String(),
          },
          notifyListeners: false,
        );
        fakeCloud.seedRemoteDocument(
          uid,
          CloudSyncCollections.rides,
          'cloud-ride-1',
          PostRideReport(
            id: 'cloud-ride-1',
            bikeId: 'cloud-bike-1',
            date: tCloud,
            distanceKm: 120.5,
            terrainTags: const ['Highway'],
            routeTitle: 'Islamabad to Murree',
            createdAt: tCloud,
            updatedAt: tCloud,
          ).toJson(),
          notifyListeners: false,
        );
        fakeCloud.committedBatches.clear();

        // Sign in on the empty phone -> downloads cloud bike and ride report
        final ok = await AuthController.instance.signIn(
          riderIdOrEmail: 'cloudrider@camp.pk',
          password: 'Password123!',
        );
        expect(ok, isTrue);
        expect(CloudSyncService.instance.isFirstSyncDone, isTrue);
        expect(ActiveBikeController.instance.bikes.length, 1);
        expect(ActiveBikeController.instance.bikes.single.id, 'cloud-bike-1');
        expect(ActiveBikeController.instance.bikes.single.odometerKm, 6400);
        expect(PostRideReportController.instance.reports.length, 1);
        expect(
          PostRideReportController.instance.reports.single.id,
          'cloud-ride-1',
        );
      },
    );

    test(
      '5c. First sign-in when both cloud and local have data merges by id and updatedAt',
      () async {
        // Prepare user account in FakeAuthService without local data
        final createdUser = fakeAuth.seedAccount(
          email: 'both@camp.pk',
          password: 'Password123!',
          displayName: 'Both Sides Rider',
        );
        final uid = createdUser.uid;

        final tOlder = DateTime.utc(2026, 10, 1, 10, 0);
        final tNewer = DateTime.utc(2026, 10, 12, 10, 0);

        // Seed local data for uid before first sync
        LocalStore.instance.setUserScope(uid);
        await LocalStore.instance.writeJson(LocalStore.keyBikes, [
          // Shared bike where local is NEWER than cloud
          Bike(
            id: 'shared-local-wins',
            make: 'Honda',
            modelName: 'CB150F',
            modelYear: 2024,
            odometerKm: 5500,
            createdAt: tOlder,
            updatedAt: tNewer,
          ).toJson(),
          // Shared bike where cloud is NEWER than local
          Bike(
            id: 'shared-cloud-wins',
            make: 'Suzuki',
            modelName: 'GS150',
            modelYear: 2023,
            odometerKm: 1000,
            createdAt: tOlder,
            updatedAt: tOlder,
          ).toJson(),
          // Local-only bike
          Bike(
            id: 'local-only-bike',
            make: 'Yamaha',
            modelName: 'YBR125',
            modelYear: 2022,
            odometerKm: 3000,
            createdAt: tOlder,
            updatedAt: tOlder,
          ).toJson(),
        ]);
        await LocalStore.instance.flush();
        LocalStore.instance.setUserScope(null);

        // Seed cloud data
        fakeCloud.seedRemoteDocument(
          uid,
          CloudSyncCollections.bikes,
          'shared-local-wins',
          Bike(
            id: 'shared-local-wins',
            make: 'Honda',
            modelName: 'CB150F',
            modelYear: 2024,
            odometerKm: 2000,
            createdAt: tOlder,
            updatedAt: tOlder,
          ).toJson(),
          notifyListeners: false,
        );
        fakeCloud.seedRemoteDocument(
          uid,
          CloudSyncCollections.bikes,
          'shared-cloud-wins',
          Bike(
            id: 'shared-cloud-wins',
            make: 'Suzuki',
            modelName: 'GS150',
            modelYear: 2023,
            odometerKm: 9000,
            createdAt: tOlder,
            updatedAt: tNewer,
          ).toJson(),
          notifyListeners: false,
        );
        fakeCloud.seedRemoteDocument(
          uid,
          CloudSyncCollections.bikes,
          'cloud-only-bike',
          Bike(
            id: 'cloud-only-bike',
            make: 'Kawasaki',
            modelName: 'KLX250',
            modelYear: 2021,
            odometerKm: 12000,
            createdAt: tOlder,
            updatedAt: tOlder,
          ).toJson(),
          notifyListeners: false,
        );

        // Sign in -> merges both sides by id and updatedAt
        await AuthController.instance.signIn(
          riderIdOrEmail: 'both@camp.pk',
          password: 'Password123!',
        );

        final bikesById = {
          for (final b in ActiveBikeController.instance.bikes) b.id: b,
        };
        expect(bikesById.length, 4);
        expect(bikesById['shared-local-wins']!.odometerKm, 5500);
        expect(bikesById['shared-cloud-wins']!.odometerKm, 9000);
        expect(bikesById['local-only-bike']!.odometerKm, 3000);
        expect(bikesById['cloud-only-bike']!.odometerKm, 12000);

        // Cloud also received local-only-bike and the newer shared-local-wins
        expect(
          fakeCloud.getDocument(
            uid,
            CloudSyncCollections.bikes,
            'local-only-bike',
          )?['odometerKm'],
          3000,
        );
        expect(
          fakeCloud.getDocument(
            uid,
            CloudSyncCollections.bikes,
            'shared-local-wins',
          )?['odometerKm'],
          5500,
        );
      },
    );

    test(
      '6. Linked records (maintenance item + expense, service visit + expense) push in one batch',
      () async {
        await AuthController.instance.signUp(
          fullName: 'Linked Tester',
          email: 'linked@camp.pk',
          phone: '+923001112233',
          password: 'Password123!',
        );
        fakeCloud.committedBatches.clear();

        // Adding a maintenance item with a positive cost creates a linked expense in TripBudgetController
        await MaintenanceController.instance.addMaintenanceItem(
          const MaintenanceItem(
            id: 'maint-linked-1',
            name: 'Front Brake Pads',
            category: 'Brakes',
            status: MaintenanceStatus.ok,
            trackingMode: MaintenanceTrackingMode.manual,
            cost: 3500,
          ),
        );
        await AppRepositories.instance.flush();
        await CloudSyncService.instance.flushPendingPush();

        // Must be committed in ONE atomic batch containing both maintenanceItems and expenses
        expect(fakeCloud.committedBatches.length, 1);
        final batchOps = fakeCloud.committedBatches.single.operations;
        final collectionsInBatch = batchOps.map((o) => o.collection).toSet();
        expect(
          collectionsInBatch,
          containsAll([
            CloudSyncCollections.maintenanceItems,
            CloudSyncCollections.expenses,
          ]),
        );

        final maintOp = batchOps.firstWhere(
          (o) =>
              o.collection == CloudSyncCollections.maintenanceItems &&
              o.docId == 'maint-linked-1',
        );
        final linkedExpenseId = maintOp.data!['expenseId'] as String?;
        expect(linkedExpenseId, isNotNull);
        expect(
          batchOps.any(
            (o) =>
                o.collection == CloudSyncCollections.expenses &&
                o.docId == linkedExpenseId,
          ),
          isTrue,
        );
      },
    );

    test(
      '7. Live GPS ride tracking produces zero Firestore pushes per GPS fix and one push on finish',
      () async {
        await AuthController.instance.signUp(
          fullName: 'Live Rider',
          email: 'liverider@camp.pk',
          phone: '+923001112233',
          password: 'Password123!',
        );
        final uid = AuthController.instance.currentUser!.id;

        ActiveBikeController.instance.addBike(
          const Bike(
            id: 'ride-bike-1',
            make: 'Honda',
            modelName: 'CB150F',
            modelYear: 2024,
            odometerKm: 1000,
            preciseOdometerKm: 1000.0,
          ),
          setActive: true,
        );
        await AppRepositories.instance.flush();
        await CloudSyncService.instance.flushPendingPush();
        fakeCloud.committedBatches.clear();

        // Start live GPS ride
        final started = await FuelTrackerService.instance.startRide(
          routeTitle: 'Margalla Loop',
        );
        expect(started, isTrue);
        expect(FuelTrackerService.instance.isRiding, isTrue);

        // Emit 5 accepted GPS fixes (~200 m apart each -> ~0.8 km total)
        final baseTime = DateTime.utc(2026, 10, 24, 9, 0);
        for (int i = 0; i < 5; i++) {
          fakeLocation.emitPosition(
            PositionData(
              latitude: 33.7000 + (i * 0.0020),
              longitude: 73.0500,
              accuracy: 5.0,
              speed: 12.0,
              timestamp: baseTime.add(Duration(seconds: i * 15)),
            ),
          );
        }

        // Wait longer than debounce duration (20ms) while ride is active
        await Future<void>.delayed(const Duration(milliseconds: 80));
        await AppRepositories.instance.flush();

        // ZERO pushes to Firestore while riding! And in-progress ride is never synced.
        expect(fakeCloud.committedBatches, isEmpty);
        expect(fakeCloud.getCollection(uid, 'inProgressRide'), isEmpty);

        // Now finish the ride
        final report = await FuelTrackerService.instance.finishRide();
        expect(report, isNotNull);
        await AppRepositories.instance.flush();
        await CloudSyncService.instance.flushPendingPush();

        // Exactly ONE batch pushed on finish, containing both the updated bike odometer and the new ride report!
        expect(fakeCloud.committedBatches.length, 1);
        final finishOps = fakeCloud.committedBatches.single.operations;
        expect(
          finishOps.any(
            (op) =>
                op.collection == CloudSyncCollections.bikes &&
                op.docId == 'ride-bike-1',
          ),
          isTrue,
        );
        expect(
          finishOps.any(
            (op) =>
                op.collection == CloudSyncCollections.rides &&
                op.docId == report!.id,
          ),
          isTrue,
        );
      },
    );

    test(
      '8. Sign out stops listeners and clears queued work; two accounts never mix in cloud or local',
      () async {
        await AuthController.instance.signUp(
          fullName: 'Rider Alpha',
          email: 'alpha@camp.pk',
          phone: '+923001111111',
          password: 'Password123!',
        );
        final uidA = AuthController.instance.currentUser!.id;
        expect(
          fakeCloud.activeListenerCountForUser(uidA),
          CloudSyncCollections.all.length,
        );

        ActiveBikeController.instance.addBike(
          const Bike(
            id: 'bike-alpha',
            make: 'Honda',
            modelName: 'CB150F',
            modelYear: 2024,
            odometerKm: 2500,
          ),
        );
        await AppRepositories.instance.flush();
        await CloudSyncService.instance.flushPendingPush();

        // Sign out Rider Alpha -> listeners stop, cloud & local data remain intact
        await AuthController.instance.signOut();
        expect(fakeCloud.activeListenerCount, 0);
        expect(CloudSyncService.instance.activeUid, isNull);
        expect(
          fakeCloud.getDocument(uidA, CloudSyncCollections.bikes, 'bike-alpha'),
          isNotNull,
        );

        // Rider Beta signs up -> syncs under uidB, sees zero data from uidA
        await AuthController.instance.signUp(
          fullName: 'Rider Beta',
          email: 'beta@camp.pk',
          phone: '+923002222222',
          password: 'Password123!',
        );
        final uidB = AuthController.instance.currentUser!.id;
        expect(uidB, isNot(equals(uidA)));
        expect(ActiveBikeController.instance.bikes, isEmpty);
        expect(
          fakeCloud.getCollection(uidB, CloudSyncCollections.bikes),
          isEmpty,
        );
        expect(
          fakeCloud.activeListenerCountForUser(uidB),
          CloudSyncCollections.all.length,
        );
      },
    );

    testWidgets(
      '9. SettingsScreen renders Cloud sync row, Sync now button, and honest offline/permission messages',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1080, 4000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await AuthController.instance.signUp(
          fullName: 'Settings Sync Rider',
          email: 'settings@camp.pk',
          phone: '+923001234567',
          password: 'Password123!',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SettingsScreen(locationService: fakeLocation),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('Cloud sync'), findsOneWidget);
        expect(find.text('Sync now'), findsOneWidget);
        expect(find.textContaining('Last synced:'), findsOneWidget);

        // Simulate offline error on Sync now
        fakeCloud.nextException = const CloudSyncException(
          code: 'unavailable',
          message: 'Network unavailable',
        );
        await tester.tap(
          find.byKey(const ValueKey('settings_sync_now_button')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(
          find.text(CloudSyncService.offlineMessage),
          findsWidgets,
        );

        // Simulate permission error on Sync now
        fakeCloud.nextException = const CloudSyncException(
          code: 'permission-denied',
          message: 'Missing or insufficient permissions',
        );
        await tester.tap(
          find.byKey(const ValueKey('settings_sync_now_button')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(
          find.text(CloudSyncService.permissionErrorMessage),
          findsWidgets,
        );

        // Recover online and tap Sync now -> error clears and shows Last synced
        fakeCloud.nextException = null;
        await tester.tap(
          find.byKey(const ValueKey('settings_sync_now_button')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(find.textContaining('Last synced:'), findsOneWidget);
        await CloudSyncService.instance.stopSession();
      },
    );

    test(
      '10. All remaining synced collections (serviceSchedule, serviceVisits, budgets) sync and merge cleanly',
      () async {
        await AuthController.instance.signUp(
          fullName: 'Full Schema Rider',
          email: 'schema@camp.pk',
          phone: '+923007778899',
          password: 'Password123!',
        );
        final uid = AuthController.instance.currentUser!.id;
        final t0 = DateTime.utc(2026, 10, 15, 11, 0);

        await AppRepositories.instance.maintenanceRepository
            .saveServiceSchedule('bike-s1', [
          ServiceScheduleItem(
            id: 'sched_bike-s1_oilAndSmallService',
            bikeId: 'bike-s1',
            type: ServiceItemType.oilAndSmallService,
            intervalKm: 1500,
            lastDoneKm: 1000,
            createdAt: t0,
            updatedAt: t0,
          ),
        ]);
        await AppRepositories.instance.serviceVisitRepository.saveServiceVisits(
          [
            ServiceVisit(
              id: 'visit-1',
              dateTime: t0.add(const Duration(days: 5)),
              shopName: 'Hunza Moto Care',
              bikeId: 'bike-s1',
              cost: 2200,
              createdAt: t0,
              updatedAt: t0,
            ),
          ],
        );
        TripBudgetController.instance.setBudget(
          TripBudget(
            id: 'budget-active',
            tripName: 'Skardu Autumn Run',
            capAmount: 45000,
            createdAt: t0,
            updatedAt: t0,
          ),
        );
        await AppRepositories.instance.flush();
        await CloudSyncService.instance.flushPendingPush();

        expect(
          fakeCloud.getDocument(
            uid,
            CloudSyncCollections.serviceSchedule,
            'sched_bike-s1_oilAndSmallService',
          )?['intervalKm'],
          1500,
        );
        expect(
          fakeCloud.getDocument(
            uid,
            CloudSyncCollections.serviceVisits,
            'visit-1',
          )?['shopName'],
          'Hunza Moto Care',
        );
        expect(
          fakeCloud.getDocument(
            uid,
            CloudSyncCollections.budgets,
            'budget-active',
          )?['tripName'],
          'Skardu Autumn Run',
        );
      },
    );
  });
}
