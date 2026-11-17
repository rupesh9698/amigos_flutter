import 'dart:async';

import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'accounts_service.dart';

/// One phone per account.
///
/// Signing in stamps the profile with a fresh session id that only this
/// phone knows. Every phone watches its own profile; when the id on the
/// server stops matching, another phone has signed in and this one logs out.
class SessionService {
  SessionService._();

  static final FirebaseFirestore _db = FirebaseFirestore.instance;
  static String? _local;
  static String _localUid = '';

  /// Accounts this phone is signing out of. Their profile still changes
  /// during sign-out (push token cleared, offline), which must not be taken
  /// for another phone signing in.
  static final Set<String> _leaving = {};

  static Future<String?> _load(String uid) async {
    if (_localUid == uid && _local != null) return _local;
    final prefs = await SharedPreferences.getInstance();
    _localUid = uid;
    return _local = prefs.getString('session_$uid');
  }

  /// Makes this phone the account's only signed-in phone.
  static Future<void> claim(String uid) async {
    if (uid.isEmpty) return;
    _leaving.remove(uid);
    final id = const Uuid().v4();
    _local = id;
    _localUid = uid;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('session_$uid', id);
      await _db.collection('users').doc(uid).set({
        'session': id,
        'sessionAt': FieldValue.serverTimestamp(),
        // Named in the login alert sent to the phone that is signed out.
        'sessionDevice': await _deviceName(),
        // Which installation holds the seat (saved accounts may switch back
        // only while it is still this one).
        'sessionInstall': await AccountsService.instance.installId(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('session claim failed: $e');
    }
  }

  static Future<String> _deviceName() async {
    try {
      final info = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final a = await info.androidInfo;
        return '${a.manufacturer} ${a.model}'.trim();
      }
      if (Platform.isIOS) return (await info.iosInfo).utsname.machine;
    } catch (_) {}
    return 'another phone';
  }

  static String _watchedUid = '';
  static VoidCallback? _onReplaced;
  static bool _fired = false;

  /// Calls [onReplaced] once if another phone signs in to this account:
  /// as soon as the profile changes, when the app comes back to the
  /// foreground ([checkNow]) and when the "new sign-in" push arrives.
  static StreamSubscription<dynamic> watch(
    String uid,
    VoidCallback onReplaced,
  ) {
    _watchedUid = uid;
    _onReplaced = onReplaced;
    _fired = false;
    // Every update counts, also ones that arrive while this phone's own
    // "online / last seen" write is still pending: only the seat is
    // compared, and this phone writes it only when signing in.
    return _db
        .collection('users')
        .doc(uid)
        .snapshots(includeMetadataChanges: true)
        .listen(
          (doc) => _compare(uid, doc.data()?['session']),
          onError: (_) {},
        );
  }

  /// Asks the server now (app resumed, or the "new sign-in" push).
  static Future<void> checkNow() async {
    final uid = _watchedUid;
    if (uid.isEmpty || _fired) return;
    try {
      final doc = await _db
          .collection('users')
          .doc(uid)
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
      await _compare(uid, doc.data()?['session']);
    } catch (_) {}
  }

  static Future<void> _compare(String uid, Object? remote) async {
    if (_fired || uid != _watchedUid) return;
    if (_leaving.contains(uid) ||
        FirebaseAuth.instance.currentUser?.uid != uid) {
      return;
    }
    final local = await _load(uid);
    // No seat kept on this phone, or a different one: another phone signed
    // in since.
    if (remote is String && remote.isNotEmpty && remote != local) {
      _fired = true;
      _onReplaced?.call();
    }
  }

  static Future<void> forget(String uid) async {
    _leaving.add(uid);
    _local = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('session_$uid');
    } catch (_) {}
  }
}
