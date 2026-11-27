import 'package:firebase_auth/firebase_auth.dart' as fb;

import 'auth_service.dart';

/// Production [AuthService] backed by Firebase Authentication (email/password).
///
/// Never logs or prints passwords, tokens, or full email addresses.
class FirebaseAuthService implements AuthService {
  FirebaseAuthService([fb.FirebaseAuth? auth]) : _explicitAuth = auth;

  final fb.FirebaseAuth? _explicitAuth;
  fb.FirebaseAuth get _auth => _explicitAuth ?? fb.FirebaseAuth.instance;

  AuthUser _mapUser(fb.User user, {String? displayNameFallback}) {
    final name = (user.displayName ?? '').trim();
    return AuthUser(
      uid: user.uid,
      email: (user.email ?? '').trim().toLowerCase(),
      displayName: name.isNotEmpty ? name : (displayNameFallback ?? ''),
      phoneNumber: (user.phoneNumber ?? '').trim(),
      emailVerified: user.emailVerified,
      createdAt: user.metadata.creationTime?.toUtc(),
    );
  }

  @override
  AuthUser? get currentUser {
    final user = _auth.currentUser;
    if (user == null) return null;
    return _mapUser(user);
  }

  @override
  Future<AuthUser> signUp({
    required String email,
    required String password,
    required String displayName,
  }) async {
    try {
      final credential = await _auth.createUserWithEmailAndPassword(
        email: email,
        password: password,
      );
      final user = credential.user;
      if (user == null) {
        throw const AuthServiceException(code: 'unknown');
      }
      final trimmedName = displayName.trim();
      if (trimmedName.isNotEmpty) {
        await user.updateDisplayName(trimmedName);
        try {
          await user.reload();
        } catch (_) {
          // Best-effort refresh; keep the known displayName fallback.
        }
      }
      final refreshed = _auth.currentUser ?? user;
      return _mapUser(refreshed, displayNameFallback: trimmedName);
    } on fb.FirebaseAuthException catch (e) {
      throw AuthServiceException(code: e.code, message: e.message);
    } catch (_) {
      throw const AuthServiceException(code: 'unknown');
    }
  }

  @override
  Future<AuthUser> signIn({
    required String email,
    required String password,
  }) async {
    try {
      final credential = await _auth.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
      final user = credential.user;
      if (user == null) {
        throw const AuthServiceException(code: 'unknown');
      }
      return _mapUser(user);
    } on fb.FirebaseAuthException catch (e) {
      throw AuthServiceException(code: e.code, message: e.message);
    } catch (_) {
      throw const AuthServiceException(code: 'unknown');
    }
  }

  @override
  Future<void> signOut() async {
    try {
      await _auth.signOut();
    } on fb.FirebaseAuthException catch (e) {
      throw AuthServiceException(code: e.code, message: e.message);
    } catch (_) {
      throw const AuthServiceException(code: 'unknown');
    }
  }

  @override
  Future<void> sendPasswordResetEmail(String email) async {
    try {
      await _auth.sendPasswordResetEmail(email: email);
    } on fb.FirebaseAuthException catch (e) {
      throw AuthServiceException(code: e.code, message: e.message);
    } catch (_) {
      throw const AuthServiceException(code: 'unknown');
    }
  }

  @override
  Future<void> sendEmailVerification() async {
    try {
      final user = _auth.currentUser;
      if (user != null && !user.emailVerified) {
        await user.sendEmailVerification();
      }
    } catch (_) {
      // Verification email is best-effort and must not block sign-up.
    }
  }

  @override
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final user = _auth.currentUser;
    final email = user?.email?.trim() ?? '';
    if (user == null || email.isEmpty) {
      throw const AuthServiceException(code: 'no-current-user');
    }

    try {
      // Firebase requires recent authentication before updating the password.
      final credential = fb.EmailAuthProvider.credential(
        email: email,
        password: currentPassword,
      );
      await user.reauthenticateWithCredential(credential);
      await user.updatePassword(newPassword);
    } on fb.FirebaseAuthException catch (e) {
      throw AuthServiceException(code: e.code, message: e.message);
    } catch (_) {
      throw const AuthServiceException(code: 'unknown');
    }
  }
}

