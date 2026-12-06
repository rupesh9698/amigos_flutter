import 'live_query.dart';
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../models/user_model.dart';

/// In-memory cache of user profiles.
///
/// Lists used to call `getUser()` from inside `FutureBuilder`s, which meant a
/// Firestore read per row on every rebuild. Everything now goes through here:
/// one read per user, shared by every screen, refreshed after [maxAge].
class UserCache {
  UserCache._();
  static final UserCache instance = UserCache._();

  /// How long a profile read from the server is reused without asking again
  /// (short, so a changed photo or name shows when a screen is reopened).
  static const Duration maxAge = Duration(minutes: 1);

  final Map<String, UserModel> _users = {};
  final Map<String, DateTime> _fetchedAt = {};
  final Map<String, Future<UserModel?>> _flights = {};

  /// Live profiles, one Firestore listener per person however many widgets
  /// show them.
  final Map<String, Stream<UserModel?>> _watches = {};

  /// [uid]'s profile, now and whenever it changes. Starts from the copy saved
  /// on the phone and catches up with the server by itself, also after the
  /// connection drops and comes back (a one-off read would not retry).
  Stream<UserModel?> watch(String uid) {
    if (uid.isEmpty) return Stream.value(null);
    final existing = _watches[uid];
    if (existing != null) return existing;
    late final Stream<UserModel?> stream;
    stream = FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .live()
        .map((doc) {
          final data = doc.data();
          if (!doc.exists || data == null) return _users[uid];
          final user = UserModel.fromMap(data, uid);
          put(user);
          return user;
        })
        .handleError((Object e) => debugPrint('profile $uid not readable: $e'))
        .asBroadcastStream(
          // The listener stops when nothing shows this person any more.
          onCancel: (sub) {
            sub.cancel();
            // Only this stream's own entry: a newer one may have replaced it.
            if (identical(_watches[uid], stream)) _watches.remove(uid);
          },
        );
    return _watches[uid] = stream;
  }

  /// Whatever we already know, without touching the network.
  UserModel? peek(String uid) => _users[uid];

  /// [uid]'s profile came from the server less than [maxAge] ago.
  bool isFresh(String uid) {
    final at = _fetchedAt[uid];
    return _users[uid] != null &&
        at != null &&
        DateTime.now().difference(at) < maxAge;
  }

  /// What this phone has for [uid] without waiting on the network: memory,
  /// else the copy Firestore saved on the phone. Null if neither has it.
  /// Lists show these at once on a cold start, when the first server reads
  /// can take many seconds.
  Future<UserModel?> saved(String uid) async {
    if (uid.isEmpty) return null;
    final hit = _users[uid];
    if (hit != null) return hit;
    try {
      final doc = await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .get(const GetOptions(source: Source.cache));
      final data = doc.data();
      if (!doc.exists || data == null) return null;
      // Not marked fresh: the next get() still asks the server.
      return _users[uid] ??= UserModel.fromMap(data, uid);
    } catch (_) {
      return null;
    }
  }

  void put(UserModel user) {
    _users[user.uid] = user;
    _fetchedAt[user.uid] = DateTime.now();
  }

  Future<UserModel?> get(String uid) {
    if (uid.isEmpty) return Future.value(null);
    final cached = _users[uid];
    final at = _fetchedAt[uid];
    if (cached != null &&
        at != null &&
        DateTime.now().difference(at) < maxAge) {
      return Future.value(cached);
    }
    return _flights[uid] ??= _fetch(
      uid,
    ).whenComplete(() {
      // Not an arrow: it would return the removed Future (this very one),
      // and whenComplete would wait for it for ever.
      _flights.remove(uid);
    });
  }

  /// The server first, briefly: someone's new photo or name must show as
  /// soon as a screen opens again (the copy saved on the phone can be days
  /// old, and its photo may point at a file that has since been replaced).
  /// On a slow network or offline, the saved copy instead; the server's
  /// replaces it in the cache when it arrives.
  Future<UserModel?> _fetch(String uid) async {
    final ref = FirebaseFirestore.instance.collection('users').doc(uid);
    final fresh = _fromServer(ref, uid);
    try {
      return await fresh.timeout(_serverWait);
    } on TimeoutException {
      // Slow: fall back to the saved copy below.
    }
    try {
      final saved = await ref.get(const GetOptions(source: Source.cache));
      final data = saved.data();
      if (saved.exists && data != null) {
        final user = UserModel.fromMap(data, uid);
        _users[uid] ??= user;
        return user;
      }
    } catch (_) {
      // Not saved on this phone yet.
    }
    return fresh;
  }

  static const Duration _serverWait = Duration(seconds: 4);

  Future<UserModel?> _fromServer(
    DocumentReference<Map<String, dynamic>> ref,
    String uid,
  ) async {
    try {
      // Opened from a notification, the app can ask before sign-in has been
      // restored; that read is refused and the screen would wait forever.
      await _signedIn();
      DocumentSnapshot<Map<String, dynamic>> doc;
      try {
        // Bounded: a request stuck on a bad connection must not hold up
        // every screen waiting for this person.
        doc = await ref
            .get(const GetOptions(source: Source.server))
            .timeout(const Duration(seconds: 10));
      } on FirebaseException catch (e) {
        if (e.code != 'permission-denied' && e.code != 'unavailable') rethrow;
        // Started from a notification or a share, the first reads can be
        // refused for a few seconds: try again a couple of times.
        doc = await _retry(ref);
      }
      final data = doc.data();
      if (!doc.exists || data == null) return _users[uid];
      final user = UserModel.fromMap(data, uid);
      put(user);
      return user;
    } catch (e) {
      debugPrint('profile $uid could not be read: $e');
      // Offline: the copy saved on the phone is better than nothing.
      try {
        final saved = await ref.get(const GetOptions(source: Source.cache));
        final data = saved.data();
        if (saved.exists && data != null) return UserModel.fromMap(data, uid);
      } catch (_) {}
      return _users[uid];
    }
  }

  static Future<DocumentSnapshot<Map<String, dynamic>>> _retry(
    DocumentReference<Map<String, dynamic>> ref,
  ) async {
    for (var i = 1; ; i++) {
      await Future<void>.delayed(Duration(seconds: 2 * i));
      try {
        return await ref
            .get(const GetOptions(source: Source.server))
            .timeout(const Duration(seconds: 10));
      } on FirebaseException catch (e) {
        final again = e.code == 'permission-denied' || e.code == 'unavailable';
        if (!again || i >= 3) rethrow;
      }
    }
  }

  /// Forgets the saved copies (the next read goes to the server) but keeps
  /// the live listeners that screens are using.
  void invalidate() {
    _users.clear();
    _fetchedAt.clear();
  }

  static Future<void> _signedIn() async {
    if (FirebaseAuth.instance.currentUser != null) return;
    try {
      await FirebaseAuth.instance
          .authStateChanges()
          .firstWhere((u) => u != null)
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
  }

  void clear() {
    _users.clear();
    _fetchedAt.clear();
    _flights.clear();
    _watches.clear();
  }
}
