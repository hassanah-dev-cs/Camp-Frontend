import 'auth_service.dart';

/// CAMP Rider User Model representing an authenticated rider session.
///
/// Built from the active [AuthUser] returned by [AuthService] (Firebase Auth).
class RiderUser {
  /// Creates an immutable rider user instance.
  const RiderUser({
    required this.id,
    required this.name,
    required this.email,
    required this.phone,
    this.emailVerified = false,
    this.memberSince,
  });

  /// Factory creating an authenticated [RiderUser] from an [AuthUser].
  factory RiderUser.fromAuthUser(
    AuthUser user, {
    String? nameOverride,
    String? phoneOverride,
  }) {
    final resolvedName = (nameOverride != null && nameOverride.trim().isNotEmpty)
        ? nameOverride.trim()
        : user.displayName.trim();
    final resolvedPhone =
        (phoneOverride != null && phoneOverride.trim().isNotEmpty)
            ? phoneOverride.trim()
            : user.phoneNumber.trim();
    return RiderUser(
      id: user.uid,
      name: resolvedName,
      email: user.email,
      phone: resolvedPhone,
      emailVerified: user.emailVerified,
      memberSince: user.createdAt,
    );
  }

  /// Unique rider identifier (Firebase Auth UID).
  final String id;

  /// Full display name of the rider.
  final String name;

  /// Contact email address.
  final String email;

  /// Contact telephone number.
  final String phone;

  /// Whether the rider's email address is verified.
  final bool emailVerified;

  /// Registration date of the rider account.
  final DateTime? memberSince;

  /// Creates a copy of this rider with updated fields.
  RiderUser copyWith({
    String? id,
    String? name,
    String? email,
    String? phone,
    bool? emailVerified,
    DateTime? memberSince,
  }) {
    return RiderUser(
      id: id ?? this.id,
      name: name ?? this.name,
      email: email ?? this.email,
      phone: phone ?? this.phone,
      emailVerified: emailVerified ?? this.emailVerified,
      memberSince: memberSince ?? this.memberSince,
    );
  }
}
