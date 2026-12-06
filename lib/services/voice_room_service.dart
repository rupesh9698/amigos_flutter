import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';

import 'call_service.dart';
import 'pip_service.dart';
import 'user_cache.dart';

/// A group's voice room: an always-open, audio-only room members drop into
/// and out of, without ringing anyone.
///
/// The sound goes through LiveKit (room `room_<groupId>`); who is in the room
/// is also kept in `voiceRooms/{groupId}` (uid → last heartbeat), so the
/// group chat can show "3 in voice room" without joining it.
class VoiceRoomService extends ChangeNotifier {
  VoiceRoomService._();
  static final VoiceRoomService instance = VoiceRoomService._();

  /// A heartbeat older than this means the phone left without saying so.
  static const Duration stale = Duration(seconds: 90);
  static const Duration _beat = Duration(seconds: 30);

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  Room? _room;
  EventsListener<RoomEvent>? _events;
  Timer? _heartbeat;
  String? _groupId;
  String _groupName = '';
  bool _muted = false;
  bool _connecting = false;

  /// Where the sound goes: 'speaker', 'earpiece', `bt:<n>` or `wired:<n>`.
  String _route = 'speaker';
  List<AudioOutput> _outputs = const [];
  StreamSubscription<void>? _outputSub;

  /// The group whose room this phone is in, if any.
  String? get groupId => _groupId;
  String get groupName => _groupName;
  bool get active => _groupId != null;
  bool get connecting => _connecting;
  bool get muted => _muted;
  bool get speaker => _route == 'speaker';

  /// Connected outputs (Android), for the picker.
  List<AudioOutput> get outputs => _outputs;
  String get route => _route;

  /// "Speaker", "Phone" or the headset's own name.
  String get outputLabel {
    final o = _outputs.where((o) => o.id == _route).firstOrNull;
    if (o != null &&
        o.name.isNotEmpty &&
        (o.kind == 'bt' || o.kind == 'wired')) {
      return o.name;
    }
    if (_route.startsWith('bt')) return 'Bluetooth';
    if (_route.startsWith('wired')) return 'Headset';
    return _route == 'speaker' ? 'Speaker' : 'Phone';
  }

  static String _kind(String id) {
    if (id.startsWith('bt')) return 'bt';
    if (id.startsWith('wired')) return 'wired';
    return id;
  }

  static String roomName(String groupId) => 'room_$groupId';

  String get _me => FirebaseAuth.instance.currentUser?.uid ?? '';

  /// Everyone in the room right now (this phone first), with who is talking.
  List<({String uid, bool speaking, bool muted})> get people {
    final room = _room;
    if (room == null) return const [];
    final local = room.localParticipant;
    return [
      if (local != null)
        (uid: local.identity, speaking: local.isSpeaking, muted: _muted),
      for (final p in room.remoteParticipants.values)
        (uid: p.identity, speaking: p.isSpeaking, muted: p.isMuted),
    ];
  }

  /// Who is in [groupId]'s room, from the heartbeats (no need to join).
  Stream<List<String>> watch(String groupId) =>
      _db.collection('voiceRooms').doc(groupId).snapshots().map((snap) {
        final map = (snap.data()?['participants'] as Map?) ?? const {};
        final now = DateTime.now().millisecondsSinceEpoch;
        return [
          for (final e in map.entries)
            if (e.value is num &&
                now - (e.value as num).toInt() < stale.inMilliseconds)
              e.key.toString(),
        ];
      });

  /// Joins [groupId]'s room (leaving any other one first).
  Future<void> join(String groupId, String groupName) async {
    if (_groupId == groupId || _connecting) return;
    if (active) await leave();
    _connecting = true;
    _groupId = groupId;
    _groupName = groupName;
    _muted = false;
    notifyListeners();
    try {
      final me =
          UserCache.instance.peek(_me) ?? await UserCache.instance.get(_me);
      final data = await CallService()
          .getLiveKitToken(
            roomName: roomName(groupId),
            participantName: (me?.name.isNotEmpty ?? false) ? me!.name : 'User',
          )
          .timeout(const Duration(seconds: 20));
      final room = Room(
        roomOptions: const RoomOptions(
          defaultAudioCaptureOptions: AudioCaptureOptions(
            noiseSuppression: true,
            echoCancellation: true,
            autoGainControl: true,
            highPassFilter: true,
          ),
          defaultAudioPublishOptions: AudioPublishOptions(dtx: true, red: true),
        ),
      );
      _room = room;
      room.addListener(notifyListeners);
      _events = room.createListener()
        ..on<RoomDisconnectedEvent>((_) {
          // Dropped by the server or the network: leave properly.
          if (_room == room) unawaited(leave());
        });
      await room.connect(
        data['url']!,
        data['token']!,
        fastConnectOptions: FastConnectOptions(
          microphone: const TrackOption(enabled: true),
        ),
      );
      if (_room != room) {
        // Left while connecting.
        await room.disconnect();
        return;
      }
      await _startAudioRouting(room);
      await _beatNow();
      _heartbeat?.cancel();
      _heartbeat = Timer.periodic(_beat, (_) => unawaited(_beatNow()));
      // Controls first: the service then takes this notification over
      // instead of posting its bare "Call" one. Posting is asynchronous, so
      // post again once the service is up in case it got there first.
      await _showNotification();
      await PipService.startCallForegroundService();
      unawaited(
        Future<void>.delayed(const Duration(seconds: 1), () {
          if (_room == room) return _showNotification();
        }),
      );
    } catch (e) {
      debugPrint('voice room join failed: $e');
      await leave();
      rethrow;
    } finally {
      _connecting = false;
      notifyListeners();
    }
  }

  Future<void> _beatNow() async {
    final id = _groupId;
    if (id == null || _me.isEmpty) return;
    try {
      await _db.collection('voiceRooms').doc(id).set({
        'participants': {_me: DateTime.now().millisecondsSinceEpoch},
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('voice room heartbeat failed: $e');
    }
  }

  Future<void> _showNotification() => PipService.showCallNotification(
    callerName: _groupName.isEmpty ? 'Voice room' : _groupName,
    isMuted: _muted,
    output: outputLabel,
    isRoom: true,
  );

  Future<void> toggleMute() async {
    final local = _room?.localParticipant;
    if (local == null) return;
    _muted = !_muted;
    await local.setMicrophoneEnabled(!_muted);
    notifyListeners();
    await _showNotification();
  }

  /// Speaker on / off (also the notification's button). Off goes back to a
  /// connected headset if there is one, else the earpiece.
  Future<void> toggleSpeaker() async {
    if (_route == 'speaker') {
      final headset = _outputs
          .where((o) => o.kind == 'bt' || o.kind == 'wired')
          .firstOrNull;
      await selectOutput(headset?.id ?? 'earpiece');
    } else {
      await selectOutput('speaker');
    }
  }

  Future<void> selectOutput(String id) async {
    _route = id;
    if (active) {
      await PipService.selectAudioOutput(id);
      // WebRTC may switch once more as the track settles: insist.
      Future<void>.delayed(const Duration(milliseconds: 500), () {
        if (active && _route == id) PipService.selectAudioOutput(id);
      });
    }
    notifyListeners();
    if (active) await _showNotification();
  }

  /// A headset that is connected (or connects later) takes the sound, like
  /// in calls; when it goes away the room falls back to the speaker.
  Future<void> _startAudioRouting(Room room) async {
    if (await Permission.bluetoothConnect.isGranted) {
      await PipService.refreshBluetooth();
    } else {
      unawaited(
        Permission.bluetoothConnect.request().then((s) async {
          if (!s.isGranted || _room != room) return;
          await PipService.refreshBluetooth();
          await Future<void>.delayed(const Duration(milliseconds: 600));
          if (_room == room) await _refreshOutputs(initial: true);
        }),
      );
    }
    _outputSub ??= PipService.audioOutputChanges.listen((_) {
      Future<void>.delayed(const Duration(milliseconds: 700), () {
        if (_room == room) unawaited(_refreshOutputs());
      });
    });
    await PipService.watchAudioOutputs(true);
    await _refreshOutputs(initial: true);
  }

  Future<void> _refreshOutputs({bool initial = false}) async {
    final native = await PipService.audioOutputs();
    if (native == null) {
      if (initial) await selectOutput(_route);
      return;
    }
    final before = _outputs.map((o) => o.id).toSet();
    final list = native.outputs;
    final now = list.map((o) => o.id).toSet();
    _outputs = list;
    String? next;
    for (final kind in const ['bt', 'wired']) {
      final fresh = list.where(
        (o) => o.kind == kind && (initial || !before.contains(o.id)),
      );
      if (fresh.isNotEmpty) {
        next = fresh.first.id;
        break;
      }
    }
    if (next == null && !now.contains(_route) && _kind(_route) != _route) {
      // The headset in use went away (or came back under a new id).
      final same = list.where((o) => o.kind == _kind(_route));
      next = same.isNotEmpty ? same.first.id : 'speaker';
    }
    if (initial) next ??= _route;
    if (next != null && (initial || next != _route)) {
      await selectOutput(next);
    } else {
      final current = native.current;
      if (current != null && current != _route && now.contains(current)) {
        _route = current; // switched by Android itself (headset button)
        unawaited(_showNotification());
      }
      notifyListeners();
    }
  }

  /// Leaves the room (and takes this phone off the list).
  Future<void> leave() async {
    final id = _groupId;
    final room = _room;
    _heartbeat?.cancel();
    _heartbeat = null;
    _groupId = null;
    _room = null;
    _muted = false;
    await _outputSub?.cancel();
    _outputSub = null;
    _outputs = const [];
    _route = 'speaker';
    notifyListeners();
    unawaited(PipService.watchAudioOutputs(false));
    await _events?.dispose();
    _events = null;
    if (room != null) {
      room.removeListener(notifyListeners);
      try {
        await room.disconnect();
      } catch (_) {}
      await room.dispose();
    }
    await PipService.dismissCallNotification();
    await PipService.stopCallForegroundService();
    if (id != null && _me.isNotEmpty) {
      try {
        await _db.collection('voiceRooms').doc(id).set({
          'participants': {_me: FieldValue.delete()},
        }, SetOptions(merge: true));
      } catch (_) {}
    }
  }
}
