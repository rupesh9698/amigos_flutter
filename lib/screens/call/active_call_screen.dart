import '../../services/call_recorder.dart';
import 'package:amigos_native/amigos_native.dart';
import 'package:amigos/l10n/l10n.dart';
import '../../services/call_log.dart';
import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter_webrtc/flutter_webrtc.dart'
    as rtc
    show Helper, MediaStreamTrack;
import '../../widgets/common/animations.dart'
    show AppAvatar, showAppSnack, PressableScale;
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart'
    show DocumentSnapshot, FirebaseFirestore;
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth;
import 'package:livekit_client/livekit_client.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../config/app_colors.dart';
import '../../config/system_bars.dart';
import '../../models/call_model.dart';
import '../../models/user_model.dart';
import '../../services/call_service.dart';
import '../../services/call_session.dart';
import '../../services/contact_names.dart';
import '../../services/pip_service.dart';
import '../../services/chat_repository.dart';
import '../../services/live_query.dart';
import '../../services/notification_service.dart';
import '../../widgets/call/call_message_banner.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:livekit_client/livekit_client.dart' hide ConnectionState;

import '../../services/voice_room_service.dart';

/// A call in progress. Shown by [CallSession], never pushed as a page: the
/// call carries on here while the user is elsewhere in the app.
class ActiveCallScreen extends StatefulWidget {
  final CallModel call;
  final UserModel? otherUser; // null for group calls
  final bool isCaller;
  final String? groupName;
  final String? groupImage;

  const ActiveCallScreen({
    super.key,
    required this.call,
    this.otherUser,
    required this.isCaller,
    this.groupName,
    this.groupImage,
  });

  @override
  State<ActiveCallScreen> createState() => ActiveCallScreenState();
}

class ActiveCallScreenState extends State<ActiveCallScreen>
    with WidgetsBindingObserver {
  final CallService _callService = CallService();
  static ActiveCallScreenState? activeInstance;

  Room? _room;
  StreamSubscription? _callStatusSubscription;

  final Map<String, VideoTrack?> _participantVideos = {};
  final Map<String, String> _participantNames = {};

  bool _isMuted = false;
  bool _isCameraOff = false;
  bool _isSharingScreen = false;

  /// The other person is showing their screen (shown whole, not cropped).
  bool _remoteIsScreen = false;

  /// 1:1 call: the other person's camera while their screen is the main
  /// picture (shown in the small window instead of my own camera).
  VideoTrack? _remoteCameraTrack;

  /// Group call: whose screen is being shown, big, above everyone's
  /// camera (null when nobody shares).
  String? _presenter;
  VideoTrack? _presenterTrack;

  /// Who was recording the last time the room changed (to announce new
  /// recordings once).
  Set<String> _recordingSeen = {};
  bool _isSpeakerOn = true;

  /// Where the call sound goes: 'earpiece', 'speaker', or a headset
  /// (`bt:<n>` / `wired:<n>` on Android, see CallAudio; WebRTC's
  /// 'bluetooth' / 'wired-headset' elsewhere).
  String _route = 'speaker';

  /// deviceId = the id above, label = the headset's name, groupId = its
  /// kind ('earpiece', 'speaker', 'bt', 'wired').
  List<MediaDevice> _outputs = const [];
  StreamSubscription<List<MediaDevice>>? _deviceSub;
  StreamSubscription<void>? _nativeDeviceSub;

  /// 1:1 video: my own camera in the big view, theirs in the small window
  /// (tap the small window to swap, like WhatsApp).
  bool _swapped = false;

  /// How far the finger moved on the small window: a tiny drag is a tap.
  double _previewTravel = 0;
  bool _isFrontCamera = true;
  bool _isConnecting = true;
  bool _isEnding = false;
  bool _isInPipMode = false;

  // Track remote participant video
  VideoTrack? _remoteVideoTrack;
  VideoTrack? _localVideoTrack;

  // Call duration
  Timer? _durationTimer;
  int _durationSeconds = 0;

  bool _isReconnecting = false;

  // Tap the video to hide / show everything except the camera previews.
  bool _controlsVisible = true;

  // Where the user dragged their own preview (null = top-right corner).
  Offset? _previewOffset;
  bool _draggingPreview = false;

  // ── Weak-network handling ─────────────────────────────────────────────────
  ConnectionQuality _myQuality = ConnectionQuality.unknown;
  ConnectionQuality _theirQuality = ConnectionQuality.unknown;

  /// We switched the camera off ourselves to keep the audio alive.
  bool _videoPausedForNetwork = false;

  /// 0 = full (540p), 1 = reduced (360p), 2 = low (180p), 3 = paused.
  int _videoTier = 0;
  Timer? _qualityTimer;
  bool _popped = false;

  @override
  void initState() {
    super.initState();
    ActiveCallScreenState.activeInstance = this;
    WidgetsBinding.instance.addObserver(this);
    WakelockPlus.enable();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    CallSession.instance.addListener(_onSession);
    _connectToRoom();
    _watchCallStatus();
    _watchChat();
  }

  // ── The chat of the people on the call ───────────────────────────────────

  /// As a message's push would say it: where the chat button goes. Null
  /// for a call with no chat (a call link).
  late final Map<String, dynamic>? _chat = _chatOfCall();

  /// Messages in it the user has not seen.
  int _unread = 0;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _unreadSub;

  Map<String, dynamic>? _chatOfCall() {
    final call = widget.call;
    final me = FirebaseAuth.instance.currentUser?.uid;
    if (me == null || call.isLink) return null;
    if (call.isGroup) {
      final group = call.groupId ?? '';
      if (group.isEmpty) return null;
      return {'type': 'groupMessage', 'groupId': group};
    }
    final peer =
        widget.otherUser?.uid ??
        (call.callerId == me ? call.receiverId : call.callerId) ??
        '';
    if (peer.isEmpty) return null;
    return {
      'type': 'message',
      'chatId': ChatRepository.chatIdFor(me, peer),
      'fromUserId': peer,
    };
  }

  void _watchChat() {
    final chat = _chat;
    final me = FirebaseAuth.instance.currentUser?.uid;
    if (chat == null || me == null) return;
    final group = chat['groupId'];
    _unreadSub = FirebaseFirestore.instance
        .collection(group != null ? 'groups' : 'chats')
        .doc((group ?? chat['chatId']) as String)
        .live()
        .listen((doc) {
          final counts = doc.data()?['unreadCount'];
          final mine = counts is Map ? counts[me] : null;
          final unread = mine is num ? mine.toInt() : 0;
          if (mounted && unread != _unread) setState(() => _unread = unread);
        }, onError: (Object _) {});
  }

  void _openChat() {
    final chat = _chat;
    if (chat != null) unawaited(NotificationService.instance.openChat(chat));
  }

  // ── Minimized ─────────────────────────────────────────────────────────────

  bool _showing = true;

  /// The call was minimized into the app, or opened again.
  void _onSession() {
    final showing = CallSession.instance.showing;
    if (showing == _showing || !mounted) return;
    super.setState(() => _showing = showing);
    // Only the call itself is upright-only, not the rest of the app.
    SystemChrome.setPreferredOrientations(
      showing ? [DeviceOrientation.portraitUp] : DeviceOrientation.values,
    );
  }

  /// The call bar and the small window show the same state as this screen.
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    CallSession.instance.changed();
  }

  bool get isVideo => widget.call.type == CallType.video;
  bool get isMuted => _isMuted;

  /// Who the call is with.
  String get title => widget.call.isGroup
      ? (widget.groupName ?? 'Group Call'.tr)
      : (widget.otherUser?.name ?? widget.groupName ?? '');

  /// How long the call has run, or what it is waiting for.
  String get statusLabel => _connectFailed
      ? 'Could not connect'.tr
      : _peerGoneSince != null || _isReconnecting
      ? 'Reconnecting...'.tr
      : _isConnecting
      ? (_joined && widget.call.isGroup
            ? 'Waiting for others...'.tr
            : 'Connecting...'.tr)
      : _formatDuration(_durationSeconds);

  /// The call in a small window over the app: the other side's picture and,
  /// in the [corner], the small view of the call screen.
  Widget buildSmallPicture({Alignment corner = Alignment.bottomRight}) {
    final track = widget.call.isGroup
        ? (_presenterTrack ??
              _participantVideos.values.whereType<VideoTrack>().firstOrNull)
        : _bigTrack;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (track == null)
          ColoredBox(
            color: AppColors.callPanel,
            child: Center(
              child: AppAvatar(
                imageUrl: widget.call.isGroup
                    ? widget.groupImage
                    : widget.otherUser?.profilePic,
                name: title,
                radius: 28,
              ),
            ),
          )
        else
          IgnorePointer(
            child: VideoTrackRenderer(
              track,
              key: ValueKey('mini-${track.hashCode}'),
              fit: _presenterTrack != null || (_remoteIsScreen && !_swapped)
                  ? VideoViewFit.contain
                  : VideoViewFit.cover,
            ),
          ),
        ?_buildPipCorner(corner),
      ],
    );
  }

  /// The app is drawn in the picture-in-picture window. ([_isInPipMode] is
  /// also set with the notification shade down, or on the way out.)
  bool _isSmallWindow(BuildContext context) {
    final view = View.of(context);
    return view.physicalSize.width < view.display.size.width * 0.9;
  }

  /// The small view inside a small window: a third of its width and of its
  /// height (so a ninth of its size), however big the window is made.
  Widget? _buildPipCorner(Alignment corner) {
    final track = _smallWindowTrack;
    if (track == null || !isVideo) return null;
    // My camera is off: an empty box would only hide the other person.
    if (identical(track, _localVideoTrack) &&
        (_isCameraOff || _videoPausedForNetwork)) {
      return null;
    }
    return IgnorePointer(
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: LayoutBuilder(
          builder: (context, box) => Align(
            alignment: corner,
            child: Container(
              width: (box.maxWidth + 12) / 3,
              height: (box.maxHeight + 12) / 3,
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(8),
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.white38),
              ),
              clipBehavior: Clip.antiAlias,
              child: VideoTrackRenderer(
                track,
                key: ValueKey('corner-${track.hashCode}'),
                fit: VideoViewFit.cover,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive && mounted) {
      setState(() => _isInPipMode = true);
    } else if (state == AppLifecycleState.resumed && mounted) {
      setState(() => _isInPipMode = false);
    }
  }

  // ── Connect to LiveKit room ────────────────────────────────────────────────

  /// This phone is in the call room (the other side may still be joining).
  bool _joined = false;

  /// Someone else is in the room too: only then does the call count as
  /// connected (the timer runs and "Connecting..." goes away), on both
  /// phones at the same moment.
  bool _peerJoined = false;

  /// When this phone joined, to give up if nobody else ever does.
  DateTime? _joinedAt;
  bool _connectFailed = false;

  static const Duration _waitForPeer = Duration(seconds: 45);

  Future<void> _connectToRoom() async {
    if (_isEnding) return;
    // A call takes over the microphone: leave any group voice room.
    if (VoiceRoomService.instance.active) {
      await VoiceRoomService.instance.leave();
      // leave() stops the shared foreground service; the call needs it.
      await PipService.startCallForegroundService();
    }
    if (_connectFailed && mounted) setState(() => _connectFailed = false);
    Object? lastError;
    // A dropped packet or a slow network on the first try should not end
    // the call: try a few times before asking the user.
    for (var attempt = 0; attempt < 3; attempt++) {
      if (!mounted || _isEnding) return;
      if (attempt > 0) {
        await Future.delayed(Duration(milliseconds: 800 * attempt));
        if (!mounted || _isEnding) return;
      }
      try {
        await _connectOnce();
        return;
      } catch (e) {
        lastError = e;
        debugPrint('call connect attempt ${attempt + 1} failed: $e');
        // A token that failed (or expired) is fetched again.
        CallPrep.forget(widget.call.roomName);
      }
    }
    if (!mounted || _isEnding) return;
    // Recorded (no personal data) to find out why calls fail to connect.
    unawaited(
      FirebaseCrashlytics.instance
          .recordError(
            lastError ?? 'unknown',
            null,
            reason: 'call connect failed',
            fatal: false,
          )
          .catchError((_) {}),
    );
    // Stay in the call: the other person is not hung up on. The user can
    // try again or end it.
    setState(() => _connectFailed = true);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Could not connect the call. Check your connection.'.tr),
        backgroundColor: AppColors.error,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.all(12),
        duration: const Duration(seconds: 30),
        action: SnackBarAction(
          label: 'Retry'.tr,
          textColor: Colors.white,
          onPressed: _connectToRoom,
        ),
      ),
    );
  }

  Future<void> _connectOnce() async {
    final tokenData = await CallPrep.token(widget.call.roomName);
    if (!mounted || _isEnding) return;

    // A retry must not leak the previous room.
    _room?.removeListener(_onRoomChanged);
    try {
      await _room?.disconnect();
    } catch (_) {}

    final roomOptions = RoomOptions(
      defaultVideoPublishOptions: VideoPublishOptions(
        // Three layers (540p / 360p / 180p): the server forwards each
        // receiver the best layer their connection can carry, so one weak
        // phone never drags the others down.
        simulcast: true,
        videoSimulcastLayers: const [
          VideoParametersPresets.h180_169,
          VideoParametersPresets.h360_169,
        ],
        videoEncoding: const VideoEncoding(
          maxBitrate: 800 * 1000,
          maxFramerate: 24,
        ),
        // When bandwidth drops, lower the resolution before the frame
        // rate: a softer picture that keeps moving beats a slideshow.
        degradationPreference: DegradationPreference.maintainFramerate,
      ),
      // Voice first: DTX sends nothing during silence and RED repeats
      // audio packets, so lost packets do not become gaps in speech.
      // Background noise, echo and rumble filtered on the phone.
      defaultAudioCaptureOptions: const AudioCaptureOptions(
        noiseSuppression: true,
        echoCancellation: true,
        autoGainControl: true,
        highPassFilter: true,
        voiceIsolation: true,
        typingNoiseDetection: true,
      ),
      defaultAudioPublishOptions: const AudioPublishOptions(
        dtx: true,
        red: true,
      ),
      defaultCameraCaptureOptions: const CameraCaptureOptions(
        params: VideoParametersPresets.h540_169,
      ),
      // Receive only the resolution actually shown, and stop sending
      // layers nobody is watching: both save data on weak connections.
      adaptiveStream: true,
      dynacast: true,
    );

    final room = Room(roomOptions: roomOptions);
    _room = room;
    room.addListener(_onRoomChanged);

    await room.connect(
      tokenData['url']!,
      tokenData['token']!,
      connectOptions: const ConnectOptions(
        autoSubscribe: true,
        rtcConfiguration: RTCConfiguration(
          iceTransportPolicy: RTCIceTransportPolicy.all,
        ),
      ),
      fastConnectOptions: FastConnectOptions(
        microphone: const TrackOption(enabled: true),
        camera: TrackOption(enabled: widget.call.type == CallType.video),
      ),
    );
    if (!mounted || _isEnding) {
      await room.disconnect();
      return;
    }
    _joined = true;
    _joinedAt = DateTime.now();

    _durationTimer?.cancel();
    _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      // Poll the connection score too: quality changes do not always
      // arrive as a room notification.
      _trackQuality();
      _checkPeer();
      _watchPeerLeft();
      // A headset connected mid-call shows up even if the change event
      // was missed.
      if (_durationSeconds % 3 == 0) unawaited(_refreshOutputs());
      if (_peerJoined) setState(() => _durationSeconds++);
    });
    _checkPeer();

    // The rest only improves the call; none of it may end it.
    try {
      await PipService.setCallActive(
        true,
        video: widget.call.type == CallType.video,
      );
      await PipService.startCallForegroundService();
    } catch (e) {
      debugPrint('call foreground service: $e');
    }
    try {
      if (widget.call.type == CallType.voice) {
        _isSpeakerOn = false;
        await AudioManager.instance.setSpeakerOutputPreferred(
          false,
          force: false,
        );
      } else {
        _isSpeakerOn = true;
        await AudioManager.instance.setSpeakerOutputPreferred(
          true,
          force: true,
        );
      }
    } catch (e) {
      debugPrint('call audio route: $e');
    }
    _route = _isSpeakerOn ? 'speaker' : 'earpiece';
    // Accepted from the notification, the permission may not have been
    // asked yet; with it the call can list Bluetooth headsets. WebRTC's
    // audio switch only looks for Bluetooth if the permission was there
    // when it was made, so it is rebuilt once the permission is granted.
    if (await Permission.bluetoothConnect.isGranted) {
      await PipService.refreshBluetooth();
    } else {
      unawaited(
        Permission.bluetoothConnect.request().then((s) async {
          if (!s.isGranted || !mounted) return;
          await PipService.refreshBluetooth();
          // The new switch needs a moment to find a connected headset.
          await Future.delayed(const Duration(milliseconds: 600));
          if (mounted) unawaited(_refreshOutputs(initial: true));
        }),
      );
    }
    _deviceSub ??= Hardware.instance.onDeviceChange.stream.listen(
      (_) => unawaited(_refreshOutputs()),
    );
    // Android: our own list (Bluetooth headsets by name, also ones that
    // WebRTC's switch does not see) and an event the moment one connects.
    _nativeDeviceSub ??= PipService.audioOutputChanges.listen((_) {
      // The new headset needs a moment before it can take the sound.
      Future.delayed(const Duration(milliseconds: 700), () {
        if (mounted) unawaited(_refreshOutputs());
      });
    });
    unawaited(PipService.watchAudioOutputs(true));
    await _refreshOutputs(initial: true);
    // Voice and video: Mute, the audio output and End on the notification.
    unawaited(_updateNotification());
    _updateProximity();
    if (mounted) setState(() {});
  }

  MediaDevice? get _currentOutput =>
      _outputs.where((d) => d.deviceId == _route).firstOrNull;

  /// 'earpiece', 'speaker', 'bt' or 'wired' for any output id.
  static String _kind(String id) {
    if (id == 'bluetooth' || id.startsWith('bt')) return 'bt';
    if (id == 'wired-headset' || id.startsWith('wired')) return 'wired';
    return id;
  }

  /// Reads the connected audio outputs. A headset that is plugged in or
  /// connects during the call takes the sound at once (like WhatsApp); when
  /// the one in use goes away the call falls back to the speaker (video) or
  /// the earpiece (voice).
  Future<void> _refreshOutputs({bool initial = false}) async {
    List<MediaDevice> list;
    String? current;
    final native = await PipService.audioOutputs();
    if (native != null) {
      list = [
        for (final o in native.outputs)
          MediaDevice(o.id, o.name, 'audiooutput', o.kind),
      ];
      current = native.current;
    } else {
      try {
        list = [
          for (final d in await Hardware.instance.audioOutputs())
            MediaDevice(d.deviceId, d.label, d.kind, _kind(d.deviceId)),
        ];
      } catch (_) {
        return;
      }
    }
    if (!mounted) return;
    final before = _outputs.map((d) => d.deviceId).toSet();
    final now = list.map((d) => d.deviceId).toSet();
    _outputs = list;
    String? next;
    // A headset that has just appeared (or is there when the call starts)
    // takes over; Bluetooth before wired.
    for (final kind in const ['bt', 'wired']) {
      final fresh = list.where(
        (d) =>
            d.groupId == kind &&
            (initial || !before.contains(d.deviceId)) &&
            // Already on another headset of this kind: stay there.
            !(initial && _kind(_route) == kind && now.contains(_route)),
      );
      if (fresh.isNotEmpty) {
        next = fresh.first.deviceId;
        break;
      }
    }
    if (next == null && !now.contains(_route) && now.isNotEmpty) {
      // Same headset, new id (it reconnected): keep it.
      final same = list.where((d) => d.groupId == _kind(_route));
      if (same.isNotEmpty && _kind(_route) != _route) {
        next = same.first.deviceId;
      } else {
        next = widget.call.type == CallType.video || !now.contains('earpiece')
            ? 'speaker'
            : 'earpiece';
      }
    }
    if (next != null && next != _route) {
      await _selectRoute(next);
    } else {
      // Android switched by itself (e.g. the headset's own button): follow.
      if (current != null && current != _route && now.contains(current)) {
        _route = current;
        _isSpeakerOn = current == 'speaker';
        _updateProximity();
        unawaited(_updateNotification());
      }
      setState(() {});
    }
  }

  Future<void> _selectRoute(String id) async {
    _route = id;
    _isSpeakerOn = id == 'speaker';
    try {
      await AudioManager.instance.setSpeakerOutputPreferred(
        _isSpeakerOn,
        force: _isSpeakerOn,
      );
      if (Platform.isAndroid) {
        // After WebRTC's own switch has had its say: the exact device,
        // so "Earpiece" still works with a headset connected.
        await PipService.selectAudioOutput(id);
        Future.delayed(const Duration(milliseconds: 500), () {
          if (mounted && _route == id) PipService.selectAudioOutput(id);
        });
      } else if (!_isSpeakerOn) {
        await rtc.Helper.selectAudioOutput(id);
      }
    } catch (e) {
      debugPrint('audio output $id: $e');
    }
    _updateProximity();
    if (mounted) setState(() {});
    await _updateNotification();
  }

  /// The name of where the sound goes now ("Galaxy Buds2", "Speaker").
  String get _outputLabel {
    final d = _currentOutput;
    if (d != null) return _routeName(d);
    return _isSpeakerOn ? 'Speaker'.tr : 'Earpiece'.tr;
  }

  Future<void> _updateNotification() async {
    if (_isEnding) return;
    await PipService.showCallNotification(
      callerName: widget.call.isGroup
          ? (widget.groupName ?? 'Group Call'.tr)
          : (widget.otherUser?.name ?? 'Call'.tr),
      isVideo: widget.call.type == CallType.video,
      isMuted: _isMuted,
      output: _outputLabel,
    );
  }

  /// The outputs offered in the picker, in a fixed order. Some phones
  /// report only the device in use: the earpiece and speaker are always
  /// offered (the earpiece only on voice-capable phones' voice calls too).
  List<MediaDevice> get _pickable {
    final ids = _outputs.map((d) => d.deviceId).toSet();
    const order = ['bt', 'wired', 'earpiece', 'speaker'];
    return [
      ..._outputs,
      for (final id in const ['earpiece', 'speaker'])
        if (!ids.contains(id)) MediaDevice(id, '', 'audiooutput', id),
    ]..sort(
      (a, b) => order
          .indexOf(a.groupId ?? '')
          .compareTo(order.indexOf(b.groupId ?? '')),
    );
  }

  /// The notification's audio button: on to the next output.
  Future<void> nextOutput() async {
    await _refreshOutputs();
    final list = _pickable;
    if (list.isEmpty) return;
    final i = list.indexWhere((d) => d.deviceId == _route);
    await _selectRoute(list[(i + 1) % list.length].deviceId);
  }

  static IconData _routeIcon(String id) => switch (_kind(id)) {
    'bt' => Icons.bluetooth_audio_rounded,
    'wired' => Icons.headphones_rounded,
    'earpiece' => Icons.phone_in_talk_rounded,
    _ => Icons.volume_up_rounded,
  };

  String _routeName(MediaDevice d) => switch (_kind(d.deviceId)) {
    'earpiece' => 'Earpiece'.tr,
    'speaker' => 'Speaker'.tr,
    'wired' => d.label.trim().isEmpty ? 'Headphones'.tr : d.label.trim(),
    _ =>
      d.label.trim().isEmpty || d.label.toLowerCase() == 'bluetooth'
          ? 'Bluetooth'.tr
          : d.label.trim(),
  };

  /// The speaker button: lists where the sound can go (earpiece, speaker,
  /// Bluetooth, wired headphones) to pick one.
  Future<void> _onSpeakerPressed() async {
    await _refreshOutputs();
    if (!mounted) return;
    final devices = _pickable;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.callPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Audio output'.tr,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            for (final d in devices)
              ListTile(
                leading: Icon(_routeIcon(d.deviceId), color: Colors.white),
                title: Text(
                  _routeName(d),
                  style: const TextStyle(color: Colors.white),
                ),
                trailing: d.deviceId == _route
                    ? const Icon(Icons.check_rounded, color: AppColors.primary)
                    : null,
                onTap: () => Navigator.pop(ctx, d.deviceId),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked != null && picked != _route) await _selectRoute(picked);
  }

  /// Marks the call connected once someone else is in the room; gives up
  /// (1:1) if the other phone never manages to join.
  void _checkPeer() {
    final room = _room;
    if (room == null || !_joined || _peerJoined || !mounted) return;
    if (room.remoteParticipants.isNotEmpty) {
      setState(() {
        _peerJoined = true;
        _isConnecting = false;
      });
      return;
    }
    final since = _joinedAt;
    if (!widget.call.isGroup &&
        !_isEnding &&
        since != null &&
        DateTime.now().difference(since) > _waitForPeer) {
      showAppSnack(
        context,
        'The other phone could not connect to the call'.tr,
        error: true,
      );
      handleEnd();
    }
  }

  // ── Dropped connections ───────────────────────────────────────────────────

  /// When the other person (1:1) left the room without hanging up: their
  /// internet went away or their app died.
  DateTime? _peerGoneSince;
  static const Duration _peerGrace = Duration(seconds: 12);

  /// 1:1: the other phone vanished from the room. Give it a few seconds to
  /// come back (a network switch), then end the call here too, instead of
  /// both phones sitting in a silent call.
  void _watchPeerLeft() {
    final room = _room;
    if (room == null || widget.call.isGroup || !_peerJoined || _isEnding) {
      return;
    }
    if (room.connectionState.name != 'connected') return;
    if (room.remoteParticipants.isNotEmpty) {
      if (_peerGoneSince != null) setState(() => _peerGoneSince = null);
      return;
    }
    final since = _peerGoneSince ??= DateTime.now();
    if (DateTime.now().difference(since) >= _peerGrace) {
      showAppSnack(
        context,
        '${widget.otherUser?.name ?? 'The other person'} lost connection. '
        'Call ended',
      );
      handleEnd();
    } else if (mounted) {
      setState(() {});
    }
  }

  bool _rejoining = false;
  static const Duration _rejoinFor = Duration(seconds: 30);

  /// This phone lost the call (no internet for longer than LiveKit waits).
  /// Keeps trying to join again for [_rejoinFor]; if that fails the call
  /// is ended, which tells the other phone too (sent once back online).
  Future<void> _rejoinAfterDrop() async {
    if (_rejoining) return;
    _rejoining = true;
    if (mounted) setState(() => _isReconnecting = true);
    final until = DateTime.now().add(_rejoinFor);
    while (mounted && !_isEnding && DateTime.now().isBefore(until)) {
      try {
        await _connectOnce().timeout(const Duration(seconds: 10));
        if (_room?.connectionState.name == 'connected') {
          _rejoining = false;
          if (mounted) setState(() => _isReconnecting = false);
          return;
        }
      } catch (e) {
        debugPrint('rejoin failed: $e');
        CallPrep.forget(widget.call.roomName);
      }
      await Future.delayed(const Duration(seconds: 2));
    }
    _rejoining = false;
    if (!mounted || _isEnding) return;
    showAppSnack(context, 'Call ended: no internet connection'.tr, error: true);
    await handleEnd();
  }

  static bool _isWeak(ConnectionQuality q) =>
      q == ConnectionQuality.poor || q == ConnectionQuality.lost;

  /// Reads LiveKit's connection-quality scores and protects the call when
  /// the network gets weak: audio matters most, so our own video is paused
  /// first and brought back automatically once the link has recovered.
  void _trackQuality() {
    final room = _room;
    if (room == null) return;
    final mine =
        room.localParticipant?.connectionQuality ?? ConnectionQuality.unknown;
    var theirs = ConnectionQuality.unknown;
    for (final p in room.remoteParticipants.values) {
      // 1:1: the other person; group: the weakest link.
      if (theirs == ConnectionQuality.unknown ||
          p.connectionQuality.index < theirs.index) {
        theirs = p.connectionQuality;
      }
    }
    // A "weak" score has to last before it is shown: LiveKit's scores dip
    // for a moment while a call starts, after the camera changes and during
    // silence (no audio is sent), and on a good network the note used to
    // appear for nothing.
    final now = DateTime.now();
    _myWeakSince = _isWeak(mine) ? (_myWeakSince ?? now) : null;
    _theirWeakSince = _isWeak(theirs) ? (_theirWeakSince ?? now) : null;
    if (mine == _myQuality && theirs == _theirQuality) return;
    final wasWeak = _isWeak(_myQuality);
    _myQuality = mine;
    _theirQuality = theirs;

    if (widget.call.type != CallType.video) return;
    if (_isWeak(mine) != wasWeak || _qualityTimer == null) {
      // Act only if the state holds for a while (no flapping).
      _qualityTimer?.cancel();
      _qualityTimer = Timer(const Duration(seconds: 8), _applyQuality);
    }
  }

  /// Capture settings for each tier below "paused".
  static const List<VideoParameters> _tierParams = [
    VideoParametersPresets.h540_169,
    VideoParametersPresets.h360_169,
    VideoParametersPresets.h180_169,
  ];

  /// Matches what the camera sends to this phone's connection: one step
  /// down at a time while it is weak, one step back up at a time once it has
  /// been good for a while. Video is only paused when the link is lost, so
  /// most bad patches just make the picture softer for a moment.
  Future<void> _applyQuality() async {
    final local = _room?.localParticipant;
    if (!mounted || local == null || widget.call.type != CallType.video) {
      return;
    }
    // The user turned the camera off themselves: leave it alone.
    if (_isCameraOff && !_videoPausedForNetwork) return;

    final target = switch (_myQuality) {
      ConnectionQuality.lost => 3,
      ConnectionQuality.poor => (_videoTier + 1).clamp(1, 2),
      ConnectionQuality.good ||
      ConnectionQuality.excellent => (_videoTier - 1).clamp(0, 3),
      _ => _videoTier,
    };
    if (target == _videoTier) return;
    final from = _videoTier;
    _videoTier = target;

    try {
      if (target == 3) {
        _videoPausedForNetwork = true;
        _isCameraOff = true;
        await local.setCameraEnabled(false);
      } else {
        if (from == 3) {
          _videoPausedForNetwork = false;
          _isCameraOff = false;
          await local.setCameraEnabled(true);
        }
        for (final pub in local.videoTrackPublications) {
          final track = pub.track;
          if (track is LocalVideoTrack && pub.source == TrackSource.camera) {
            await track.restartTrack(
              CameraCaptureOptions(
                cameraPosition: _isFrontCamera
                    ? CameraPosition.front
                    : CameraPosition.back,
                params: _tierParams[target],
              ),
            );
          }
        }
      }
    } catch (e) {
      debugPrint('video quality change failed: $e');
    }
    if (mounted) setState(() {});

    // Keep stepping while the condition lasts (e.g. 540p → 360p → 180p).
    _qualityTimer?.cancel();
    if (_isWeak(_myQuality) && _videoTier < 3 ||
        !_isWeak(_myQuality) && _videoTier > 0) {
      _qualityTimer = Timer(
        Duration(seconds: _isWeak(_myQuality) ? 4 : 10),
        _applyQuality,
      );
    }
  }

  DateTime? _myWeakSince;
  DateTime? _theirWeakSince;
  static const Duration _weakFor = Duration(seconds: 8);

  bool _lasted(DateTime? since) {
    if (since == null) return false;
    final joined = _joinedAt;
    // Nothing in the first seconds of the call: scores start low.
    if (joined != null &&
        DateTime.now().difference(joined) < const Duration(seconds: 12)) {
      return false;
    }
    return DateTime.now().difference(since) >= _weakFor;
  }

  String? get _networkNote {
    if (_videoPausedForNetwork) {
      return 'Weak connection. Your video is paused to keep the call going'.tr;
    }
    if (_lasted(_myWeakSince)) return 'Your connection is weak'.tr;
    if (_lasted(_theirWeakSince)) {
      final who = widget.call.isGroup
          ? "Someone's"
          : "${widget.otherUser?.name ?? 'Their'}'s";
      return '$who connection is weak';
    }
    return null;
  }

  IconData get _signalIcon => switch (_myQuality) {
    ConnectionQuality.excellent => Icons.signal_cellular_alt_rounded,
    ConnectionQuality.good => Icons.signal_cellular_alt_2_bar_rounded,
    ConnectionQuality.poor => Icons.signal_cellular_alt_1_bar_rounded,
    ConnectionQuality.lost =>
      Icons.signal_cellular_connected_no_internet_0_bar_rounded,
    ConnectionQuality.unknown => Icons.signal_cellular_alt_rounded,
  };

  void _onRoomChanged() {
    if (!mounted) return;

    final roomState = _room?.connectionState;
    if (roomState?.name == 'reconnecting') {
      setState(() => _isReconnecting = true);
    } else if (roomState?.name == 'connected') {
      setState(() => _isReconnecting = false);
    } else if (roomState?.name == 'disconnected' &&
        _joined &&
        !_isEnding &&
        !_rejoining) {
      // LiveKit gave up resuming (the internet was gone too long): join
      // again for a while, then end the call on both sides.
      unawaited(_rejoinAfterDrop());
    }

    _trackQuality();
    _checkPeer();
    _watchPeerLeft();
    _announceRecording();

    // Build map of all remote participants and their video tracks
    final newVideos = <String, VideoTrack?>{};
    final newNames = <String, String>{};
    var remoteScreen = false;
    VideoTrack? remoteCamera;
    String? presenter;
    VideoTrack? presenterTrack;

    for (final entry in (_room?.remoteParticipants ?? {}).entries) {
      final uid = entry.key;
      final participant = entry.value;

      VideoTrack? screen;
      VideoTrack? camera;
      for (final pub in participant.videoTrackPublications) {
        if (pub.track == null || pub.muted) continue;
        if (pub.source == TrackSource.screenShareVideo) {
          screen = pub.track as VideoTrack;
        } else {
          camera ??= pub.track as VideoTrack;
        }
      }
      // A shared screen is the main picture; the camera moves to the
      // small window (1:1 calls).
      if (screen != null) remoteScreen = true;
      remoteCamera ??= screen != null ? camera : null;
      if (widget.call.isGroup && screen != null && presenterTrack == null) {
        // Group: the screen goes above the grid; their tile keeps the
        // camera.
        presenter = uid;
        presenterTrack = screen;
      }
      final video = widget.call.isGroup ? camera : (screen ?? camera);
      newVideos[uid] = video;
      newNames[uid] = ContactNames.of(uid) ?? participant.name ?? uid;
    }

    // Local video
    VideoTrack? localVideo;
    var sharing = false;
    for (final pub in _room!.localParticipant?.videoTrackPublications ?? []) {
      if (pub.track == null) continue;
      if (pub.source == TrackSource.screenShareVideo) {
        // My own preview stays on the camera, never the shared screen.
        sharing = true;
        continue;
      }
      localVideo ??= pub.track as VideoTrack;
    }

    setState(() {
      _participantVideos.clear();
      _participantVideos.addAll(newVideos);
      _participantNames.clear();
      _participantNames.addAll(newNames);
      _localVideoTrack = localVideo;
      _isSharingScreen = sharing;
      _remoteIsScreen = remoteScreen && !widget.call.isGroup;
      _remoteCameraTrack = _remoteIsScreen ? remoteCamera : null;
      _presenter = presenter;
      _presenterTrack = presenterTrack;
      // 1:1 calls show the first (only) other person full screen.
      if (newVideos.isNotEmpty) {
        _remoteVideoTrack = newVideos.values.first;
      }
    });
  }

  void _watchCallStatus() {
    _callStatusSubscription = _callService.streamCall(widget.call.id).listen((
      call,
    ) {
      if (!mounted || call == null) return;
      // 1:1: the other side hung up (or declined on another device).
      if (call.status == CallStatus.ended ||
          (!widget.call.isGroup && call.status == CallStatus.declined)) {
        _disconnectAndPop();
      }
    });
  }

  // ── Controls ──────────────────────────────────────────────────────────────
  Future<void> toggleMute() async {
    final localParticipant = _room?.localParticipant;
    if (localParticipant == null) return;
    _isMuted = !_isMuted;
    await localParticipant.setMicrophoneEnabled(!_isMuted);
    if (mounted) setState(() {});

    await _updateNotification();
  }

  /// Speaker on / off (also used by the call notification's button).
  Future<void> toggleSpeaker() async {
    if (_isSpeakerOn) {
      final back = _outputs
          .map((d) => d.deviceId)
          .firstWhere(
            (id) => _kind(id) == 'bt' || _kind(id) == 'wired',
            orElse: () => 'earpiece',
          );
      await _selectRoute(back);
    } else {
      await _selectRoute('speaker');
    }
  }

  Future<void> _toggleCamera() async {
    final localParticipant = _room?.localParticipant;
    if (localParticipant == null) return;

    _videoPausedForNetwork = false;
    _videoTier = 0;
    _isCameraOff = !_isCameraOff;
    await localParticipant.setCameraEnabled(!_isCameraOff);
    setState(() {});
  }

  /// Starts or stops showing this phone's screen to the call.
  Future<void> _toggleScreenShare() async {
    final me = _room?.localParticipant;
    if (me == null) return;

    if (_isSharingScreen) {
      try {
        await me.setScreenShareEnabled(false);
      } catch (_) {}
      await PipService.setScreenShare(false);
      if (mounted) setState(() => _isSharingScreen = false);
      return;
    }

    if (!Platform.isAndroid) {
      // iOS needs a separate "broadcast" app extension, not set up yet.
      showAppSnack(context, 'Screen sharing is not available on iPhone yet'.tr);
      return;
    }

    try {
      // 1. Android's own "start recording or casting?" prompt.
      final allowed = await rtc.Helper.requestCapturePermission();
      if (!allowed) return;
      // 2. Only now may the service take the screen-capture type.
      if (!await PipService.setScreenShare(true)) {
        throw StateError('screen share service refused');
      }
      // 3. Publish the screen; modest frame rate keeps weak networks alive.
      await me.setScreenShareEnabled(
        true,
        screenShareCaptureOptions: const ScreenShareCaptureOptions(
          maxFrameRate: 15,
        ),
      );
      if (mounted) setState(() => _isSharingScreen = true);
    } catch (e) {
      debugPrint('screen share failed: $e');
      await PipService.setScreenShare(false);
      if (mounted) {
        setState(() => _isSharingScreen = false);
        showAppSnack(context, 'Could not share your screen'.tr, error: true);
      }
    }
  }

  Future<void> _flipCamera() async {
    final localParticipant = _room?.localParticipant;
    if (localParticipant == null) return;

    _isFrontCamera = !_isFrontCamera;

    for (final pub in localParticipant.videoTrackPublications) {
      final track = pub.track;
      if (track is LocalVideoTrack) {
        await track.setCameraPosition(
          _isFrontCamera ? CameraPosition.front : CameraPosition.back,
        );
        break;
      }
    }

    setState(() {});
  }

  Future<void> handleEnd() async {
    if (_isEnding) return;
    _isEnding = true;
    if (_recorder.recording) await _toggleRecording();
    // A call link stays open for the others (and for joining again later).
    if (!widget.call.isLink) {
      try {
        await _callService
            .endCall(widget.call.id)
            .timeout(const Duration(seconds: 4));
      } catch (_) {}
    }
    await _disconnectAndPop();
  }

  // ── Recording (Android) ────────────────────────────────────────────────────

  final CallRecorder _recorder = CallRecorder();

  /// Names of the other people recording this call right now.
  List<String> get _othersRecording => [
    for (final p
        in _room?.remoteParticipants.values ?? const <RemoteParticipant>[])
      if (p.attributes['rec'] == '1')
        ContactNames.of(p.identity) ?? (p.name.isEmpty ? p.identity : p.name),
  ];

  Future<void> _toggleRecording() async {
    final me = _room?.localParticipant;
    if (_recorder.recording) {
      final file = await _recorder.stop();
      try {
        await me?.setAttributes({'rec': ''});
      } catch (_) {}
      if (mounted) {
        setState(() {});
        if (file != null) {
          showAppSnack(context, 'Recording saved in Amigos/Media/Calls'.tr);
        }
      }
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Record this call?'.tr),
        content: Text(
          'Everyone in the call will see that you are recording. Make sure '
                  'they agree; recording without consent may be illegal.'
              .tr,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Record'.tr),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      rtc.MediaStreamTrack? video;
      final remote = _remoteVideoTrack;
      // Voice calls record sound only.
      if (remote != null && widget.call.type == CallType.video) {
        video = remote.mediaStreamTrack;
      }
      await _recorder.start(videoTrack: video);
    } catch (e) {
      debugPrint('recording failed: $e');
      if (_recorder.recording) await _recorder.stop();
      if (mounted) {
        setState(() {});
        showAppSnack(context, 'Could not start recording'.tr, error: true);
      }
      return;
    }
    // Tells the others' phones to show "… is recording". Not fatal if it
    // fails: the recording itself is running.
    try {
      await me?.setAttributes({'rec': '1'});
    } catch (e) {
      debugPrint('recording notice not sent: $e');
    }
    if (mounted) setState(() {});
  }

  Future<void> _disconnectAndPop() async {
    unawaited(AmigosNative.proximityScreenOff(false));
    if (!_isConnecting) {
      unawaited(CallLog.ended(widget.call.id, _durationSeconds));
    }
    _durationTimer?.cancel();
    _callStatusSubscription?.cancel();
    await PipService.dismissCallNotification();
    unawaited(PipService.watchAudioOutputs(false));

    try {
      await _room?.disconnect();
    } catch (_) {}

    await PipService.setCallActive(false);

    await PipService.stopCallForegroundService();

    WakelockPlus.disable();

    if (mounted && !_popped) {
      _popped = true;
      CallSession.instance.end(widget);
    }
  }

  /// Another call was answered: this one is over. (Its room closes when the
  /// screen goes.)
  void endForAnotherCall() {
    if (_isEnding) return;
    _isEnding = true;
    if (!_isConnecting) {
      unawaited(CallLog.ended(widget.call.id, _durationSeconds));
    }
    if (!widget.call.isLink) {
      unawaited(_callService.endCall(widget.call.id).catchError((_) {}));
    }
  }

  @override
  void dispose() {
    unawaited(AmigosNative.proximityScreenOff(false));
    _deviceSub?.cancel();
    _nativeDeviceSub?.cancel();
    CallPrep.forget(widget.call.roomName);
    _qualityTimer?.cancel();
    _durationTimer?.cancel();
    _callStatusSubscription?.cancel();
    _unreadSub?.cancel();
    PipService.setCallActive(false);
    PipService.stopCallForegroundService();
    _room?.removeListener(_onRoomChanged);
    _room?.disconnect();
    WakelockPlus.disable();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    CallSession.instance.removeListener(_onSession);
    if (identical(ActiveCallScreenState.activeInstance, this)) {
      ActiveCallScreenState.activeInstance = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  String _formatDuration(int seconds) {
    final m = (seconds ~/ 60).toString().padLeft(2, '0');
    final s = (seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    // Minimized: nothing to draw here (the small window has the picture).
    if (!_showing) return const ColoredBox(color: Colors.black);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemBars.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        // Replying to a message must not squash the call.
        resizeToAvoidBottomInset: false,
        body: Stack(
          fit: StackFit.expand,
          children: [
            // Remote video or voice background. On a video call, tapping it
            // hides / shows everything except the camera previews.
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: isVideo
                  ? () => setState(() => _controlsVisible = !_controlsVisible)
                  : null,
              child: isVideo
                  ? (widget.call.isGroup
                        ? _buildGroupVideoGrid()
                        : (_bigTrack != null
                              ? IgnorePointer(
                                  child: VideoTrackRenderer(
                                    _bigTrack!,
                                    // A fresh view per track so the swap
                                    // never shows a stale frame.
                                    key: ValueKey('big-${_bigTrack.hashCode}'),
                                    fit: _remoteIsScreen && !_swapped
                                        ? VideoViewFit.contain
                                        : VideoViewFit.cover,
                                  ),
                                )
                              : _buildVoiceBackground()))
                  : _buildVoiceBackground(),
            ),

            // Only show controls when NOT in PiP mode
            if (!_isInPipMode) ...[
              // Reconnecting overlay (always shown, even with controls hidden)
              if (_isReconnecting) _buildReconnectingOverlay(),
              // Top bar + bottom controls fade away when the video is tapped
              IgnorePointer(
                ignoring: !_controlsVisible,
                child: AnimatedOpacity(
                  opacity: _controlsVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 220),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [_buildTopBar(), _buildBottomControls(isVideo)],
                  ),
                ),
              ),
            ],

            // My own camera preview — drag it anywhere; it settles into the
            // nearest corner so it never covers the middle of the picture.
            // Above the controls layer: on a phone the top bar's row used to
            // sit over it and take the finger, so it could not be dragged or
            // tapped (a mouse in the emulator happened to miss that row).
            // Picture-in-picture: the same view, at a ninth of the window.
            if (_isInPipMode) ...[
              if (_isSmallWindow(context))
                ?_buildPipCorner(Alignment.bottomRight),
            ] else if (isVideo && _smallWindowTrack != null)
              _buildDraggablePreview(context, _smallWindowTrack!),

            // ADD below the video area in the Stack for group calls:
            if (isVideo &&
                widget.call.isGroup &&
                _presenterTrack == null &&
                _participantVideos.length > 4)
              Positioned(
                top: MediaQuery.of(context).padding.top + 8,
                left: 0,
                right: 0,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black45,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        'Swipe to see more participants'.tr,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

            // Everything hidden: unread messages are still pointed out.
            if (!_isInPipMode &&
                !_controlsVisible &&
                _chat != null &&
                _unread > 0)
              Positioned(
                top: MediaQuery.paddingOf(context).top + 8,
                left: 8,
                child: CallChatButton(unread: _unread, onTap: _openChat),
              ),

            // Messages that arrive during the call.
            Positioned(
              key: const ValueKey('messages'),
              top: 0,
              left: 0,
              right: 0,
              child: CallMessageBanner(
                hidden: _isInPipMode,
                hideText: _isSharingScreen,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVoiceBackground() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [AppColors.callBackgroundTop, AppColors.callBackgroundBottom],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AppAvatar(
              imageUrl: widget.otherUser?.profilePic,
              name: widget.call.isGroup
                  ? (widget.groupName ?? '')
                  : (widget.otherUser?.name ?? ''),
              radius: 56,
            ),
            const SizedBox(height: 16),
            Text(
              widget.call.isGroup
                  ? (widget.groupName ?? 'Group Call'.tr)
                  : (widget.otherUser?.name ?? ''),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Says once, for everyone in the call, that someone started recording.
  void _announceRecording() {
    final now = <String>{
      for (final p
          in _room?.remoteParticipants.values ?? const <RemoteParticipant>[])
        if (p.attributes['rec'] == '1') p.identity,
    };
    final started = now.difference(_recordingSeen);
    _recordingSeen = now;
    if (started.isEmpty || !mounted) return;
    final names = [
      for (final id in started)
        _participantNames[id] ??
            _room?.remoteParticipants[id]?.name ??
            widget.otherUser?.name ??
            '',
    ].where((n) => n.isNotEmpty).join(', ');
    HapticFeedback.mediumImpact();
    showAppSnack(
      context,
      '${names.isEmpty ? 'Someone'.tr : names} ${'started recording this call'.tr}',
    );
  }

  /// Group call with a shared screen: the screen fills the top, whole (not
  /// cropped), and everyone's camera runs along the bottom.
  Widget _buildPresenterLayout() {
    final name = _participantNames[_presenter] ?? '';
    final tiles = _participantVideos.entries.toList();
    return Column(
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(
                color: Colors.black,
                child: VideoTrackRenderer(
                  _presenterTrack!,
                  key: ValueKey('screen-${_presenterTrack.hashCode}'),
                  fit: VideoViewFit.contain,
                ),
              ),
              Positioned(
                left: 12,
                bottom: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.screen_share_rounded,
                        color: Colors.white,
                        size: 16,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '$name ${'is sharing their screen'.tr}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 150,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
            itemCount: tiles.length,
            separatorBuilder: (_, _) => const SizedBox(width: 4),
            itemBuilder: (_, i) =>
                SizedBox(width: 110, child: _buildTile(tiles[i])),
          ),
        ),
      ],
    );
  }

  Widget _buildGroupVideoGrid() {
    if (_presenterTrack != null) return _buildPresenterLayout();
    final participants = _participantVideos.entries.toList();

    if (participants.isEmpty) {
      return _buildVoiceBackground();
    }

    if (participants.length == 1) {
      // Single remote participant — full screen
      final video = participants.first.value;
      return video != null
          ? VideoTrackRenderer(video)
          : _buildVoiceBackground();
    }

    // Multiple participants — paged grid (max 4 per page)
    final pages = <List<MapEntry<String, VideoTrack?>>>[];
    for (int i = 0; i < participants.length; i += 4) {
      pages.add(participants.sublist(i, (i + 4).clamp(0, participants.length)));
    }

    return PageView.builder(
      itemCount: pages.length,
      itemBuilder: (context, pageIndex) {
        final pageParts = pages[pageIndex];
        return _buildVideoPage(pageParts);
      },
    );
  }

  Widget _buildVideoPage(List<MapEntry<String, VideoTrack?>> participants) {
    return GridView.builder(
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: participants.length <= 2 ? 1 : 2,
        crossAxisSpacing: 2,
        mainAxisSpacing: 2,
      ),
      itemCount: participants.length,
      itemBuilder: (context, index) => _buildTile(participants[index]),
    );
  }

  /// One person in a group video call: camera, or their initial.
  Widget _buildTile(MapEntry<String, VideoTrack?> entry) {
    final name = _participantNames[entry.key] ?? '';
    final video = entry.value;
    return Stack(
      fit: StackFit.expand,
      children: [
        video != null
            ? VideoTrackRenderer(video)
            : Container(
                color: AppColors.callPanel,
                child: Center(
                  child: CircleAvatar(
                    radius: 32,
                    backgroundColor: AppColors.primary.withValues(alpha: 0.3),
                    child: Text(
                      name.isNotEmpty ? name[0].toUpperCase() : '?',
                      style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
        // Participant name label
        Positioned(
          bottom: 8,
          left: 8,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              name,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ],
    );
  }

  static const Size _previewSize = Size(104, 152);

  /// What the small corner window shows: the other person's camera while
  /// their screen fills the call, otherwise my own camera.
  VideoTrack? get _smallWindowTrack {
    if (_remoteIsScreen && _remoteCameraTrack != null) {
      return _remoteCameraTrack;
    }
    if (_swapped && _remoteVideoTrack != null) return _remoteVideoTrack;
    return _localVideoTrack;
  }

  /// What fills the screen in a 1:1 video call.
  VideoTrack? get _bigTrack {
    if (_swapped &&
        !_remoteIsScreen &&
        _localVideoTrack != null &&
        _remoteVideoTrack != null) {
      return _localVideoTrack;
    }
    return _remoteVideoTrack;
  }

  bool get _canSwap =>
      !widget.call.isGroup &&
      !_remoteIsScreen &&
      _localVideoTrack != null &&
      _remoteVideoTrack != null;

  /// Voice call held to the ear: the screen goes off (not on speaker).
  void _updateProximity() {
    final on =
        widget.call.type == CallType.voice &&
        _route == 'earpiece' &&
        !_isEnding &&
        _joined;
    unawaited(AmigosNative.proximityScreenOff(on));
  }

  Widget _buildDraggablePreview(BuildContext context, VideoTrack track) {
    final screen = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    const margin = 14.0;
    final minX = margin;
    final maxX = screen.width - _previewSize.width - margin;
    // Clear of the top bar and the buttons while they are showing.
    final minY = padding.top + (_controlsVisible ? 84 : margin);
    final maxY =
        screen.height -
        _previewSize.height -
        padding.bottom -
        // The buttons and the hang-up button take about 250 px.
        (_controlsVisible ? 260 : margin);
    final position = _previewOffset ?? Offset(maxX, minY);

    return AnimatedPositioned(
      // Follows the finger instantly; glides when it snaps to a corner.
      duration: _draggingPreview
          ? Duration.zero
          : const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      left: position.dx.clamp(minX, maxX),
      top: position.dy.clamp(minY, maxY),
      child: GestureDetector(
        // Wins over anything behind it as soon as the finger moves.
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onPanStart: (_) => setState(() {
          _draggingPreview = true;
          _previewTravel = 0;
        }),
        onPanUpdate: (d) => setState(() {
          _previewTravel += d.delta.distance;
          final next = (_previewOffset ?? position) + d.delta;
          _previewOffset = Offset(
            next.dx.clamp(minX, maxX),
            next.dy.clamp(minY, maxY),
          );
        }),
        onTap: _canSwap ? () => setState(() => _swapped = !_swapped) : null,
        onPanEnd: (_) => setState(() {
          _draggingPreview = false;
          // A shaky tap is still a tap: swap the pictures.
          if (_previewTravel < 14 && _canSwap) _swapped = !_swapped;
          final at = _previewOffset ?? position;
          // Snap to the nearest corner.
          _previewOffset = Offset(
            at.dx + _previewSize.width / 2 < screen.width / 2 ? minX : maxX,
            at.dy + _previewSize.height / 2 < screen.height / 2 ? minY : maxY,
          );
        }),
        child: Container(
          width: _previewSize.width,
          height: _previewSize.height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white24),
            boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 12)],
          ),
          clipBehavior: Clip.antiAlias,
          // LiveKit wraps my own camera in a pinch-to-zoom detector that
          // took every touch inside the picture: only the thin border could
          // be dragged or tapped. The window handles the touches itself.
          child: IgnorePointer(
            child: VideoTrackRenderer(
              track,
              key: ValueKey('small-${track.hashCode}'),
              fit: VideoViewFit.cover,
            ),
          ),
        ),
      ),
    );
  }

  Positioned _buildTopBar() {
    final recording = [if (_recorder.recording) 'You'.tr, ..._othersRecording];
    return Positioned(
      top: MediaQuery.of(context).padding.top + 16,
      left: 16,
      right: 16,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (recording.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                '● ${recording.join(', ')} ${recording.length == 1 && recording.first == 'You'.tr ? 'are recording'.tr : 'is recording'.tr}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    shadows: [Shadow(blurRadius: 8, color: Colors.black54)],
                  ),
                ),
              ),
              if (_chat != null)
                CallChatButton(unread: _unread, onTap: _openChat),
              // Same as Back: use the app while the call goes on.
              IconButton(
                onPressed: CallSession.instance.back,
                tooltip: 'Minimize'.tr,
                icon: const Icon(
                  Icons.close_fullscreen_rounded,
                  color: Colors.white,
                  size: 22,
                  shadows: [Shadow(blurRadius: 8, color: Colors.black54)],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                statusLabel,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 14,
                  shadows: [Shadow(blurRadius: 8, color: Colors.black54)],
                ),
              ),
              if (!_isConnecting) ...[
                const SizedBox(width: 8),
                Icon(
                  _signalIcon,
                  size: 16,
                  color: _isWeak(_myQuality)
                      ? const Color(0xFFFFB020)
                      : Colors.white70,
                ),
              ],
            ],
          ),
          if (_networkNote != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xCC8A5200),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.network_check_rounded,
                      color: Colors.white,
                      size: 15,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        _networkNote!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Positioned _buildReconnectingOverlay() {
    return Positioned.fill(
      child: Container(
        color: Colors.black.withValues(alpha: 0.7),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(color: Colors.white),
            SizedBox(height: 16),
            Text(
              'Reconnecting...'.tr,
              style: TextStyle(color: Colors.white, fontSize: 16),
            ),
          ],
        ),
      ),
    );
  }

  Positioned _buildBottomControls(bool isVideo) {
    return Positioned(
      bottom: MediaQuery.of(context).padding.bottom + 32,
      left: 0,
      right: 0,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _CallButton(
                  icon: _isMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                  label: _isMuted ? 'Unmute'.tr : 'Mute'.tr,
                  onTap: toggleMute,
                  isActive: _isMuted,
                  activeColor: AppColors.error,
                ),
                // Shows where the sound is going (icon and name); tap to
                // pick earpiece, speaker or a headset.
                _CallButton(
                  icon: _routeIcon(_route),
                  label: _outputLabel,
                  showsMenu: true,
                  onTap: _onSpeakerPressed,
                  isActive: _route != 'earpiece',
                ),
                if (isVideo)
                  _CallButton(
                    icon: _isCameraOff
                        ? Icons.videocam_off_rounded
                        : Icons.videocam_rounded,
                    label: _isCameraOff ? 'Camera off'.tr : 'Camera'.tr,
                    onTap: _toggleCamera,
                    isActive: _isCameraOff,
                    activeColor: AppColors.error,
                  ),
                if (isVideo)
                  _CallButton(
                    icon: _isSharingScreen
                        ? Icons.stop_screen_share_rounded
                        : Icons.screen_share_rounded,
                    label: _isSharingScreen
                        ? 'Stop sharing'.tr
                        : 'Share screen'.tr,
                    onTap: _toggleScreenShare,
                    isActive: _isSharingScreen,
                    activeColor: AppColors.primary,
                  ),
                if (isVideo)
                  _CallButton(
                    icon: Icons.flip_camera_ios_rounded,
                    label: 'Flip'.tr,
                    onTap: _flipCamera,
                  ),
                // Voice calls only: a video call has enough buttons.
                if (CallRecorder.supported && !isVideo)
                  _CallButton(
                    icon: _recorder.recording
                        ? Icons.stop_rounded
                        : Icons.fiber_manual_record_rounded,
                    label: _recorder.recording ? 'Stop'.tr : 'Record'.tr,
                    onTap: _toggleRecording,
                    isActive: _recorder.recording,
                    activeColor: AppColors.error,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 32),
          GestureDetector(
            onTap: handleEnd,
            child: Container(
              width: 72,
              height: 72,
              decoration: const BoxDecoration(
                color: Colors.red,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.call_end, color: Colors.white, size: 32),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Control Button Widget ─────────────────────────────────────────────────────
/// A round call control. When switched on (muted, camera off, sharing,
/// recording, sound not on the earpiece) the circle fills with
/// [activeColor] so the state is clear at a glance, not just the icon.
class _CallButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isActive;

  /// Fill when [isActive]; white (with a dark icon) if not given.
  final Color? activeColor;

  /// Opens a list (audio devices): a small arrow next to the icon.
  final bool showsMenu;

  const _CallButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.isActive = false,
    this.activeColor,
    this.showsMenu = false,
  });

  @override
  Widget build(BuildContext context) {
    final fill = isActive
        ? (activeColor ?? Colors.white)
        : Colors.white.withValues(alpha: 0.14);
    final iconColor = isActive && activeColor == null
        ? AppColors.ink
        : Colors.white;
    return Expanded(
      child: PressableScale(
        onTap: onTap,
        child: Column(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: showsMenu ? 66 : 56,
              height: 56,
              decoration: BoxDecoration(
                color: fill,
                borderRadius: BorderRadius.circular(28),
                border: Border.all(
                  color: Colors.white.withValues(alpha: isActive ? 0 : 0.12),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, color: iconColor, size: 24),
                  if (showsMenu)
                    Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 16,
                      color: iconColor.withValues(alpha: 0.8),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 7),
            Text(
              label,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 11.5,
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
