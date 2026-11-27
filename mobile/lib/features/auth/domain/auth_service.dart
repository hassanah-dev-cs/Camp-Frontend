import 'package:flutter/foundation.dart';

/// Authenticated user snapshot returned by [AuthService].
///
/// Decouples [AuthController] and the rest of the app from Firebase SDK types
/// so unit and widget tests can inject a fake [AuthService] without starting
/// Firebase.
@immutable
class AuthUser {
  const AuthUser({
    required this.uid,
    required this.email,
    this.displayName = '',
    this.phoneNumber = '',
    this.emailVerified = false,
    this.createdAt,
  });

  /// Stable unique user identifier (Firebase Auth UID).
  final String uid;

  /// Normalized email address associated with the account.
  final String email;

  /// Display name saved on the auth account (may be empty).
  final String displayName;

  /// Phone number saved on the auth account, if any.
  final String phoneNumber;

  /// Whether the user's email address has been verified.
  final bool emailVerified;

  /// Timestamp when the account was created, if available.
  final DateTime? createdAt;
}

/// Typed authentication failure thrown by [AuthService] implementations.
///
/// [code] uses standard Firebase Auth error codes (e.g. `invalid-credential`,
/// `email-already-in-use`, `weak-password`, `invalid-email`,
/// `network-request-failed`, `too-many-requests`, `requires-recent-login`)
/// so [AuthController] can map them to friendly, safe rider messages.
class AuthServiceException implements Exception {
  const AuthServiceException({
    required this.code,
    this.message,
  });

  final String code;
  final String? message;

  @override
  String toString() => 'AuthServiceException(code: $code)';
}

/// Abstraction over the authentication backend (Firebase Auth in production,
/// fake in-memory implementation in automated tests).
abstract class AuthService {
  /// Currently signed-in user from the persisted session, or `null` if none.
  /// Works offline using Firebase Auth's locally cached session.
  AuthUser? get currentUser;

  /// Creates a new account with [email] and [password] and stores [displayName]
  /// on the auth user profile.
  Future<AuthUser> signUp({
    required String email,
    required String password,
    required String displayName,
  });

  /// Signs in an existing account with [email] and [password].
  Future<AuthUser> signIn({
    required String email,
    required String password,
  });

  /// Signs out the current user session.
  Future<void> signOut();

  /// Sends a password reset email to [email].
  Future<void> sendPasswordResetEmail(String email);

  /// Sends an email verification link to the currently signed-in user.
  /// Best-effort: sign-up does not block on verification.
  Future<void> sendEmailVerification();

  /// Re-authenticates the current user with [currentPassword] and updates
  /// their password to [newPassword].
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  });
}

