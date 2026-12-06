import 'secure_media.dart';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';

class UsernameTakenException implements Exception {
  const UsernameTakenException();
}

/// Unique usernames.
///
/// Uniqueness is enforced by a registry: `usernames/{lower-case name}` holds
/// the uid that owns it, and a name is claimed inside a transaction, so two
/// people can never end up with the same one (case-insensitively).
class UsernameService {
  UsernameService._();

  static final FirebaseFirestore _db = FirebaseFirestore.instance;
  static final RegExp _allowed = RegExp(r'^[a-zA-Z0-9._]+$');

  static String normalize(String input) => input.trim().toLowerCase();

  /// Null if [input] is acceptable, otherwise what is wrong with it.
  static String? validate(String? input) {
    final value = (input ?? '').trim();
    if (value.isEmpty) return 'Choose a username';
    if (value.length < 3) return 'At least 3 characters';
    if (value.length > 20) return 'At most 20 characters';
    if (!_allowed.hasMatch(value)) {
      return 'Only letters, numbers, dots and underscores';
    }
    if (value.startsWith('.') || value.endsWith('.')) {
      return "Can't start or end with a dot";
    }
    return null;
  }

  /// Null if [input] works as a display name (the name friends see; unlike
  /// the username it need not be unique and may contain spaces).
  static String? validateDisplayName(String? input) {
    final value = (input ?? '').trim();
    if (value.length < 2) return 'At least 2 characters';
    if (value.length > 30) return 'At most 30 characters';
    return null;
  }

  /// Turns an old display name into a reasonable username suggestion.
  static String suggest(String displayName) {
    final cleaned = displayName
        .trim()
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'[^a-zA-Z0-9._]'), '');
    final trimmed = cleaned.replaceAll(RegExp(r'^\.+|\.+$'), '');
    return trimmed.length > 20 ? trimmed.substring(0, 20) : trimmed;
  }

  static bool _denied(Object e) =>
      e is FirebaseException && e.code == 'permission-denied';

  /// Looks the name up on the profiles themselves. Used when the security
  /// rules do not (yet) allow the `usernames` registry.
  static Future<bool> _freeAmongProfiles(String lower, String uid) async {
    final snap = await _db
        .collection('users')
        .where('username', isEqualTo: lower)
        .limit(2)
        .get();
    return snap.docs.every((d) => d.id == uid);
  }

  /// Whether [username] is free (or already belongs to [uid]).
  /// The account that owns [username], or null.
  static Future<String?> uidOf(String username) async {
    final lower = username.trim().toLowerCase();
    if (lower.isEmpty) return null;
    try {
      final doc = await _db.collection('usernames').doc(lower).get();
      final uid = doc.data()?['uid'];
      return uid is String && uid.isNotEmpty ? uid : null;
    } catch (_) {
      return null;
    }
  }

  static Future<bool> isAvailable(String username, String uid) async {
    final lower = normalize(username);
    try {
      final doc = await _db.collection('usernames').doc(lower).get();
      if (doc.exists) return doc.data()?['uid'] == uid;
    } catch (e) {
      if (!_denied(e)) rethrow;
    }
    return _freeAmongProfiles(lower, uid);
  }

  static Map<String, dynamic> _profileFields(
    String display,
    String lower,
    String profilePic,
  ) => {
    'name': display,
    'username': lower,
    ...SecureMedia.photoFields(profilePic, oldField: 'profilePic'),
    'profileComplete': true,
    'online': true,
    'lastSeen': FieldValue.serverTimestamp(),
    ..._privacyFields(),
  };

  /// Claims [username] for [uid] and writes the profile.
  /// Throws [UsernameTakenException] if someone else owns it.
  static Future<void> saveProfile({
    required String uid,
    required String username,
    required String profilePic,
    String? displayName,
  }) async {
    final shown = (displayName ?? '').trim();
    final display = shown.isEmpty ? username.trim() : shown;
    final lower = normalize(username);
    final users = _db.collection('users').doc(uid);
    final claim = _db.collection('usernames').doc(lower);

    try {
      // Preferred: claim the name in the registry and write the profile in
      // one transaction — two people can never get the same name.
      await _db.runTransaction((txn) async {
        final existing = await txn.get(claim);
        if (existing.exists && existing.data()?['uid'] != uid) {
          throw const UsernameTakenException();
        }
        final me = await txn.get(users);
        final previous = (me.data()?['username'] ?? '') as String;

        txn.set(claim, {'uid': uid, 'claimedAt': FieldValue.serverTimestamp()});
        if (previous.isNotEmpty && previous != lower) {
          txn.delete(_db.collection('usernames').doc(previous));
        }
        txn.set(
          users,
          _profileFields(display, lower, profilePic),
          SetOptions(merge: true),
        );
      });
      return;
    } on UsernameTakenException {
      rethrow;
    } catch (e) {
      // Only a rules problem with the registry is worth working around;
      // anything else (offline, etc.) is a real failure.
      if (!_denied(e)) rethrow;
    }

    // The project's security rules don't allow the `usernames` collection.
    // Fall back to checking the profiles directly, then saving. (Without the
    // registry there is a split-second window in which two people could
    // claim the same name at once — add the rule to close it.)
    if (!await _freeAmongProfiles(lower, uid)) {
      throw const UsernameTakenException();
    }
    await users.set(
      _profileFields(display, lower, profilePic),
      SetOptions(merge: true),
    );
  }

  /// A short, human explanation of why saving failed.
  static String describeError(Object error) {
    if (error is FirebaseException) {
      switch (error.code) {
        case 'unavailable':
        case 'network-request-failed':
        case 'deadline-exceeded':
          return 'No internet connection. Check your network and try again.';
        case 'permission-denied':
        case 'unauthorized':
          return "The server refused the change (${error.plugin}: "
              "${error.code}). The app's Firebase rules need updating.";
        case 'object-not-found':
        case 'unauthenticated':
          return 'Your session expired. Please log in again.';
      }
      return "Couldn't save (${error.plugin}: ${error.code}). "
          'Please try again.';
    }
    return "Couldn't save your profile. Please try again.";
  }

  // ── Privacy: no email, no readable phone number on the profile ─────────────

  /// One-way fingerprint of a phone number in international format. It lets
  /// "friends from your contacts" find a match without the number itself
  /// being stored on anyone's profile.
  static String phoneHash(String e164) =>
      sha256.convert(utf8.encode('amigos_phone_v1:$e164')).toString();

  static Map<String, dynamic> _privacyFields() {
    final phone = FirebaseAuth.instance.currentUser?.phoneNumber ?? '';
    return {if (phone.isNotEmpty) 'phoneHash': phoneHash(phone)};
  }
}
