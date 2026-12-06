import 'live_query.dart';
import 'telemetry.dart';
import 'dart:async';
import 'dart:math';
import 'package:livekit_client/livekit_client.dart' show Room;
import 'user_cache.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:uuid/uuid.dart';
import '../models/call_model.dart';
import 'package:rxdart/rxdart.dart';

/// The call could not be placed: no connection to the server in time.
class CallNotStarted implements Exception {
  const CallNotStarted();
}

class CallService {
  /// A call is being placed right now (one at a time, whatever is tapped).
  static bool starting = false;

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// The call token comes from two copies of the same function: Mumbai and
  /// the USA (both stay). The one nearer the user is asked first.
  static const String _asia = 'asia-south1';
  static const String _us = 'us-central1';

  /// The Americas ask the USA first; everyone else (Asia, the Middle East,
  /// Africa, Europe, Oceania) asks Mumbai first. Decided by the
  /// phone number's country code, or the phone's time zone without one.
  static String get nearestRegion {
    final phone = FirebaseAuth.instance.currentUser?.phoneNumber ?? '';
    if (phone.startsWith('+')) {
      final digits = phone.substring(1);
      // +1 North America, +5x South / Central America.
      if (digits.startsWith('1') || digits.startsWith('5')) return _us;
      // +2x Africa, +3x / +4x Europe, +6x Oceania / SE Asia,
      // +7 Russia / Kazakhstan, +8x East Asia, +9x South / West Asia.
      return _asia;
    }
    final offset = DateTime.now().timeZoneOffset.inHours;
    return offset <= -2 ? _us : _asia;
  }

  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;
  final Uuid _uuid = const Uuid();

  // ── Initiate a 1:1 call ────────────────────────────────────────────────────
  Future<CallModel> initiateCall({
    required String receiverId,
    required CallType type,
  }) async {
    Telemetry.event('call_started', {'type': type.name, 'group': 0});
    final roomName = 'call_${_uuid.v4().replaceAll('-', '')}';

    final callData = {
      'callerId': _currentUid,
      'receiverId': receiverId,
      'isGroup': false,
      'type': type.name,
      'status': 'ringing',
      'roomName': roomName,
      'createdAt': FieldValue.serverTimestamp(),
    };
    final id = await _create(callData);
    return CallModel.fromMap({...callData, 'createdAt': Timestamp.now()}, id);
  }

  // ── Initiate a group call ──────────────────────────────────────────────────
  Future<CallModel> initiateGroupCall({
    required String groupId,
    required CallType type,
  }) async {
    Telemetry.event('call_started', {'type': type.name, 'group': 1});
    final groupDoc = await _db
        .collection('groups')
        .doc(groupId)
        .get()
        .timeout(
          const Duration(seconds: 10),
          onTimeout: () => throw const CallNotStarted(),
        );
    final members = List<String>.from(groupDoc.data()?['members'] ?? []);

    final roomName = 'group_${groupId}_${_uuid.v4().replaceAll('-', '')}';

    final callData = {
      'callerId': _currentUid,
      'groupId': groupId,
      'receiverIds': members,
      'isGroup': true,
      'type': type.name,
      'status': 'ringing',
      'roomName': roomName,
      'createdAt': FieldValue.serverTimestamp(),
    };
    final id = await _create(callData);
    return CallModel.fromMap({...callData, 'createdAt': Timestamp.now()}, id);
  }

  /// Writes a new call straight to the server. A transaction is never
  /// queued offline: on a weak connection the call either goes out now or
  /// fails (and is not rung minutes later, or several times over).
  Future<String> _create(Map<String, dynamic> data) async {
    final ref = _db.collection('calls').doc();
    try {
      await _db
          .runTransaction<void>(
            (tx) async => tx.set(ref, data),
            timeout: const Duration(seconds: 10),
            maxAttempts: 1,
          )
          .timeout(const Duration(seconds: 14));
    } catch (e) {
      throw const CallNotStarted();
    }
    return ref.id;
  }

  // ── Call links ─────────────────────────────────────────────────────────────

  static String _code() {
    const chars = 'abcdefghijkmnpqrstuvwxyz23456789';
    final r = Random.secure();
    return List.generate(10, (_) => chars[r.nextInt(chars.length)]).join();
  }

  /// A call anyone with the link can join (valid for 7 days).
  Future<CallModel> createCallLink(CallType type) async {
    final code = _code();
    final data = {
      'callerId': _currentUid,
      'receiverIds': <String>[],
      'isGroup': true,
      'isLink': true,
      'linkCode': code,
      'type': type.name,
      'status': 'accepted',
      'roomName': 'link_$code',
      'createdAt': FieldValue.serverTimestamp(),
      'expiresAt': Timestamp.fromDate(
        DateTime.now().add(const Duration(days: 7)),
      ),
    };
    final ref = await _db.collection('calls').add(data);
    return CallModel.fromMap({...data, 'createdAt': Timestamp.now()}, ref.id);
  }

  /// Joins the call behind a link (the server checks the code).
  Future<CallModel> joinCallLink(String code) async {
    final res = await FirebaseFunctions.instance
        .httpsCallable('joinCallLink')
        .call({'code': code});
    final data = Map<String, dynamic>.from(res.data as Map);
    return CallModel.fromMap({
      ...data,
      'createdAt': Timestamp.now(),
    }, data['id'] as String);
  }

  /// This user's call links that still work.
  Stream<List<CallModel>> myCallLinks() => _db
      .collection('calls')
      .where('callerId', isEqualTo: _currentUid)
      .where('isLink', isEqualTo: true)
      .live()
      .map(
        (snap) => snap.docs
            .where((d) {
              final until = d.data()['expiresAt'];
              return until is Timestamp &&
                  until.toDate().isAfter(DateTime.now());
            })
            .map((d) => CallModel.fromMap(d.data(), d.id))
            .toList(),
      );

  Future<void> deleteCallLink(String callId) =>
      _db.collection('calls').doc(callId).delete();

  // ── Update call status ─────────────────────────────────────────────────────
  Future<void> updateCallStatus(String callId, CallStatus status) async {
    await _db.collection('calls').doc(callId).update({'status': status.name});
  }

  // ── Get LiveKit token from Cloud Function ──────────────────────────────────
  Future<Map<String, String>> getLiveKitToken({
    required String roomName,
    required String participantName,
  }) async {
    final args = {'roomName': roomName, 'participantName': participantName};
    try {
      HttpsCallableResult<dynamic> result;
      final first = nearestRegion;
      final second = first == _asia ? _us : _asia;
      try {
        result = await FirebaseFunctions.instanceFor(region: first)
            .httpsCallable(
              'getLiveKitToken',
              options: HttpsCallableOptions(
                timeout: const Duration(seconds: 8),
              ),
            )
            .call(args);
      } on FirebaseFunctionsException catch (e) {
        if (e.code == 'unauthenticated' ||
            e.code == 'permission-denied' ||
            e.code == 'invalid-argument') {
          rethrow;
        }
        // The other copy if the near one is down or unreachable.
        result = await FirebaseFunctions.instanceFor(
          region: second,
        ).httpsCallable('getLiveKitToken').call(args);
      }

      return {
        'token': result.data['token'] as String,
        'url': result.data['url'] as String,
      };
    } catch (e) {
      throw Exception('Failed to get call token: $e');
    }
  }

  // ── Stream incoming calls for current user ─────────────────────────────────
  /// Stream incoming 1:1 calls directed at current user
  Stream<CallModel?> _stream1to1IncomingCalls() {
    return _db
        .collection('calls')
        .where('receiverId', isEqualTo: _currentUid)
        .where('status', isEqualTo: 'ringing')
        .live()
        .map(_newestRinging);
  }

  /// Stream incoming group calls where current user is a member
  Stream<CallModel?> _streamGroupIncomingCalls() {
    return _db
        .collection('calls')
        .where('receiverIds', arrayContains: _currentUid)
        .where('status', isEqualTo: 'ringing')
        .live()
        .map(_newestRinging);
  }

  /// The newest call still ringing for me. A call whose caller crashed (or
  /// went offline) can stay "ringing" for ever; taking the first document
  /// could pick such a leftover and hide every new call behind it.
  CallModel? _newestRinging(QuerySnapshot<Map<String, dynamic>> snap) {
    final now = DateTime.now();
    CallModel? best;
    for (final doc in snap.docs) {
      final call = CallModel.fromMap(doc.data(), doc.id);
      if (call.callerId == _currentUid) continue;
      if (now.difference(call.createdAt) > const Duration(seconds: 75)) {
        continue;
      }
      if (best == null || call.createdAt.isAfter(best.createdAt)) best = call;
    }
    return best;
  }

  /// Combined stream — emits the first non-null incoming call from either source
  Stream<CallModel?> streamIncomingCall() {
    return Rx.merge([
      _stream1to1IncomingCalls(),
      _streamGroupIncomingCalls(),
    ]).where((call) => call != null);
  }

  // ── Stream a specific call ─────────────────────────────────────────────────
  Stream<CallModel?> streamCall(String callId) {
    return _db.collection('calls').doc(callId).live().map((snap) {
      if (!snap.exists || snap.data() == null) return null;
      return CallModel.fromMap(snap.data()!, snap.id);
    });
  }

  /// Tells the caller this phone is ringing ("Calling" → "Ringing").
  static Future<void> markRinging(String callId) async {
    if (callId.isEmpty || FirebaseAuth.instance.currentUser == null) return;
    try {
      await FirebaseFirestore.instance
          .collection('calls')
          .doc(callId)
          .update({'rangAt': FieldValue.serverTimestamp()})
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
  }

  // ── End call ───────────────────────────────────────────────────────────────
  Future<void> endCall(String callId) async {
    await updateCallStatus(callId, CallStatus.ended);
  }

  // ── Decline call ───────────────────────────────────────────────────────────
  Future<void> declineCall(String callId) async {
    await updateCallStatus(callId, CallStatus.declined);
  }
}

/// Gets a call ready before it is answered: the LiveKit token is fetched
/// (and the connection to the call server warmed up) while the phone is
/// still ringing, so the call connects as soon as it is picked up.
class CallPrep {
  CallPrep._();

  static final Map<String, Future<Map<String, String>>> _tokens = {};

  /// The token for [roomName], fetched once and shared.
  static Future<Map<String, String>> token(String roomName) {
    final cached = _tokens[roomName];
    if (cached != null) return cached;
    final future = _fetch(roomName);
    _tokens[roomName] = future;
    // A failed fetch is not kept: the next ask tries again.
    future.catchError((Object _) {
      if (identical(_tokens[roomName], future)) _tokens.remove(roomName);
      return const <String, String>{};
    });
    return future;
  }

  /// Starts [token] in the background (ringing screens).
  static void warmUp(String roomName) =>
      unawaited(token(roomName).then<void>((_) {}, onError: (Object _) {}));

  static void forget(String roomName) => _tokens.remove(roomName);

  static Future<Map<String, String>> _fetch(String roomName) async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final me =
        UserCache.instance.peek(uid) ?? await UserCache.instance.get(uid);
    final data = await CallService()
        .getLiveKitToken(
          roomName: roomName,
          participantName: (me?.name.isNotEmpty ?? false) ? me!.name : 'User',
        )
        .timeout(const Duration(seconds: 20));
    // DNS, TLS and the server's region are looked up now, not on answer.
    unawaited(() async {
      final room = Room();
      try {
        await room.prepareConnection(data['url']!, data['token']);
      } catch (_) {
      } finally {
        await room.dispose();
      }
    }());
    return data;
  }
}
