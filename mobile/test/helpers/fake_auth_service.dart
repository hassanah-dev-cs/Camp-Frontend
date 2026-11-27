import 'package:camp/features/auth/domain/auth_service.dart';

class _FakeStoredUser {
  _FakeStoredUser({
    required this.user,
    required this.password,
  });

  AuthUser user;
  String password;
}

/// In-memory [AuthService] fake for unit and widget tests where Firebase cannot
/// initialize.
class FakeAuthService implements AuthService {
  final Map<String, _FakeStoredUser> _usersByEmail = {};
  AuthUser? _currentUser;
  int _nextUid = 1;

  /// Optional error code to throw on the next auth call (one-shot if
  /// [stickyError] is false).
  String? forcedErrorCode;
  bool stickyError = false;

  /// Records emails for which [sendPasswordResetEmail] was invoked.
  final List<String> passwordResetEmailsSent = [];

  /// Records UIDs for which [sendEmailVerification] was invoked.
  final List<String> verificationEmailsSent = [];

  /// Seeds an account directly (optionally setting it as the persisted active
  /// session to simulate app restart / offline startup).
  AuthUser seedAccount({
    required String email,
    required String password,
    String displayName = '',
    String phoneNumber = '',
    String? uid,
    bool signedIn = false,
  }) {
    final cleanEmail = email.trim().toLowerCase();
    final user = AuthUser(
      uid: uid ?? 'uid-${_nextUid++}',
      email: cleanEmail,
      displayName: displayName,
      phoneNumber: phoneNumber,
      createdAt: DateTime.now().toUtc(),
    );
    _usersByEmail[cleanEmail] = _FakeStoredUser(user: user, password: password);
    if (signedIn) {
      _currentUser = user;
    }
    return user;
  }

  /// Helper for tests to verify password changes without exposing plaintext in logs.
  bool verifyPasswordForTest(String email, String password) {
    final stored = _usersByEmail[email.trim().toLowerCase()];
    return stored != null && stored.password == password;
  }

  void _throwIfForced() {
    final code = forcedErrorCode;
    if (code != null) {
      if (!stickyError) forcedErrorCode = null;
      throw AuthServiceException(code: code);
    }
  }

  @override
  AuthUser? get currentUser => _currentUser;

  @override
  Future<AuthUser> signUp({
    required String email,
    required String password,
    required String displayName,
  }) async {
    _throwIfForced();
    final cleanEmail = email.trim().toLowerCase();
    if (_usersByEmail.containsKey(cleanEmail)) {
      throw const AuthServiceException(code: 'email-already-in-use');
    }
    final user = AuthUser(
      uid: 'uid-${_nextUid++}',
      email: cleanEmail,
      displayName: displayName.trim(),
      createdAt: DateTime.now().toUtc(),
    );
    _usersByEmail[cleanEmail] = _FakeStoredUser(user: user, password: password);
    _currentUser = user;
    return user;
  }

  @override
  Future<AuthUser> signIn({
    required String email,
    required String password,
  }) async {
    _throwIfForced();
    final cleanEmail = email.trim().toLowerCase();
    final stored = _usersByEmail[cleanEmail];
    if (stored == null || stored.password != password) {
      throw const AuthServiceException(code: 'invalid-credential');
    }
    _currentUser = stored.user;
    return stored.user;
  }

  @override
  Future<void> signOut() async {
    _currentUser = null;
  }

  @override
  Future<void> sendPasswordResetEmail(String email) async {
    _throwIfForced();
    passwordResetEmailsSent.add(email.trim().toLowerCase());
  }

  @override
  Future<void> sendEmailVerification() async {
    final u = _currentUser;
    if (u != null && !u.emailVerified) {
      verificationEmailsSent.add(u.uid);
    }
  }

  @override
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    _throwIfForced();
    final u = _currentUser;
    if (u == null) {
      throw const AuthServiceException(code: 'no-current-user');
    }
    final stored = _usersByEmail[u.email];
    if (stored == null || stored.password != currentPassword) {
      throw const AuthServiceException(code: 'wrong-password');
    }
    stored.password = newPassword;
  }
}

