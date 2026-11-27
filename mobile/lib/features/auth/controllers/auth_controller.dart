import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/data/app_repositories.dart';
import '../../../core/storage/local_store.dart';
import '../../../core/sync/cloud_sync_service.dart';
import '../../dashboard/controllers/profile_controller.dart';
import '../../garage/controllers/active_bike_controller.dart';
import '../../garage/services/fuel_tracker_service.dart';
import '../../maintenance/controllers/maintenance_controller.dart';
import '../../maintenance/controllers/post_ride_report_controller.dart';
import '../../maintenance/controllers/service_visit_controller.dart';
import '../../maintenance/controllers/trip_budget_controller.dart';
import '../../mechanics/controllers/mechanic_controller.dart';
import '../../settings/controllers/settings_controller.dart';
import '../../voice_copilot/controllers/voice_chat_controller.dart';
import '../domain/auth_service.dart';
import '../domain/auth_state.dart';
import '../domain/firebase_auth_service.dart';
import '../domain/user_model.dart';

/// Controller handling Rider Authentication, Firebase Auth sessions, and
/// per-user local data isolation.
///
/// Uses [AuthService] ([FirebaseAuthService] in production, swappable fake in
/// tests). Never logs or prints passwords, tokens, or full email addresses.
class AuthController extends ChangeNotifier {
  AuthController({AuthService? authService}) : _authServiceOverride = authService;

  static AuthController instance = AuthController();

  AuthService? _authServiceOverride;
  AuthService get _authService =>
      _authServiceOverride ??= FirebaseAuthService();

  /// Replaces the backing [AuthService] (e.g. injecting a fake in tests).
  set authService(AuthService service) => _authServiceOverride = service;

  AuthState _state = const AuthState();
  AuthState get state => _state;

  RiderUser? get currentUser => _state.currentUser;
  bool get isAuthenticated => _state.isAuthenticated;
  bool get isLoading => _state.isLoading;

  /// Restores any persisted Firebase Auth session (works offline via cached
  /// Firebase credentials), scopes [LocalStore] to the signed-in user's UID,
  /// adopts any pre-Firebase unscoped data once, and loads all user-scoped
  /// controllers.
  Future<void> load([AuthService? service]) async {
    if (service != null) {
      _authServiceOverride = service;
    }

    try {
      await LocalStore.instance.cleanupLegacyAuthKeys();
    } catch (_) {}

    AuthUser? authUser;
    try {
      authUser = _authService.currentUser;
    } catch (_) {
      authUser = null;
    }

    if (authUser != null) {
      await _activateUserSession(authUser);
      return;
    }

    LocalStore.instance.setUserScope(null);
    _resetUserControllers();
    _state = const AuthState(status: AuthStatus.unauthenticated);
    notifyListeners();
  }

  /// Display name of the active rider, or empty string if not signed in.
  String get riderDisplayName {
    final name = currentUser?.name.trim();
    if (name != null && name.isNotEmpty) return name;
    return '';
  }

  /// First name of the active rider for headers, avatars, and welcome banners.
  String get riderFirstName {
    final name = riderDisplayName;
    if (name.isEmpty) return '';
    if (name.contains(' ')) return name.split(' ').first;
    return name;
  }

  /// Calculates password strength from 0 (empty) to 4 (maximum)
  /// based on length, digits, symbols, and mixed casing.
  int calculateStrength(String password) {
    if (password.isEmpty) return 0;
    int strength = 0;
    if (password.length >= 8) strength++;
    if (password.length >= 12) strength++;
    if (RegExp(r'[0-9]').hasMatch(password) ||
        RegExp(r'[!@#\$%^&*(),.?":{}|<>]').hasMatch(password)) {
      strength++;
    }
    if (RegExp(r'[A-Z]').hasMatch(password) &&
        RegExp(r'[a-z]').hasMatch(password)) {
      strength++;
    }
    return strength.clamp(1, 4);
  }

  /// Maps [AuthServiceException] codes into friendly, privacy-safe messages.
  ///
  /// Intentionally combines wrong-password and user-not-found into a single
  /// message so sign-in never reveals whether an email is registered.
  static String mapAuthError(AuthServiceException e) {
    switch (e.code) {
      case 'invalid-credential':
      case 'wrong-password':
      case 'user-not-found':
      case 'INVALID_LOGIN_CREDENTIALS':
        return 'Invalid email or password.';
      case 'email-already-in-use':
        return 'An account with this email already exists.';
      case 'weak-password':
        return 'Password is too weak. Use at least 8 characters with letters and numbers.';
      case 'invalid-email':
        return 'Please enter a valid email address.';
      case 'network-request-failed':
        return 'No internet connection. Please check your network and try again.';
      case 'too-many-requests':
        return 'Too many attempts. Please wait a moment and try again.';
      case 'requires-recent-login':
        return 'For your security, please sign in again before changing your password.';
      case 'user-disabled':
        return 'This account has been disabled.';
      default:
        return 'Something went wrong. Please try again.';
    }
  }

  /// Authenticates an existing rider via Firebase Auth using [riderIdOrEmail]
  /// and [password], then scopes local storage and loads that user's data.
  Future<bool> signIn({
    required String riderIdOrEmail,
    required String password,
  }) async {
    final cleanEmail = riderIdOrEmail.trim().toLowerCase();
    final cleanPassword = password;

    if (cleanEmail.isEmpty || cleanPassword.isEmpty) {
      _state = _state.copyWith(
        status: AuthStatus.error,
        errorMessage: 'Please enter your email and password.',
      );
      notifyListeners();
      return false;
    }

    _state = _state.copyWith(
      status: AuthStatus.authenticating,
      errorMessage: null,
    );
    notifyListeners();

    try {
      final authUser = await _authService.signIn(
        email: cleanEmail,
        password: cleanPassword,
      );
      await _activateUserSession(authUser);
      return true;
    } on AuthServiceException catch (e) {
      _state = _state.copyWith(
        status: AuthStatus.error,
        errorMessage: mapAuthError(e),
      );
      notifyListeners();
      return false;
    } catch (_) {
      _state = _state.copyWith(
        status: AuthStatus.error,
        errorMessage: 'Something went wrong. Please try again.',
      );
      notifyListeners();
      return false;
    }
  }

  /// Registers a new rider account via Firebase Auth, saves [fullName] as the
  /// Firebase display name, triggers a best-effort verification email without
  /// blocking sign-up, and initializes the user's isolated profile and data.
  Future<bool> signUp({
    required String fullName,
    required String email,
    required String phone,
    required String password,
  }) async {
    final cleanName = fullName.trim();
    final cleanEmail = email.trim().toLowerCase();
    final cleanPhone = phone.trim();
    final cleanPassword = password;

    if (cleanName.isEmpty) {
      _state = _state.copyWith(
        status: AuthStatus.error,
        errorMessage: 'Full name is required.',
      );
      notifyListeners();
      return false;
    }

    final emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
    if (!emailRegex.hasMatch(cleanEmail)) {
      _state = _state.copyWith(
        status: AuthStatus.error,
        errorMessage: 'Please enter a valid email address.',
      );
      notifyListeners();
      return false;
    }

    if (cleanPhone.isEmpty) {
      _state = _state.copyWith(
        status: AuthStatus.error,
        errorMessage: 'Phone number is required.',
      );
      notifyListeners();
      return false;
    }

    if (cleanPassword.length < 8) {
      _state = _state.copyWith(
        status: AuthStatus.error,
        errorMessage: 'Password must be at least 8 characters.',
      );
      notifyListeners();
      return false;
    }

    _state = _state.copyWith(
      status: AuthStatus.authenticating,
      errorMessage: null,
    );
    notifyListeners();

    try {
      final authUser = await _authService.signUp(
        email: cleanEmail,
        password: cleanPassword,
        displayName: cleanName,
      );

      // Send verification email without blocking access to the app.
      unawaited(_authService.sendEmailVerification());

      await _activateUserSession(
        authUser,
        nameOverride: cleanName,
        phoneOverride: cleanPhone,
      );
      return true;
    } on AuthServiceException catch (e) {
      _state = _state.copyWith(
        status: AuthStatus.error,
        errorMessage: mapAuthError(e),
      );
      notifyListeners();
      return false;
    } catch (_) {
      _state = _state.copyWith(
        status: AuthStatus.error,
        errorMessage: 'Something went wrong. Please try again.',
      );
      notifyListeners();
      return false;
    }
  }

  /// Sends a Firebase password reset email to [email].
  Future<bool> requestPasswordReset(String email) async {
    final cleanEmail = email.trim().toLowerCase();
    final emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
    if (cleanEmail.isEmpty || !emailRegex.hasMatch(cleanEmail)) {
      _state = _state.copyWith(
        status: AuthStatus.error,
        errorMessage: 'Please enter a valid email address.',
      );
      notifyListeners();
      return false;
    }

    _state = _state.copyWith(
      status: AuthStatus.authenticating,
      errorMessage: null,
    );
    notifyListeners();

    try {
      await _authService.sendPasswordResetEmail(cleanEmail);
      _state = _state.copyWith(
        status: AuthStatus.unauthenticated,
        errorMessage: null,
      );
      notifyListeners();
      return true;
    } on AuthServiceException catch (e) {
      // Do not reveal whether an account exists on user-not-found.
      if (e.code == 'user-not-found') {
        _state = _state.copyWith(
          status: AuthStatus.unauthenticated,
          errorMessage: null,
        );
        notifyListeners();
        return true;
      }
      _state = _state.copyWith(
        status: AuthStatus.error,
        errorMessage: mapAuthError(e),
      );
      notifyListeners();
      return false;
    } catch (_) {
      _state = _state.copyWith(
        status: AuthStatus.error,
        errorMessage: 'Something went wrong. Please try again.',
      );
      notifyListeners();
      return false;
    }
  }

  /// Signs out the active rider session, flushes pending writes, clears the
  /// active user storage scope, and resets all in-memory controllers so another
  /// account cannot see this rider's data.
  Future<void> signOut() async {
    try {
      if (FuelTrackerService.instance.isRiding) {
        await FuelTrackerService.instance.stopRide();
      }
    } catch (_) {}

    try {
      await CloudSyncService.instance.stopSession();
    } catch (_) {}

    try {
      await AppRepositories.instance.flush();
    } catch (_) {}

    try {
      await _authService.signOut();
    } catch (_) {}

    LocalStore.instance.setUserScope(null);
    _resetUserControllers();
    _state = const AuthState(status: AuthStatus.unauthenticated);
    notifyListeners();
  }

  /// Changes the password for the currently signed-in rider account via
  /// Firebase Auth re-authentication + `updatePassword`.
  Future<ChangePasswordResult> changePassword({
    required String currentPassword,
    required String newPassword,
    required String confirmPassword,
  }) async {
    if (currentUser == null) {
      return const ChangePasswordResult(
        success: false,
        errorMessage: 'No active account found. Please sign in again.',
        errorField: ChangePasswordField.general,
      );
    }

    // 1. Current password must be provided
    if (currentPassword.isEmpty) {
      return const ChangePasswordResult(
        success: false,
        errorMessage: 'Current password is incorrect.',
        errorField: ChangePasswordField.current,
      );
    }

    // 2. New password must be at least 8 characters
    if (newPassword.length < 8) {
      return const ChangePasswordResult(
        success: false,
        errorMessage: 'Use at least 8 characters.',
        errorField: ChangePasswordField.newPassword,
      );
    }

    // 3. New password must differ from current password
    if (newPassword == currentPassword) {
      return const ChangePasswordResult(
        success: false,
        errorMessage: 'New password must be different.',
        errorField: ChangePasswordField.newPassword,
      );
    }

    // 4. Confirm password must match new password
    if (confirmPassword != newPassword) {
      return const ChangePasswordResult(
        success: false,
        errorMessage: 'Passwords do not match.',
        errorField: ChangePasswordField.confirm,
      );
    }

    // 5. Re-authenticate with Firebase and update password
    try {
      await _authService.changePassword(
        currentPassword: currentPassword,
        newPassword: newPassword,
      );
      return const ChangePasswordResult(success: true);
    } on AuthServiceException catch (e) {
      if (e.code == 'wrong-password' ||
          e.code == 'invalid-credential' ||
          e.code == 'INVALID_LOGIN_CREDENTIALS') {
        return const ChangePasswordResult(
          success: false,
          errorMessage: 'Current password is incorrect.',
          errorField: ChangePasswordField.current,
        );
      }
      if (e.code == 'weak-password') {
        return ChangePasswordResult(
          success: false,
          errorMessage: mapAuthError(e),
          errorField: ChangePasswordField.newPassword,
        );
      }
      return ChangePasswordResult(
        success: false,
        errorMessage: mapAuthError(e),
        errorField: ChangePasswordField.general,
      );
    } catch (_) {
      return const ChangePasswordResult(
        success: false,
        errorMessage: 'Something went wrong. Please try again.',
        errorField: ChangePasswordField.general,
      );
    }
  }

  /// Activates the local per-user storage namespace for [authUser], adopts any
  /// pre-Firebase unscoped data once, loads all user-scoped controllers, and
  /// syncs the rider's profile with their Firebase UID, name, email, and phone.
  Future<void> _activateUserSession(
    AuthUser authUser, {
    String? nameOverride,
    String? phoneOverride,
  }) async {
    // 1. Adopt any pre-Firebase unscoped data once into this user's namespace.
    try {
      await LocalStore.instance.adoptLegacyDataForUser(authUser.uid);
    } catch (_) {}

    // 2. Scope LocalStore to this user's UID and clear stale in-memory state.
    LocalStore.instance.setUserScope(authUser.uid);
    _resetUserControllers();

    // 3. Load all per-user controllers from this user's namespace.
    final repos = AppRepositories.instance;
    try {
      await ActiveBikeController.instance.load(repos.bikeRepository);
    } catch (_) {}
    try {
      await SettingsController.instance.load(repos.settingsRepository);
    } catch (_) {}
    try {
      await PostRideReportController.instance.load(repos.rideReportRepository);
    } catch (_) {}
    try {
      await TripBudgetController.instance.load(repos.financeRepository);
    } catch (_) {}
    try {
      await ProfileController.instance.load(repos.profileRepository);
    } catch (_) {}
    try {
      await MechanicController.instance.load(repos.mechanicRepository);
    } catch (_) {}
    try {
      await ServiceVisitController.instance.load(repos.serviceVisitRepository);
    } catch (_) {}
    try {
      await MaintenanceController.instance.loadMaintenanceItems();
    } catch (_) {}
    try {
      await VoiceChatController.instance.load();
    } catch (_) {}
    try {
      if (await repos.bikeRepository.isFirstRun()) {
        await repos.bikeRepository.markFirstRunCompleted();
      }
    } catch (_) {}

    // 4. On explicit sign-up (where nameOverride/phoneOverride are provided) or
    // when no local profile exists yet, seed ProfileController before cloud sync.
    // On sign-in / app start, run cloud sync first so a remote profile on another
    // phone is pulled before filling any missing profile fields.
    final bool isExplicitSignUp =
        (nameOverride != null && nameOverride.trim().isNotEmpty) ||
            (phoneOverride != null && phoneOverride.trim().isNotEmpty);

    if (isExplicitSignUp || !CloudSyncService.instance.isConfigured) {
      await _syncProfileWithAuthUser(
        authUser,
        nameOverride: nameOverride,
        phoneOverride: phoneOverride,
      );
      try {
        await CloudSyncService.instance.startSession(authUser.uid);
      } catch (_) {}
    } else {
      try {
        await CloudSyncService.instance.startSession(authUser.uid);
      } catch (_) {}
      final existingProfile =
          await LocalStore.instance.readJson(LocalStore.keyProfile);
      if (existingProfile == null) {
        ProfileController.instance.setAuthIdentityInMemory(
          id: authUser.uid,
          fullName: authUser.displayName,
          email: authUser.email,
          phone: authUser.phoneNumber,
        );
      } else {
        ProfileController.instance.setAuthIdentityInMemory(id: authUser.uid);
      }
    }

    final resolvedName = (nameOverride != null && nameOverride.trim().isNotEmpty)
        ? nameOverride.trim()
        : (ProfileController.instance.fullName.trim().isNotEmpty
            ? ProfileController.instance.fullName.trim()
            : authUser.displayName.trim());
    final resolvedPhone =
        (phoneOverride != null && phoneOverride.trim().isNotEmpty)
            ? phoneOverride.trim()
            : (ProfileController.instance.phone.trim().isNotEmpty
                ? ProfileController.instance.phone.trim()
                : authUser.phoneNumber.trim());

    final rider = RiderUser.fromAuthUser(
      authUser,
      nameOverride: resolvedName,
      phoneOverride: resolvedPhone,
    );
    _state = AuthState(
      status: AuthStatus.authenticated,
      currentUser: rider,
      errorMessage: null,
    );

    notifyListeners();
  }

  Future<void> _syncProfileWithAuthUser(
    AuthUser authUser, {
    String? nameOverride,
    String? phoneOverride,
  }) async {
    final currentProfileName = ProfileController.instance.fullName.trim();
    final currentProfilePhone = ProfileController.instance.phone.trim();

    final resolvedName = (nameOverride != null && nameOverride.trim().isNotEmpty)
        ? nameOverride.trim()
        : (currentProfileName.isNotEmpty
            ? currentProfileName
            : authUser.displayName.trim());
    final resolvedPhone =
        (phoneOverride != null && phoneOverride.trim().isNotEmpty)
            ? phoneOverride.trim()
            : (currentProfilePhone.isNotEmpty
                ? currentProfilePhone
                : authUser.phoneNumber.trim());

    try {
      await ProfileController.instance.updateProfile(
        id: authUser.uid,
        fullName: resolvedName.isNotEmpty ? resolvedName : null,
        email: authUser.email.isNotEmpty ? authUser.email : null,
        phone: resolvedPhone.isNotEmpty ? resolvedPhone : null,
      );
    } catch (_) {}
  }

  /// Resets every singleton controller holding user data in memory.
  void _resetUserControllers() {
    ActiveBikeController.instance.reset();
    PostRideReportController.instance.reset();
    TripBudgetController.instance.reset();
    ProfileController.instance.reset();
    SettingsController.instance.reset();
    MechanicController.instance.reset();
    MaintenanceController.instance.reset();
    ServiceVisitController.instance.reset();
    VoiceChatController.instance.reset();
  }
}

/// Identifies the field associated with a change password error.
enum ChangePasswordField {
  current,
  newPassword,
  confirm,
  general,
}

/// Result object returned by [AuthController.changePassword].
class ChangePasswordResult {
  const ChangePasswordResult({
    required this.success,
    this.errorMessage,
    this.errorField,
  });

  final bool success;
  final String? errorMessage;
  final ChangePasswordField? errorField;
}
