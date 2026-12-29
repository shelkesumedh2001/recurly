import 'subscription.dart';

/// User profile model for Firestore (not stored in Hive)
class UserProfile {
  UserProfile({
    required this.uid,
    required this.displayName,
    required this.email,
    this.photoUrl,
    this.isPro = false,
    this.householdId,
    this.sharing,
    required this.createdAt,
    required this.updatedAt,
  });

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      uid: json['uid'] as String,
      displayName: json['displayName'] as String? ?? '',
      email: json['email'] as String? ?? '',
      photoUrl: json['photoUrl'] as String?,
      isPro: json['isPro'] as bool? ?? false,
      householdId: json['householdId'] as String?,
      sharing: sharingIn(json),
      createdAt: json['createdAt'] != null
          ? DateTime.parse(json['createdAt'] as String)
          : DateTime.now(),
      updatedAt: json['updatedAt'] != null
          ? DateTime.parse(json['updatedAt'] as String)
          : DateTime.now(),
    );
  }

  static const String _sharingField = 'householdSharing';

  /// The change that adds [choice] to the document of a profile. Each choice
  /// has a field of its own, named after its time: one that arrives late can't
  /// replace a later one.
  static Map<String, dynamic> withSharing(SharingChoice choice) => {
        '$_sharingField.${choice.at!.millisecondsSinceEpoch}': choice.withAll,
      };

  /// The user's last choice in the document [json] of their profile, or null.
  static SharingChoice? sharingIn(Map<String, dynamic>? json) {
    final choices = json?[_sharingField];
    if (choices is! Map) return null;
    SharingChoice? last;
    for (final MapEntry(:key, value: withAll) in choices.entries) {
      final time = int.tryParse('$key');
      if (time == null || withAll is! bool) continue;
      final choice =
          (withAll: withAll, at: DateTime.fromMillisecondsSinceEpoch(time));
      last = last == null ? choice : laterChoice(last, choice);
    }
    return last;
  }

  final String uid;
  final String displayName;
  final String email;
  final String? photoUrl;
  final bool isPro;
  final String? householdId;

  /// What the user lets their household see, chosen for all subs at once. Not
  /// part of [toJson], see [withSharing].
  final SharingChoice? sharing;
  final DateTime createdAt;
  final DateTime updatedAt;

  Map<String, dynamic> toJson() {
    return {
      'uid': uid,
      'displayName': displayName,
      'email': email,
      'photoUrl': photoUrl,
      'isPro': isPro,
      'householdId': householdId,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  UserProfile copyWith({
    String? uid,
    String? displayName,
    String? email,
    String? photoUrl,
    bool? isPro,
    String? householdId,
    bool clearHouseholdId = false,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return UserProfile(
      uid: uid ?? this.uid,
      displayName: displayName ?? this.displayName,
      email: email ?? this.email,
      photoUrl: photoUrl ?? this.photoUrl,
      isPro: isPro ?? this.isPro,
      householdId: clearHouseholdId ? null : (householdId ?? this.householdId),
      sharing: sharing,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
