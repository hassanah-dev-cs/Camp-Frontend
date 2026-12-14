import 'dart:io';

import 'package:camp/core/data/app_repositories.dart';
import 'package:camp/core/data/bike_repository_local.dart';
import 'package:camp/core/data/finance_repository_local.dart';
import 'package:camp/core/data/maintenance_repository_local.dart';
import 'package:camp/core/data/mechanic_repository_local.dart';
import 'package:camp/core/data/place_repository_local.dart';
import 'package:camp/core/data/profile_repository_local.dart';
import 'package:camp/core/data/ride_report_repository_local.dart';
import 'package:camp/core/data/service_visit_repository_local.dart';
import 'package:camp/core/data/settings_repository_local.dart';
import 'package:camp/core/storage/local_store.dart';
import 'package:camp/core/utils/id_generator.dart';
import 'package:camp/core/utils/image_storage_helper.dart';
import 'package:camp/features/dashboard/controllers/profile_controller.dart';
import 'package:camp/features/dashboard/domain/user_profile_model.dart';
import 'package:camp/features/garage/controllers/active_bike_controller.dart';
import 'package:camp/features/garage/domain/bike_model.dart';
import 'package:camp/features/maintenance/controllers/post_ride_report_controller.dart';
import 'package:camp/features/maintenance/domain/expense_model.dart';
import 'package:camp/features/maintenance/domain/maintenance_item_model.dart';
import 'package:camp/features/maintenance/domain/post_ride_report.dart';
import 'package:camp/features/maintenance/domain/service_schedule_item.dart';
import 'package:camp/features/maintenance/domain/service_visit_model.dart';
import 'package:camp/features/maintenance/domain/trip_budget_model.dart';
import 'package:camp/features/mechanics/domain/mechanic_model.dart';
import 'package:camp/features/navigation/domain/geocoding_service.dart';
import 'package:camp/features/ride_history/presentation/screens/ride_history_screen.dart';
import 'package:camp/features/settings/controllers/settings_controller.dart';
import 'package:camp/features/settings/domain/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late LocalStore store;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    store = LocalStore(prefs);
    await store.markFirstRunCompleted();
  });

  group('BATCH FIREBASE-PREP — 1. updatedAt only changes on edited or new items', () {
    test('BikeRepositoryLocal keeps unchanged bike updatedAt and bumps edited bike', () async {
      final repo = BikeRepositoryLocal(store);
      final oldTime = DateTime.utc(2025, 1, 10, 12, 0, 0);
      final bike1 = Bike(
        id: 'bike-1',
        make: 'Honda',
        modelName: 'CD70',
        modelYear: 2023,
        odometerKm: 1000,
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      final bike2 = Bike(
        id: 'bike-2',
        make: 'Yamaha',
        modelName: 'YBR125',
        modelYear: 2024,
        odometerKm: 2000,
        createdAt: oldTime,
        updatedAt: oldTime,
      );

      await repo.saveBikes([bike1, bike2]);
      await Future<void>.delayed(const Duration(milliseconds: 15));

      final editedBike1 = bike1.copyWith(odometerKm: 1250);
      await repo.saveBikes([editedBike1, bike2]);

      final loaded = await repo.loadBikes();
      final reloaded1 = loaded.firstWhere((b) => b.id == 'bike-1');
      final reloaded2 = loaded.firstWhere((b) => b.id == 'bike-2');

      expect(reloaded1.createdAt, oldTime);
      expect(reloaded1.updatedAt!.isAfter(oldTime), isTrue);
      expect(reloaded2.createdAt, oldTime);
      expect(reloaded2.updatedAt, oldTime);
    });

    test('RideReportRepositoryLocal keeps unchanged report updatedAt', () async {
      final repo = RideReportRepositoryLocal(store);
      final oldTime = DateTime.utc(2025, 2, 1, 8, 0, 0);
      final rep1 = PostRideReport(
        id: 'rep-1',
        bikeId: 'bike-1',
        date: oldTime,
        distanceKm: 42.0,
        terrainTags: const ['City'],
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      final rep2 = PostRideReport(
        id: 'rep-2',
        bikeId: 'bike-1',
        date: oldTime,
        distanceKm: 80.0,
        terrainTags: const ['Highway'],
        createdAt: oldTime,
        updatedAt: oldTime,
      );

      await repo.saveReports([rep1, rep2]);
      await Future<void>.delayed(const Duration(milliseconds: 15));

      await repo.saveReports([rep1.copyWith(distanceKm: 50.0), rep2]);
      final loaded = await repo.loadReports();
      final r1 = loaded.firstWhere((r) => r.id == 'rep-1');
      final r2 = loaded.firstWhere((r) => r.id == 'rep-2');

      expect(r1.createdAt, oldTime);
      expect(r1.updatedAt!.isAfter(oldTime), isTrue);
      expect(r2.createdAt, oldTime);
      expect(r2.updatedAt, oldTime);
    });

    test('FinanceRepositoryLocal keeps unchanged expense and budget updatedAt', () async {
      final repo = FinanceRepositoryLocal(store);
      final oldTime = DateTime.utc(2025, 3, 1, 9, 0, 0);
      final budget = TripBudget(
        id: 'budget-active',
        tripName: 'North Run',
        capAmount: 50000,
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      final exp1 = Expense(
        id: 'exp-101',
        category: ExpenseCategory.fuel,
        title: 'Fuel',
        amount: 2000,
        trackingMode: ExpenseTrackingMode.manualEntry,
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      final exp2 = Expense(
        id: 'exp-102',
        category: ExpenseCategory.food,
        title: 'Chai',
        amount: 300,
        trackingMode: ExpenseTrackingMode.manualEntry,
        createdAt: oldTime,
        updatedAt: oldTime,
      );

      await repo.saveBudget(budget);
      await repo.saveExpenses([exp1, exp2]);
      await Future<void>.delayed(const Duration(milliseconds: 15));

      // Re-save budget unchanged -> updatedAt stays oldTime.
      await repo.saveBudget(budget);
      final unchangedBudget = await repo.loadBudget();
      expect(unchangedBudget!.createdAt, oldTime);
      expect(unchangedBudget.updatedAt, oldTime);

      // Edit exp1 only -> exp2 keeps oldTime.
      await repo.saveExpenses([exp1.copyWith(amount: 2500), exp2]);
      final loaded = await repo.loadExpenses();
      final e1 = loaded.firstWhere((e) => e.id == 'exp-101');
      final e2 = loaded.firstWhere((e) => e.id == 'exp-102');

      expect(e1.createdAt, oldTime);
      expect(e1.updatedAt!.isAfter(oldTime), isTrue);
      expect(e2.createdAt, oldTime);
      expect(e2.updatedAt, oldTime);
    });

    test('MaintenanceRepositoryLocal, ServiceVisitRepositoryLocal, MechanicRepositoryLocal, and PlaceRepositoryLocal preserve unchanged updatedAt', () async {
      final oldTime = DateTime.utc(2025, 4, 1, 10, 0, 0);

      // Maintenance items + schedule
      final maintRepo = MaintenanceRepositoryLocal(store);
      final m1 = MaintenanceItem(
        id: 'm-1',
        name: 'Oil',
        category: 'Engine',
        status: MaintenanceStatus.ok,
        trackingMode: MaintenanceTrackingMode.manual,
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      final m2 = MaintenanceItem(
        id: 'm-2',
        name: 'Chain',
        category: 'Drivetrain',
        status: MaintenanceStatus.ok,
        trackingMode: MaintenanceTrackingMode.manual,
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      await maintRepo.saveMaintenanceItems([m1, m2]);

      final s1 = ServiceScheduleItem(
        id: 'sched_b1_oil',
        bikeId: 'b1',
        type: ServiceItemType.oilAndSmallService,
        intervalKm: 1500,
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      final s2 = ServiceScheduleItem(
        id: 'sched_b1_chain',
        bikeId: 'b1',
        type: ServiceItemType.chain,
        intervalKm: 500,
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      await maintRepo.saveServiceSchedule('b1', [s1, s2]);

      // Service visits
      final visitRepo = ServiceVisitRepositoryLocal(store);
      final v1 = ServiceVisit(
        id: 'v-1',
        dateTime: oldTime,
        shopName: 'Shop A',
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      final v2 = ServiceVisit(
        id: 'v-2',
        dateTime: oldTime,
        shopName: 'Shop B',
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      await visitRepo.saveServiceVisits([v1, v2]);

      // Mechanics
      final mechRepo = MechanicRepositoryLocal(store);
      final mech1 = Mechanic(
        id: 'mech-a',
        name: 'Ali Motors',
        durationOrLocation: 'Lahore',
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      final mech2 = Mechanic(
        id: 'mech-b',
        name: 'Bilal Autos',
        durationOrLocation: 'Rawalpindi',
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      await mechRepo.saveMechanics([mech1, mech2]);

      // Places
      final placeRepo = PlaceRepositoryLocal(store);
      final p1 = PlaceSearchResult(
        id: 'place-a',
        name: 'Home',
        displayName: 'Home, Lahore',
        location: const LatLng(31.5, 74.3),
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      final p2 = PlaceSearchResult(
        id: 'place-b',
        name: 'Work',
        displayName: 'Work, Lahore',
        location: const LatLng(31.6, 74.4),
        createdAt: oldTime,
        updatedAt: oldTime,
      );
      await placeRepo.saveSavedPlaces([p1, p2]);

      await Future<void>.delayed(const Duration(milliseconds: 15));

      // Edit only the first item in each list.
      await maintRepo.saveMaintenanceItems([m1.copyWith(name: 'Engine Oil'), m2]);
      await maintRepo.saveServiceSchedule('b1', [s1.copyWith(intervalKm: 2000), s2]);
      await visitRepo.saveServiceVisits([v1.copyWith(shopName: 'Shop A+'), v2]);
      await mechRepo.saveMechanics([mech1.copyWith(name: 'Ali Moto Works'), mech2]);
      await placeRepo.saveSavedPlaces([p1.copyWith(name: 'Home Base'), p2]);

      final mLoaded = await maintRepo.loadMaintenanceItems();
      expect(mLoaded.firstWhere((x) => x.id == 'm-1').updatedAt!.isAfter(oldTime), isTrue);
      expect(mLoaded.firstWhere((x) => x.id == 'm-2').updatedAt, oldTime);

      final sLoaded = await maintRepo.loadServiceSchedule('b1');
      expect(sLoaded.firstWhere((x) => x.id == 'sched_b1_oil').updatedAt!.isAfter(oldTime), isTrue);
      expect(sLoaded.firstWhere((x) => x.id == 'sched_b1_chain').updatedAt, oldTime);

      final vLoaded = await visitRepo.loadServiceVisits();
      expect(vLoaded.firstWhere((x) => x.id == 'v-1').updatedAt!.isAfter(oldTime), isTrue);
      expect(vLoaded.firstWhere((x) => x.id == 'v-2').updatedAt, oldTime);

      final mechLoaded = await mechRepo.loadMechanics();
      expect(mechLoaded.firstWhere((x) => x.id == 'mech-a').updatedAt!.isAfter(oldTime), isTrue);
      expect(mechLoaded.firstWhere((x) => x.id == 'mech-b').updatedAt, oldTime);

      final pLoaded = await placeRepo.loadSavedPlaces();
      expect(pLoaded.firstWhere((x) => x.id == 'place-a').updatedAt!.isAfter(oldTime), isTrue);
      expect(pLoaded.firstWhere((x) => x.id == 'place-b').updatedAt, oldTime);
    });
  });

  group('BATCH FIREBASE-PREP — 2. createdAt stays stable', () {
    test('ProfileController.save() preserves loaded id and createdAt across edits', () async {
      final repo = ProfileRepositoryLocal(store);
      final originalCreated = DateTime.utc(2025, 1, 1, 6, 0, 0);
      await repo.saveProfile(
        UserProfile(
          id: 'profile-rider-42',
          createdAt: originalCreated,
          updatedAt: originalCreated,
          fullName: 'Hassan',
          homeCity: 'Lahore',
        ),
      );

      final ctrl = ProfileController(repository: repo);
      await ctrl.load(repo);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await ctrl.updateProfile(homeCity: 'Islamabad');

      final saved = await repo.loadProfile();
      expect(saved, isNotNull);
      expect(saved!.id, 'profile-rider-42');
      expect(saved.createdAt, originalCreated);
      expect(saved.updatedAt.isAfter(originalCreated), isTrue);
    });

    test('SettingsController.save() preserves loaded id and createdAt across edits', () async {
      final repo = SettingsRepositoryLocal(store);
      final originalCreated = DateTime.utc(2025, 1, 2, 7, 0, 0);
      await repo.saveSettings(
        AppSettings(
          id: 'settings-rider-42',
          createdAt: originalCreated,
          updatedAt: originalCreated,
          language: 'English',
        ),
      );

      final ctrl = SettingsController(repository: repo);
      await ctrl.load(repo);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      ctrl.setLanguage('Urdu');
      await ctrl.flush();

      final saved = await repo.loadSettings();
      expect(saved.id, 'settings-rider-42');
      expect(saved.createdAt, originalCreated);
      expect(saved.updatedAt.isAfter(originalCreated), isTrue);
    });
  });

  group('BATCH FIREBASE-PREP — 3. Safe UUID v4 IDs and PlaceSearchResult migration', () {
    test('generateId produces unique Firestore-safe UUID v4 identifiers', () {
      final ids = List.generate(25, (_) => generateId('bike'));
      expect(ids.toSet().length, 25);
      final uuidPattern = RegExp(
        r'^bike-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      );
      for (final id in ids) {
        expect(uuidPattern.hasMatch(id), isTrue, reason: 'Invalid UUID v4: $id');
        expect(isFirestoreSafeId(id), isTrue);
      }
    });

    test('PlaceRepositoryLocal converts legacy IDs containing "/" on load and keeps valid IDs', () async {
      await store.writeJson(LocalStore.keySavedPlaces, [
        {
          'id': '31.5204_74.3587_Home / Office',
          'name': 'Home / Office',
          'displayName': 'Home / Office, Lahore',
          'latitude': 31.5204,
          'longitude': 74.3587,
        },
        {
          'id': '__reserved__',
          'name': 'Reserved',
          'displayName': 'Reserved Spot',
          'latitude': 33.6844,
          'longitude': 73.0479,
        },
        {
          'id': 'legacy-valid-id-123',
          'name': 'Workshop',
          'displayName': 'Workshop, Karachi',
          'latitude': 24.8607,
          'longitude': 67.0011,
        },
      ]);

      final repo = PlaceRepositoryLocal(store);
      final places = await repo.loadSavedPlaces();
      expect(places.length, 3);

      for (final p in places) {
        expect(isFirestoreSafeId(p.id), isTrue, reason: 'Unsafe ID: ${p.id}');
        expect(p.id.contains('/'), isFalse);
      }
      expect(places[2].id, 'legacy-valid-id-123');

      // Re-reading raw JSON confirms migrated safe IDs were persisted.
      final raw = await store.readJson(LocalStore.keySavedPlaces) as List;
      for (final entry in raw) {
        final id = (entry as Map)['id'] as String;
        expect(isFirestoreSafeId(id), isTrue);
      }
    });
  });

  group('BATCH FIREBASE-PREP — 4. Avatar copy and migration', () {
    late Directory sandboxDir;
    late Directory docsDir;
    late Directory tempDir;

    setUp(() async {
      sandboxDir = await Directory.systemTemp.createTemp('camp_avatar_test_');
      docsDir = await Directory('${sandboxDir.path}/docs').create(recursive: true);
      tempDir = await Directory('${sandboxDir.path}/temp').create(recursive: true);
    });

    tearDown(() async {
      if (await sandboxDir.exists()) {
        await sandboxDir.delete(recursive: true);
      }
    });

    test('persistProfileAvatar copies picked image into permanent profile_avatars dir', () async {
      final pickedFile = File('${tempDir.path}/picked_avatar.jpg');
      await pickedFile.writeAsBytes([1, 2, 3, 4, 5]);

      final savedPath = await persistProfileAvatar(
        pickedFile.path,
        getDocsDir: () async => docsDir,
      );

      expect(savedPath, isNotNull);
      expect(savedPath!.replaceAll('\\', '/'), contains('/profile_avatars/'));
      expect(await File(savedPath).exists(), isTrue);
      expect(await File(savedPath).readAsBytes(), [1, 2, 3, 4, 5]);
    });

    test('migrateProfileAvatarIfNeeded moves temp file once and clears missing file safely', () async {
      final cachedFile = File('${tempDir.path}/old_cache_avatar.png');
      await cachedFile.writeAsBytes([9, 8, 7]);

      final migrated = await migrateProfileAvatarIfNeeded(
        cachedFile.path,
        getDocsDir: () async => docsDir,
        getTempDir: () async => tempDir,
      );

      expect(migrated, isNotNull);
      expect(migrated!.replaceAll('\\', '/'), contains('/profile_avatars/'));
      expect(await File(migrated).exists(), isTrue);
      expect(await cachedFile.exists(), isFalse);

      // Running migration again on the permanent path is a no-op.
      final secondPass = await migrateProfileAvatarIfNeeded(
        migrated,
        getDocsDir: () async => docsDir,
        getTempDir: () async => tempDir,
      );
      expect(secondPass, migrated);

      // Missing file returns null without crashing.
      final missing = await migrateProfileAvatarIfNeeded(
        '${tempDir.path}/does_not_exist.jpg',
        getDocsDir: () async => docsDir,
        getTempDir: () async => tempDir,
      );
      expect(missing, isNull);
    });
  });

  group('BATCH FIREBASE-PREP — 5. Ride History delete wording', () {
    testWidgets('Delete dialog explicitly states odometer will not change and leaves odometer untouched', (tester) async {
      tester.view.physicalSize = const Size(1080, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      LocalStore.instance.resetForTesting(prefs);
      await LocalStore.instance.markFirstRunCompleted();
      AppRepositories.resetToDefault();
      ActiveBikeController.instance.resetForTesting();
      PostRideReportController.instance.reset();

      const bike = Bike(
        id: 'bike-odo-test',
        make: 'Honda',
        modelName: 'CG125',
        modelYear: 2024,
        odometerKm: 5000,
        preciseOdometerKm: 5000.0,
      );
      ActiveBikeController.instance.addBike(bike, setActive: true);

      final report = PostRideReport(
        id: 'rep-odo-test',
        bikeId: bike.id,
        date: DateTime(2026, 5, 1),
        distanceKm: 25.0,
        terrainTags: const ['City'],
        routeTitle: 'Morning Loop',
      );
      PostRideReportController.instance.addReport(report);

      await tester.pumpWidget(const MaterialApp(home: RideHistoryScreen()));
      await tester.pump();

      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Delete ride'));
      await tester.pumpAndSettle();

      expect(find.text('Delete ride?'), findsOneWidget);
      expect(
        find.textContaining('Deleting this ride does not change your odometer.'),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(PostRideReportController.instance.reports, isEmpty);
      expect(ActiveBikeController.instance.activeBike!.odometerKm, 5000);
    });
  });

  group('BATCH FIREBASE-PREP — 6. Dead code leaves no references in lib/', () {
    test('Removed SessionRepository, profile photo path key, and duplicate key aliases are absent', () {
      expect(File('lib/core/data/session_repository.dart').existsSync(), isFalse);
      expect(File('lib/core/data/session_repository_local.dart').existsSync(), isFalse);

      final forbidden = [
        'SessionRepository',
        'sessionRepository',
        'session_repository',
        'loadProfilePhotoPath',
        'saveProfilePhotoPath',
        'keyProfilePhotoPath',
        'camp_profile_photo_path',
        'keyGarageBikes',
        'keyRideReports',
      ];

      final libDir = Directory('lib');
      final dartFiles = libDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'));

      for (final file in dartFiles) {
        final content = file.readAsStringSync();
        for (final token in forbidden) {
          expect(
            content.contains(token),
            isFalse,
            reason: 'Found forbidden dead symbol "$token" in ${file.path}',
          );
        }
      }
    });
  });
}

