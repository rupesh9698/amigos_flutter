import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:uuid/uuid.dart';
import '../models/call_model.dart';
import 'package:rxdart/rxdart.dart';

class CallService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final FirebaseFunctions _functions = FirebaseFunctions.instance;
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;
  final Uuid _uuid = const Uuid();

  // ── Initiate a 1:1 call ────────────────────────────────────────────────────
  Future<CallModel> initiateCall({
    required String receiverId,
    required CallType type,
  }) async {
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

    final docRef = await _db.collection('calls').add(callData);
    return CallModel.fromMap({
      ...callData,
      'createdAt': Timestamp.now(),
    }, docRef.id);
  }

  // ── Initiate a group call ──────────────────────────────────────────────────
  Future<CallModel> initiateGroupCall({
    required String groupId,
    required CallType type,
  }) async {
    // Get group members
    final groupDoc = await _db.collection('groups').doc(groupId).get();
    final members = List<String>.from(groupDoc.data()?['members'] ?? []);

    final roomName = 'group_${groupId}_${_uuid.v4().replaceAll('-', '')}';

    final callData = {
      'callerId': _currentUid,
      'groupId': groupId,
      'receiverIds': members, // ← store all members
      'isGroup': true,
      'type': type.name,
      'status': 'ringing',
      'roomName': roomName,
      'createdAt': FieldValue.serverTimestamp(),
    };

    final docRef = await _db.collection('calls').add(callData);
    return CallModel.fromMap({
      ...callData,
      'createdAt': Timestamp.now(),
    }, docRef.id);
  }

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
