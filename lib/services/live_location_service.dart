import 'live_query.dart';
import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'e2e/signal_protocol.dart';
import 'local_db.dart';

/// A live-location share this phone is running.
class LiveShare {
  final String convId;

  /// Identifies the share; also carried in the chat message that started it.
  final String sid;

  /// Base64 AES key for the positions. It only ever travels inside the
  /// end-to-end encrypted chat message, never to the server in the clear.
  final String key;
  final int untilMs;

  const LiveShare({
    required this.convId,
    required this.sid,
    required this.key,
    required this.untilMs,
  });

  bool get expired => DateTime.now().millisecondsSinceEpoch >= untilMs;

  Map<String, dynamic> toJson() => {
    'c': convId,
    's': sid,
    'k': key,
    'u': untilMs,
  };

  factory LiveShare.fromJson(Map<String, dynamic> j) => LiveShare(
    convId: j['c'] as String,
    sid: j['s'] as String,
    key: j['k'] as String,
    untilMs: j['u'] as int,
  );
}

/// Someone's position on the live map.
class LivePoint {
  final String uid;
  final double lat;
  final double lng;
  final DateTime updatedAt;
  final DateTime until;

  const LivePoint({
    required this.uid,
    required this.lat,
    required this.lng,
    required this.updatedAt,
    required this.until,
  });
}

/// Live location, WhatsApp style.
///
/// The server only relays: `liveLocations/{conversation}/shares/{uid}` holds
/// the latest position **encrypted** with a per-share key. That key is sent
/// to the conversation inside the normal end-to-end encrypted "live
/// location" message, so only its members can place anyone on the map.
class LiveLocationService {
  LiveLocationService._();
  static final LiveLocationService instance = LiveLocationService._();

  static final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// Shares this phone is running, by conversation.
  final ValueNotifier<Map<String, LiveShare>> active = ValueNotifier(const {});

  StreamSubscription<Position>? _positions;
  Timer? _expiry;
  Position? _last;
  DateTime _lastPush = DateTime.fromMillisecondsSinceEpoch(0);

  String get _uid => FirebaseAuth.instance.currentUser?.uid ?? '';

  static CollectionReference<Map<String, dynamic>> _shares(String convId) =>
      _db.collection('liveLocations').doc(convId).collection('shares');

  bool isSharing(String convId) => active.value[convId]?.expired == false;

  // ── Persistence: a share survives the app being closed and reopened ───────

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'live_shares_$_uid',
      jsonEncode([for (final s in active.value.values) s.toJson()]),
    );
  }

  /// Call when the signed-in user's home screen starts.
  Future<void> resume() async {
    if (_uid.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('live_shares_$_uid');
      if (raw == null) return;
      final shares = <String, LiveShare>{};
      for (final item in jsonDecode(raw) as List) {
        final share = LiveShare.fromJson(Map<String, dynamic>.from(item));
        if (share.expired) {
          unawaited(
            _shares(share.convId).doc(_uid).delete().catchError((_) {}),
          );
        } else {
          shares[share.convId] = share;
        }
      }
      active.value = shares;
      await _save();
      if (shares.isNotEmpty) await _listen();
    } catch (e) {
      debugPrint('live location resume failed: $e');
    }
  }

  // ── Sharing ───────────────────────────────────────────────────────────────

  /// Starts sharing with [convId] for [length]. Returns the fields to put in
  /// the chat message so the others can follow along.
  Future<Map<String, dynamic>> start({
    required String convId,
    required Duration length,
    required Position first,
  }) async {
    final share = LiveShare(
      convId: convId,
      sid: const Uuid().v4(),
      key: base64.encode(randomBytes(32)),
      untilMs: DateTime.now().add(length).millisecondsSinceEpoch,
    );
    active.value = {...active.value, convId: share};
    await _save();
    _last = first;
    await _push(force: true);
    await _listen();
    return {
      'lat': first.latitude,
      'lng': first.longitude,
      'live': true,
      'until': share.untilMs,
      'sid': share.sid,
      'k': share.key,
    };
  }

  Future<void> stop(String convId) async {
    final next = {...active.value}..remove(convId);
    active.value = next;
    await _save();
    try {
      await _shares(convId).doc(_uid).delete();
    } catch (_) {}
    if (next.isEmpty) await _stopListening();
  }

  /// Sign-out: stop everything this phone was sharing.
  Future<void> stopAll() async {
    for (final convId in active.value.keys.toList()) {
      await stop(convId);
    }
  }

  Future<void> _listen() async {
    _expiry ??= Timer.periodic(const Duration(seconds: 30), (_) => _sweep());
    if (_positions != null) return;

    // Android keeps delivering positions with the app in the background by
    // showing an ongoing notification (Android requires it to be visible).
    final LocationSettings settings = switch (defaultTargetPlatform) {
      TargetPlatform.android => AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 10,
        intervalDuration: const Duration(seconds: 10),
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'Sharing live location',
          notificationText: 'Amigos is sharing your live location in a chat',
          enableWakeLock: true,
        ),
      ),
      TargetPlatform.iOS => AppleSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 10,
        pauseLocationUpdatesAutomatically: false,
      ),
      _ => const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 10,
      ),
    };
    _positions = Geolocator.getPositionStream(locationSettings: settings)
        .listen((position) {
          _last = position;
          _push();
        }, onError: (e) => debugPrint('live location stream: $e'));
  }

  Future<void> _stopListening() async {
    _expiry?.cancel();
    _expiry = null;
    await _positions?.cancel();
    _positions = null;
  }

  /// Ends shares whose time is up.
  void _sweep() {
    for (final share in active.value.values.toList()) {
      if (share.expired) stop(share.convId);
    }
    // Keep "updated just now" honest even when standing still.
    _push();
  }

  Future<void> _push({bool force = false}) async {
    final position = _last;
    if (position == null || _uid.isEmpty) return;
    final now = DateTime.now();
    if (!force && now.difference(_lastPush) < const Duration(seconds: 8)) {
      return;
    }
    _lastPush = now;

    final plain = utf8.encode(
      jsonEncode({
        'lat': position.latitude,
        'lng': position.longitude,
        'ts': now.millisecondsSinceEpoch,
      }),
    );
    for (final share in active.value.values) {
      if (share.expired) continue;
      try {
        final sealed = await sealBytes(base64.decode(share.key), plain);
        await _shares(share.convId).doc(_uid).set({
          'sid': share.sid,
          'until': share.untilMs,
          'data': base64.encode(sealed),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } catch (e) {
        debugPrint('live location push failed: $e');
      }
    }
  }

  // ── Following ─────────────────────────────────────────────────────────────

  final Map<String, String?> _keys = {}; // sid → key

  Future<String?> _keyFor(String convId, String uid, String sid) async {
    if (uid == _uid) {
      final mine = active.value[convId];
      if (mine?.sid == sid) return mine!.key;
    }
    if (_keys[sid] != null) return _keys[sid];
    // The key arrived in that person's "live location" chat message.
    final key = await LocalDb.instance.liveLocationKey(convId, uid, sid);
    if (key != null) _keys[sid] = key;
    return key;
  }

  /// Everyone currently sharing in [convId] (including this phone).
  Stream<List<LivePoint>> watch(String convId) {
    return _shares(convId).live().asyncMap((snap) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final points = <LivePoint>[];
      for (final doc in snap.docs) {
        try {
          final data = doc.data();
          final until = (data['until'] as num?)?.toInt() ?? 0;
          if (until <= now) continue;
          final key = await _keyFor(convId, doc.id, data['sid'] as String);
          if (key == null) continue;
          final plain = await openBytes(
            base64.decode(key),
            base64.decode(data['data'] as String),
          );
          final json = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
          points.add(
            LivePoint(
              uid: doc.id,
              lat: (json['lat'] as num).toDouble(),
              lng: (json['lng'] as num).toDouble(),
              updatedAt: DateTime.fromMillisecondsSinceEpoch(
                (json['ts'] as num).toInt(),
              ),
              until: DateTime.fromMillisecondsSinceEpoch(until),
            ),
          );
        } catch (e) {
          debugPrint('live location read failed: $e');
        }
      }
      return points;
    });
  }
}
