import 'dart:io';

import 'package:camp/core/data/app_repositories.dart';
import 'package:camp/core/storage/local_store.dart';
import 'package:camp/features/auth/controllers/auth_controller.dart';
import 'package:camp/features/auth/domain/auth_service.dart';
import 'package:camp/features/dashboard/controllers/profile_controller.dart';
import 'package:camp/features/garage/controllers/active_bike_controller.dart';
import 'package:camp/features/garage/domain/bike_model.dart';
import 'package:camp/features/maintenance/controllers/maintenance_controller.dart';
import 'package:camp/features/maintenance/controllers/post_ride_report_controller.dart';
import 'package:camp/features/maintenance/controllers/service_visit_controller.dart';
import 'package:camp/features/maintenance/controllers/trip_budget_controller.dart';
import 'package:camp/features/maintenance/domain/expense_model.dart';
import 'package:camp/features/maintenance/domain/post_ride_report.dart';
import 'package:camp/features/maintenance/domain/service_visit_model.dart';
import 'package:camp/features/maintenance/domain/trip_budget_model.dart';
import 'package:camp/features/mechanics/controllers/mechanic_controller.dart';
import 'package:camp/features/mechanics/domain/mechanic_model.dart';
import 'package:camp/features/settings/controllers/settings_controller.dart';
import 'package:camp/features/voice_copilot/controllers/voice_chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_auth_service.dart';

void main() {
  late FakeAuthService fakeAuth;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    LocalStore.instance.resetForTesting(prefs);
    await LocalStore.instance.markFirstRunCompleted();
    AppRepositories.resetToDefault();
    fakeAuth = FakeAuthService();
    AuthController.instance = AuthController(authService: fakeAuth);
    ActiveBikeController.instance.resetForTesting();
    PostRideReportController.instance = PostRideReportController();
    TripBudgetController.instance.resetForTesting();
    ProfileController.instance.resetForTesting();
    SettingsController.instance.resetForTesting();
    MechanicController.instance.resetForTesting();
    MaintenanceController.instance.reset();
    ServiceVisitController.instance.reset();
    VoiceChatController.instance.reset();
  });

  tearDown(() async {
    await AuthController.instance.signOut();
    AppRepositories.resetToDefault();
  });

  group('BATCH FIREBASE-1 — Auth flows, verification, errors, and password reset', () {
    test('Sign up sets display name, sends verification email without blocking, and uses UID as profile ID', () async {
      final ok = await AuthController.instance.signUp(
        fullName: 'Bilal Khan',
        email: 'bilal@camp.pk',
        phone: '+923001112222',
        password: 'StrongPass123!',
      );

      expect(ok, isTrue);
      expect(AuthController.instance.isAuthenticated, isTrue);
      final uid = AuthController.instance.currentUser!.id;
      expect(uid, isNotEmpty);
      expect(fakeAuth.currentUser?.displayName, 'Bilal Khan');
      expect(fakeAuth.verificationEmailsSent, contains(uid));

      // Profile stored under user's namespace with profile.id == uid
      await ProfileController.instance.flush();
      final savedProfile = await AppRepositories.instance.profileRepository.loadProfile();
      expect(savedProfile, isNotNull);
      expect(savedProfile!.id, uid);
      expect(savedProfile.fullName, 'Bilal Khan');
      expect(savedProfile.email, 'bilal@camp.pk');
      expect(savedProfile.phone, '+923001112222');
    });

    test('Friendly error messages map all Firebase Auth codes safely without revealing user existence', () async {
      // Wrong password and non-existent user must produce identical message
      expect(
        AuthController.mapAuthError(const AuthServiceException(code: 'wrong-password')),
        'Invalid email or password.',
      );
      expect(
        AuthController.mapAuthError(const AuthServiceException(code: 'user-not-found')),
        'Invalid email or password.',
      );
      expect(
        AuthController.mapAuthError(const AuthServiceException(code: 'invalid-credential')),
        'Invalid email or password.',
      );
      expect(
        AuthController.mapAuthError(const AuthServiceException(code: 'email-already-in-use')),
        'An account with this email already exists.',
      );
      expect(
        AuthController.mapAuthError(const AuthServiceException(code: 'weak-password')),
        contains('too weak'),
      );
      expect(
        AuthController.mapAuthError(const AuthServiceException(code: 'invalid-email')),
        'Please enter a valid email address.',
      );
      expect(
        AuthController.mapAuthError(const AuthServiceException(code: 'network-request-failed')),
        contains('No internet connection'),
      );
      expect(
        AuthController.mapAuthError(const AuthServiceException(code: 'too-many-requests')),
        contains('Too many attempts'),
      );
      expect(
        AuthController.mapAuthError(const AuthServiceException(code: 'requires-recent-login')),
        contains('sign in again'),
      );
      expect(
        AuthController.mapAuthError(const AuthServiceException(code: 'some-other-error')),
        'Something went wrong. Please try again.',
      );

      // Network error during sign-in surfaces friendly message
      fakeAuth.forcedErrorCode = 'network-request-failed';
      final ok = await AuthController.instance.signIn(
        riderIdOrEmail: 'rider@camp.pk',
        password: 'Password123!',
      );
      expect(ok, isFalse);
      expect(AuthController.instance.state.errorMessage, contains('No internet connection'));
    });

    test('requestPasswordReset calls AuthService.sendPasswordResetEmail and handles errors', () async {
      final invalid = await AuthController.instance.requestPasswordReset('not-an-email');
      expect(invalid, isFalse);
      expect(fakeAuth.passwordResetEmailsSent, isEmpty);

      final ok = await AuthController.instance.requestPasswordReset('Reset@Camp.pk');
      expect(ok, isTrue);
      expect(fakeAuth.passwordResetEmailsSent, ['reset@camp.pk']);

      fakeAuth.forcedErrorCode = 'too-many-requests';
      final throttled = await AuthController.instance.requestPasswordReset('reset@camp.pk');
      expect(throttled, isFalse);
      expect(AuthController.instance.state.errorMessage, contains('Too many attempts'));
    });

    test('changePassword handles requires-recent-login cleanly', () async {
      fakeAuth.seedAccount(
        email: 'reauth@camp.pk',
        password: 'OldPassword123!',
        displayName: 'Reauth Rider',
      );
      await AuthController.instance.signIn(
        riderIdOrEmail: 'reauth@camp.pk',
        password: 'OldPassword123!',
      );

      fakeAuth.forcedErrorCode = 'requires-recent-login';
      final res = await AuthController.instance.changePassword(
        currentPassword: 'OldPassword123!',
        newPassword: 'NewPassword456!',
        confirmPassword: 'NewPassword456!',
      );
      expect(res.success, isFalse);
      expect(res.errorField, ChangePasswordField.general);
      expect(res.errorMessage, contains('sign in again'));
    });
  });

  group('BATCH FIREBASE-1 — Per-user isolation, sign-out reset, adoption, and offline start', () {
    test('Sign out resets all singleton controllers in memory', () async {
      await AuthController.instance.signUp(
        fullName: 'Rider One',
        email: 'one@camp.pk',
        phone: '+923001234567',
        password: 'Password123!',
      );

      ActiveBikeController.instance.addBike(
        const Bike(
          id: 'bike-a',
          make: 'Yamaha',
          modelName: 'YBR125',
          modelYear: 2024,
          odometerKm: 1500,
        ),
        setActive: true,
      );
      PostRideReportController.instance.addReport(
        PostRideReport(
          id: 'rep-a',
          bikeId: 'bike-a',
          date: DateTime(2026, 6, 1),
          distanceKm: 45,
          terrainTags: const ['City'],
        ),
      );
      TripBudgetController.instance.setBudget(
        const TripBudget(tripName: 'North Trip', capAmount: 30000),
      );
      TripBudgetController.instance.addExpense(
        const Expense(
          id: 'exp-a',
          category: ExpenseCategory.fuel,
          title: 'Fuel',
          amount: 1500,
          trackingMode: ExpenseTrackingMode.manualEntry,
        ),
      );
      MechanicController.instance.addMechanic(
        const Mechanic(
          id: 'mech-a',
          name: 'Ustad Workshop',
          durationOrLocation: 'Lahore',
        ),
      );
      await ServiceVisitController.instance.addVisit(
        ServiceVisit(
          id: 'visit-a',
          dateTime: DateTime(2026, 7, 1),
          shopName: 'Ustad Workshop',
        ),
      );
      await VoiceChatController.instance.saveActiveMessage(
        userText: 'Fuel range?',
        assistantText: 'About 200 km.',
      );
      SettingsController.instance.setLanguage('Urdu');
      await AppRepositories.instance.flush();

      await AuthController.instance.signOut();

      expect(LocalStore.instance.userScope, isNull);
      expect(ActiveBikeController.instance.bikes, isEmpty);
      expect(PostRideReportController.instance.reports, isEmpty);
      expect(TripBudgetController.instance.expenses, isEmpty);
      expect(TripBudgetController.instance.budget.tripName, isEmpty);
      expect(ProfileController.instance.fullName, isEmpty);
      expect(MechanicController.instance.mechanics, isEmpty);
      expect(ServiceVisitController.instance.visits, isEmpty);
      expect(VoiceChatController.instance.conversations, isEmpty);
      expect(SettingsController.instance.language, 'English');
    });

    test('Two accounts on the same phone see completely separate bikes, rides, and finances', () async {
      // Account A signs up and adds data
      await AuthController.instance.signUp(
        fullName: 'Account A',
        email: 'a@camp.pk',
        phone: '+923001111111',
        password: 'Password123!',
      );
      ActiveBikeController.instance.addBike(
        const Bike(
          id: 'bike-user-a',
          make: 'Honda',
          modelName: 'CB150F',
          modelYear: 2024,
          odometerKm: 3200,
        ),
        setActive: true,
      );
      PostRideReportController.instance.addReport(
        PostRideReport(
          id: 'rep-user-a',
          bikeId: 'bike-user-a',
          date: DateTime(2026, 6, 10),
          distanceKm: 90,
          terrainTags: const ['Highway'],
        ),
      );
      TripBudgetController.instance.setBudget(
        const TripBudget(tripName: 'A Trip', capAmount: 20000),
      );
      TripBudgetController.instance.addExpense(
        const Expense(
          id: 'exp-user-a',
          category: ExpenseCategory.fuel,
          title: 'A Fuel',
          amount: 2500,
          trackingMode: ExpenseTrackingMode.manualEntry,
        ),
      );
      await AppRepositories.instance.flush();

      // Account A signs out -> Account B signs up
      await AuthController.instance.signOut();
      await AuthController.instance.signUp(
        fullName: 'Account B',
        email: 'b@camp.pk',
        phone: '+923002222222',
        password: 'Password123!',
      );

      // Account B must NOT see Account A's data
      expect(ActiveBikeController.instance.bikes, isEmpty);
      expect(PostRideReportController.instance.reports, isEmpty);
      expect(TripBudgetController.instance.expenses, isEmpty);
      expect(ProfileController.instance.fullName, 'Account B');

      // Account B adds its own bike
      ActiveBikeController.instance.addBike(
        const Bike(
          id: 'bike-user-b',
          make: 'Suzuki',
          modelName: 'GS150',
          modelYear: 2023,
          odometerKm: 800,
        ),
        setActive: true,
      );
      await AppRepositories.instance.flush();

      // Switch back to Account A -> Account A sees ONLY its own data
      await AuthController.instance.signOut();
      await AuthController.instance.signIn(
        riderIdOrEmail: 'a@camp.pk',
        password: 'Password123!',
      );

      expect(ActiveBikeController.instance.bikes.length, 1);
      expect(ActiveBikeController.instance.bikes.first.id, 'bike-user-a');
      expect(PostRideReportController.instance.reports.length, 1);
      expect(PostRideReportController.instance.reports.first.id, 'rep-user-a');
      expect(TripBudgetController.instance.expenses.length, 1);
      expect(TripBudgetController.instance.expenses.first.id, 'exp-user-a');
      expect(ProfileController.instance.fullName, 'Account A');
    });

    test('Legacy unscoped data is adopted once by the first account; later accounts start empty', () async {
      // Seed pre-Firebase unscoped data and legacy auth keys directly in SharedPreferences
      final prefs = await LocalStore.instance.prefs;
      await prefs.setString('camp_accounts', '[{"id":"old-acc"}]');
      await prefs.setString('camp_current_account_id', '"old-acc"');
      await LocalStore.instance.writeJson(LocalStore.keyBikes, [
        const Bike(
          id: 'legacy-bike-1',
          make: 'Honda',
          modelName: 'CG125',
          modelYear: 2022,
          odometerKm: 12000,
        ).toJson(),
      ]);
      await LocalStore.instance.writeString(LocalStore.keyActiveBikeId, 'legacy-bike-1');
      await LocalStore.instance.flush();

      // First account signs in -> adopts legacy bike & removes legacy auth keys
      await AuthController.instance.signUp(
        fullName: 'First Adopter',
        email: 'first@camp.pk',
        phone: '+923003333333',
        password: 'Password123!',
      );

      expect(ActiveBikeController.instance.bikes.length, 1);
      expect(ActiveBikeController.instance.bikes.first.id, 'legacy-bike-1');
      expect(prefs.containsKey('camp_accounts'), isFalse);
      expect(prefs.containsKey('camp_current_account_id'), isFalse);
      expect(prefs.containsKey(LocalStore.keyBikes), isFalse);
      expect(prefs.getBool(LocalStore.keyLegacyDataAdopted), isTrue);

      // Second account signs in -> starts empty (adoption does not run again)
      await AuthController.instance.signOut();
      await AuthController.instance.signUp(
        fullName: 'Second Rider',
        email: 'second@camp.pk',
        phone: '+923004444444',
        password: 'Password123!',
      );

      expect(ActiveBikeController.instance.bikes, isEmpty);
    });

    test('Offline start with existing Firebase session opens authenticated with user data', () async {
      // Simulate user already signed in and saved data in their namespace
      final seeded = fakeAuth.seedAccount(
        uid: 'uid-offline-1',
        email: 'offline@camp.pk',
        password: 'Password123!',
        displayName: 'Offline Rider',
        signedIn: true,
      );
      LocalStore.instance.setUserScope(seeded.uid);
      await AppRepositories.instance.bikeRepository.saveBikes([
        const Bike(
          id: 'bike-offline',
          make: 'Kawasaki',
          modelName: 'KLX230',
          modelYear: 2025,
          odometerKm: 400,
        ),
      ]);
      await AppRepositories.instance.flush();

      // Simulate cold app restart while offline (network calls would fail)
      LocalStore.instance.setUserScope(null);
      ActiveBikeController.instance.reset();
      fakeAuth.forcedErrorCode = 'network-request-failed';
      fakeAuth.stickyError = true;

      final freshAuth = AuthController(authService: fakeAuth);
      AuthController.instance = freshAuth;
      await freshAuth.load();

      expect(freshAuth.isAuthenticated, isTrue);
      expect(freshAuth.currentUser?.id, 'uid-offline-1');
      expect(ActiveBikeController.instance.bikes.length, 1);
      expect(ActiveBikeController.instance.bikes.first.id, 'bike-offline');
    });

    test('Deprecated local account files and PasswordHasher are removed from lib/', () {
      expect(File('lib/core/data/account_model.dart').existsSync(), isFalse);
      expect(File('lib/core/data/account_repository.dart').existsSync(), isFalse);
      expect(File('lib/core/data/account_repository_local.dart').existsSync(), isFalse);
      expect(File('lib/core/data/password_hasher.dart').existsSync(), isFalse);

      final forbidden = [
        'AccountRepository',
        'AccountModel',
        'PasswordHasher',
        'accountRepository',
      ];
      final dartFiles = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'));

      for (final file in dartFiles) {
        final content = file.readAsStringSync();
        for (final token in forbidden) {
          expect(
            content.contains(token),
            isFalse,
            reason: 'Found removed local-auth symbol "$token" in ${file.path}',
          );
        }
      }
    });
  });
}

