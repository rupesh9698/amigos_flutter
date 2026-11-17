import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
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

  static const Duration maxAge = Duration(minutes: 5);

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
    return _watches[uid] ??= FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .snapshots()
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
            _watches.remove(uid);
          },
        );
  }

  /// Whatever we already know, without touching the network.
  UserModel? peek(String uid) => _users[uid];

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
    ).whenComplete(() => _flights.remove(uid));
  }

  /// The phone's saved copy first (instant, works offline), the server
  /// after. On a slow network a list never waits on the server just to show
  /// a name; the fresh copy replaces the saved one when it arrives.
  Future<UserModel?> _fetch(String uid) async {
    final ref = FirebaseFirestore.instance.collection('users').doc(uid);
    try {
      final saved = await ref.get(const GetOptions(source: Source.cache));
      final data = saved.data();
      if (saved.exists && data != null) {
        final user = UserModel.fromMap(data, uid);
        _users[uid] = user;
        // Refresh in the background; marked fresh only once it has arrived.
        unawaited(_fromServer(ref, uid));
        return user;
      }
    } catch (_) {
      // Not saved on this phone yet.
    }
    return _fromServer(ref, uid);
  }

  Future<UserModel?> _fromServer(
    DocumentReference<Map<String, dynamic>> ref,
    String uid,
  ) async {
    try {
      // Bounded: a request stuck on a bad connection must not hold up every
      // screen waiting for this person.
      final doc = await ref
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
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

  void clear() {
    _users.clear();
    _fetchedAt.clear();
    _flights.clear();
    _watches.clear();
  }
}
