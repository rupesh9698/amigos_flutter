import '../services/secure_media.dart';
import '../services/contact_names.dart';
import '../services/relationships.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

/// A user's public profile.
///
/// Deliberately has no email and no phone number: people are found and shown
/// by their unique username only. The phone number is used for login (Firebase
/// Auth) and never appears on the profile.
class UserModel {
  final String uid;

  /// The name this person chose for themself.
  final String profileName;

  /// What the app calls them: their name in this phone's contacts, if they
  /// are in there, else the one they chose. Checked each time it is read,
  /// so a changed contact shows everywhere at once.
  String get name => ContactNames.of(uid) ?? profileName;

  /// Lower case; unique across all users.
  final String username;
  final String _photo;

  /// The owner chose "only friends" for their photo.
  final bool photoFriendsOnly;

  /// This person has blocked the signed-in user.
  final bool blockedMe;

  /// Checked each time it is read, not when the profile arrived: profiles
  /// often load before the friends list does, and the photo must appear
  /// once it has.
  String get profilePic =>
      photoFriendsOnly && !Relationships.isFriendOrMe(uid) ? '' : _photo;

  /// What the profile says. On its own it cannot be trusted: an app that is
  /// killed never gets the chance to write "offline".
  final bool onlineFlag;
  final DateTime? lastSeen;

  /// The app refreshes `lastSeen` about once a minute while it is open.
  /// Without a recent refresh the person is not online, whatever the flag
  /// says.
  static const Duration presenceWindow = Duration(minutes: 3);

  bool get online =>
      onlineFlag &&
      lastSeen != null &&
      DateTime.now().difference(lastSeen!) < presenceWindow;
  final String fcmToken;
  final String publicKey;
  final DateTime createdAt;

  /// Public end-to-end encryption key bundle (null until the user has run
  /// an app version that supports it).
  final Map<String, dynamic>? e2e;

  UserModel({
    required this.uid,
    required String name,
    this.username = '',
    String profilePic = '',
    this.photoFriendsOnly = false,
    bool online = false,
    this.lastSeen,
    this.fcmToken = '',
    this.publicKey = '',
    required this.createdAt,
    this.e2e,
    this.blockedMe = false,
  }) : profileName = name,
       onlineFlag = online,
       _photo = profilePic;

  /// `@username`, or empty for accounts that have not picked one yet.
  String get handle => username.isEmpty ? '' : '@$username';

  /// True if [query] (already lower-cased) matches this user.
  bool matches(String query) =>
      username.contains(query) ||
      name.toLowerCase().contains(query) ||
      profileName.toLowerCase().contains(query);

  factory UserModel.fromMap(Map<String, dynamic> map, String uid) {
    // Privacy choices of that user, applied as the profile is read:
    //  • photo "only friends" → no photo for anyone else;
    //  • last seen hidden (from everyone, or from this user) → neither
    //    online nor last seen.
    //  • they blocked me → no photo, online or last seen either.
    final blockedMe =
        uid != Relationships.myUid &&
        Relationships.myUid.isNotEmpty &&
        ((map['blocked'] as List?)?.contains(Relationships.myUid) ?? false);
    final presenceHidden =
        blockedMe ||
        uid != Relationships.myUid &&
            (map['hideLastSeen'] == true ||
                ((map['hideOnlineFrom'] as List?)?.contains(
                      Relationships.myUid,
                    ) ??
                    false));

    ContactNames.seen(uid, map['phoneHash']);

    return UserModel(
      uid: uid,
      name: map['name'] ?? '',
      username: map['username'] ?? '',
      profilePic: blockedMe ? '' : SecureMedia.readPhoto(map),
      blockedMe: blockedMe,
      photoFriendsOnly: map['photoVisibility'] == 'friends',
      online: presenceHidden ? false : (map['online'] ?? false),
      lastSeen: presenceHidden || map['lastSeen'] == null
          ? null
          : (map['lastSeen'] as Timestamp).toDate(),
      fcmToken: map['fcmToken'] ?? '',
      publicKey: map['publicKey'] ?? '',
      e2e: map['e2e'] is Map
          ? Map<String, dynamic>.from(map['e2e'] as Map)
          : null,
      createdAt: map['createdAt'] != null
          ? (map['createdAt'] as Timestamp).toDate()
          : DateTime.now(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'name': profileName,
      'username': username,
      ...SecureMedia.photoFields(_photo, oldField: 'profilePic', isNew: true),
      'online': onlineFlag,
      'lastSeen': lastSeen != null ? Timestamp.fromDate(lastSeen!) : null,
      'fcmToken': fcmToken,
      'publicKey': publicKey,
      'createdAt': Timestamp.fromDate(createdAt),
    };
  }

  UserModel copyWith({
    String? name,
    String? username,
    String? profilePic,
    bool? online,
    DateTime? lastSeen,
    String? fcmToken,
    String? publicKey,
  }) {
    return UserModel(
      uid: uid,
      name: name ?? profileName,
      username: username ?? this.username,
      profilePic: profilePic ?? _photo,
      photoFriendsOnly: photoFriendsOnly,
      online: online ?? onlineFlag,
      lastSeen: lastSeen ?? this.lastSeen,
      fcmToken: fcmToken ?? this.fcmToken,
      publicKey: publicKey ?? this.publicKey,
      createdAt: createdAt,
      e2e: e2e,
    );
  }
}
