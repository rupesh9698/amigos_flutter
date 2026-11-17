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
  final FirebaseFunctions _functions = FirebaseFunctions.instance;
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
      .snapshots()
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
    try {
      final result = await _functions.httpsCallable('getLiveKitToken').call({
        'roomName': roomName,
        'participantName': participantName,
      });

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
        .snapshots()
        .map((snap) {
          if (snap.docs.isEmpty) return null;
          final doc = snap.docs.first;
          final call = CallModel.fromMap(doc.data(), doc.id);
          if (call.callerId == _currentUid) return null;
          return call;
        });
  }

  /// Stream incoming group calls where current user is a member
  Stream<CallModel?> _streamGroupIncomingCalls() {
    return _db
        .collection('calls')
        .where('receiverIds', arrayContains: _currentUid)
        .where('status', isEqualTo: 'ringing')
        .snapshots()
        .map((snap) {
          if (snap.docs.isEmpty) return null;
          final doc = snap.docs.first;
          final call = CallModel.fromMap(doc.data(), doc.id);
          if (call.callerId == _currentUid) return null;
          return call;
        });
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
    return _db.collection('calls').doc(callId).snapshots().map((snap) {
      if (!snap.exists || snap.data() == null) return null;
      return CallModel.fromMap(snap.data()!, snap.id);
    });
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
