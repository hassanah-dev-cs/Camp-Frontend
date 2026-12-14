import 'package:camp/core/data/app_repositories.dart';
import 'package:camp/core/data/profile_repository_local.dart';
import 'package:camp/core/storage/local_store.dart';
import 'package:camp/features/auth/controllers/auth_controller.dart';
import 'package:camp/features/auth/presentation/widgets/password_strength_indicator.dart';
import 'package:camp/features/dashboard/controllers/profile_controller.dart';
import 'package:camp/features/dashboard/presentation/screens/edit_profile_screen.dart';
import 'package:camp/features/dashboard/presentation/screens/profile_screen.dart';
import 'package:camp/features/dashboard/presentation/widgets/change_password_sheet.dart';
import 'package:camp/features/garage/controllers/active_bike_controller.dart';
import 'package:camp/features/maintenance/controllers/post_ride_report_controller.dart';
import 'package:camp/features/settings/controllers/settings_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_auth_service.dart';
import 'helpers/fake_ride_report_repository.dart';

void main() {
  late FakeAuthService fakeAuth;
  late ProfileRepositoryLocal profileRepo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    LocalStore.instance.resetForTesting(prefs);

    fakeAuth = FakeAuthService();
    profileRepo = ProfileRepositoryLocal(LocalStore.instance);

    AppRepositories.resetWith(profileRepository: profileRepo);
    AuthController.instance = AuthController(authService: fakeAuth);

    SettingsController.instance.reset();
    ActiveBikeController.instance.reset();
    PostRideReportController.instance =
        PostRideReportController(repository: FakeRideReportRepository());
    ProfileController.instance.resetForTesting();
    await AuthController.instance.signOut();
  });

  tearDown(() async {
    ActiveBikeController.instance.reset();
    PostRideReportController.instance =
        PostRideReportController(repository: FakeRideReportRepository());
    await AuthController.instance.signOut();
    AppRepositories.resetToDefault();
  });

  group('Batch H-2: Change Password Controller & Security Validation', () {
    test('Wrong current password is rejected and stored password remains unchanged', () async {
      fakeAuth.seedAccount(
        uid: 'uid-test-1',
        email: 'alex.rider@example.com',
        password: 'CurrentPass123!',
        displayName: 'Alex Rider',
        phoneNumber: '+1 555-0100',
      );

      final signedIn = await AuthController.instance.signIn(
        riderIdOrEmail: 'alex.rider@example.com',
        password: 'CurrentPass123!',
      );
      expect(signedIn, isTrue);

      final result = await AuthController.instance.changePassword(
        currentPassword: 'WrongPassword999!',
        newPassword: 'BrandNewPassword123!',
        confirmPassword: 'BrandNewPassword123!',
      );

      expect(result.success, isFalse);
      expect(result.errorMessage, equals('Current password is incorrect.'));
      expect(result.errorField, equals(ChangePasswordField.current));
      expect(
        fakeAuth.verifyPasswordForTest('alex.rider@example.com', 'CurrentPass123!'),
        isTrue,
      );
    });

    test('Short password, same-as-current and mismatched confirm each show their error', () async {
      fakeAuth.seedAccount(
        uid: 'uid-test-2',
        email: 'jordan@trail.org',
        password: 'CurrentPass123!',
        displayName: 'Jordan Trail',
        phoneNumber: '+1 555-0200',
      );

      await AuthController.instance.signIn(
        riderIdOrEmail: 'jordan@trail.org',
        password: 'CurrentPass123!',
      );

      // A. Short new password (< 8 chars)
      final shortRes = await AuthController.instance.changePassword(
        currentPassword: 'CurrentPass123!',
        newPassword: 'Short1!',
        confirmPassword: 'Short1!',
      );
      expect(shortRes.success, isFalse);
      expect(shortRes.errorMessage, equals('Use at least 8 characters.'));
      expect(shortRes.errorField, equals(ChangePasswordField.newPassword));

      // B. Same as current password
      final sameRes = await AuthController.instance.changePassword(
        currentPassword: 'CurrentPass123!',
        newPassword: 'CurrentPass123!',
        confirmPassword: 'CurrentPass123!',
      );
      expect(sameRes.success, isFalse);
      expect(sameRes.errorMessage, equals('New password must be different.'));
      expect(sameRes.errorField, equals(ChangePasswordField.newPassword));

      // C. Mismatched confirm password
      final mismatchRes = await AuthController.instance.changePassword(
        currentPassword: 'CurrentPass123!',
        newPassword: 'ValidNewPass123!',
        confirmPassword: 'DifferentPass456!',
      );
      expect(mismatchRes.success, isFalse);
      expect(mismatchRes.errorMessage, equals('Passwords do not match.'));
      expect(mismatchRes.errorField, equals(ChangePasswordField.confirm));

      expect(
        fakeAuth.verifyPasswordForTest('jordan@trail.org', 'CurrentPass123!'),
        isTrue,
      );
    });

    test('Success: old password no longer signs in, new password does, session stays signed in', () async {
      fakeAuth.seedAccount(
        uid: 'uid-test-3',
        email: 'casey@camp.cc',
        password: 'OldPassWord123!',
        displayName: 'Casey Explorer',
        phoneNumber: '+1 555-0300',
      );

      await AuthController.instance.signIn(
        riderIdOrEmail: 'casey@camp.cc',
        password: 'OldPassWord123!',
      );
      expect(AuthController.instance.isAuthenticated, isTrue);

      final successResult = await AuthController.instance.changePassword(
        currentPassword: 'OldPassWord123!',
        newPassword: 'BrandNewSecurePass2026!',
        confirmPassword: 'BrandNewSecurePass2026!',
      );
      expect(successResult.success, isTrue);
      expect(successResult.errorMessage, isNull);
      expect(AuthController.instance.isAuthenticated, isTrue);

      // Verify old password fails to sign in
      await AuthController.instance.signOut();
      final oldSignIn = await AuthController.instance.signIn(
        riderIdOrEmail: 'casey@camp.cc',
        password: 'OldPassWord123!',
      );
      expect(oldSignIn, isFalse);
      expect(AuthController.instance.state.errorMessage, equals('Invalid email or password.'));

      // Verify new password successfully signs in
      final newSignIn = await AuthController.instance.signIn(
        riderIdOrEmail: 'casey@camp.cc',
        password: 'BrandNewSecurePass2026!',
      );
      expect(newSignIn, isTrue);
      expect(AuthController.instance.isAuthenticated, isTrue);
      expect(AuthController.instance.currentUser?.name, equals('Casey Explorer'));
    });
  });

  group('Batch H-2: UI & Screen Contract Tests', () {
    testWidgets('Change password and Linked account rows are absent from main ProfileScreen', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: ProfileScreen()),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Change password'), findsNothing);
      expect(find.text('Change Password'), findsNothing);
      expect(find.text('Linked account'), findsNothing);
      expect(find.text('CAMP account'), findsNothing);
    });

    testWidgets('EditProfileScreen renders Change password and Linked account with signed-in email', (tester) async {
      await tester.runAsync(() async {
        fakeAuth.seedAccount(
          uid: 'uid-ui-1',
          email: 'taylor@campmotorider.com',
          password: 'Pass12345!',
          displayName: 'Taylor Ride',
          phoneNumber: '+1 555-0400',
        );
        await AuthController.instance.signIn(
          riderIdOrEmail: 'taylor@campmotorider.com',
          password: 'Pass12345!',
        );
      });

      await tester.pumpWidget(
        const MaterialApp(home: EditProfileScreen()),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Change password'), findsOneWidget);
      expect(find.text('Linked account'), findsOneWidget);
      expect(find.text('CAMP account'), findsOneWidget);
      expect(find.text('taylor@campmotorider.com'), findsWidgets);
    });

    testWidgets('EditProfileScreen Change password row opens ChangePasswordSheet modal bottom sheet', (tester) async {
      tester.view.physicalSize = const Size(1080, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: EditProfileScreen())),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final changePasswordRow = find.byKey(const Key('change_password_row'));
      expect(changePasswordRow, findsOneWidget);

      await tester.ensureVisible(changePasswordRow);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(changePasswordRow);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(ChangePasswordSheet), findsOneWidget);
    });

    testWidgets('ChangePasswordSheet renders three fields, visibility toggles, strength indicator, and validates errors', (tester) async {
      await tester.runAsync(() async {
        fakeAuth.seedAccount(
          uid: 'uid-sheet-1',
          email: 'morgan@camp.cc',
          password: 'CurrentSecret#1',
          displayName: 'Morgan Pilot',
          phoneNumber: '+1 555-0500',
        );
        await AuthController.instance.signIn(
          riderIdOrEmail: 'morgan@camp.cc',
          password: 'CurrentSecret#1',
        );
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ChangePasswordSheet(),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('CURRENT PASSWORD'), findsOneWidget);
      expect(find.text('NEW PASSWORD'), findsOneWidget);
      expect(find.text('CONFIRM NEW PASSWORD'), findsOneWidget);
      expect(find.byType(PasswordStrengthIndicator), findsOneWidget);

      final submitBtn = find.byKey(const Key('change_password_submit_button'));
      expect(submitBtn, findsOneWidget);

      final textFields = find.byType(TextField);
      expect(textFields, findsNWidgets(3));

      // A. Submit with wrong current password
      await tester.enterText(textFields.at(0), 'IncorrectCurrent#1');
      await tester.enterText(textFields.at(1), 'BrandNewPass2026!');
      await tester.enterText(textFields.at(2), 'BrandNewPass2026!');
      await tester.runAsync(() async {
        await tester.tap(submitBtn);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.text('Current password is incorrect.'), findsOneWidget);

      // B. Submit with short new password (< 8 chars)
      await tester.enterText(textFields.at(0), 'CurrentSecret#1');
      await tester.enterText(textFields.at(1), 'Short1!');
      await tester.enterText(textFields.at(2), 'Short1!');
      await tester.runAsync(() async {
        await tester.tap(submitBtn);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.text('Use at least 8 characters.'), findsOneWidget);

      // C. Submit with new password same as current
      await tester.enterText(textFields.at(0), 'CurrentSecret#1');
      await tester.enterText(textFields.at(1), 'CurrentSecret#1');
      await tester.enterText(textFields.at(2), 'CurrentSecret#1');
      await tester.runAsync(() async {
        await tester.tap(submitBtn);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.text('New password must be different.'), findsOneWidget);

      // D. Submit with confirm mismatch
      await tester.enterText(textFields.at(0), 'CurrentSecret#1');
      await tester.enterText(textFields.at(1), 'BrandNewPass2026!');
      await tester.enterText(textFields.at(2), 'DifferentConfirm2026!');
      await tester.runAsync(() async {
        await tester.tap(submitBtn);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.text('Passwords do not match.'), findsOneWidget);

      // E. Submit valid password change
      await tester.enterText(textFields.at(0), 'CurrentSecret#1');
      await tester.enterText(textFields.at(1), 'BrandNewPass2026!');
      await tester.enterText(textFields.at(2), 'BrandNewPass2026!');
      await tester.runAsync(() async {
        await tester.tap(submitBtn);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();

      expect(
        fakeAuth.verifyPasswordForTest('morgan@camp.cc', 'BrandNewPass2026!'),
        isTrue,
      );
    });
  });
}
