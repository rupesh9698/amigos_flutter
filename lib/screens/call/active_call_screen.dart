import '../../services/call_recorder.dart';
import 'package:amigos_native/amigos_native.dart';
import 'package:amigos/l10n/l10n.dart';
import '../../services/call_log.dart';
import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter_webrtc/flutter_webrtc.dart'
    as rtc
    show Helper, MediaStreamTrack;
import '../../widgets/common/animations.dart' show showAppSnack;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/call_model.dart';
import '../../models/user_model.dart';
import '../../services/call_service.dart';
import '../../services/pip_service.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:livekit_client/livekit_client.dart' hide ConnectionState;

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
  bool _isSpeakerOn = true;

  /// 1:1 video: my own camera in the big view, theirs in the small window
  /// (tap the small window to swap, like WhatsApp).
  bool _swapped = false;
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
    _connectToRoom();
    _watchCallStatus();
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
      if (_peerJoined) setState(() => _durationSeconds++);
    });
    _checkPeer();

    // The rest only improves the call; none of it may end it.
    try {
      await PipService.setCallActive(true);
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
        PipService.showVoiceCallNotification(
          callerName: widget.call.isGroup
              ? (widget.groupName ?? 'Group Call'.tr)
              : (widget.otherUser?.name ?? 'Call'.tr),
          callId: widget.call.id,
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
    _updateProximity();
    if (mounted) setState(() {});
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
    if (mine == _myQuality && theirs == _theirQuality) return;
    final wasWeak = _isWeak(_myQuality);
    _myQuality = mine;
    _theirQuality = theirs;

    if (widget.call.type != CallType.video) return;
    if (_isWeak(mine) != wasWeak || _qualityTimer == null) {
      // Act only if the state holds for a few seconds (no flapping).
      _qualityTimer?.cancel();
      _qualityTimer = Timer(
        Duration(seconds: _isWeak(mine) ? 4 : 8),
        _applyQuality,
      );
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

  String? get _networkNote {
    if (_videoPausedForNetwork) {
      return 'Weak connection. Your video is paused to keep the call going'.tr;
    }
    if (_isWeak(_myQuality)) return 'Your connection is weak'.tr;
    if (_isWeak(_theirQuality)) {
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
    }

    _trackQuality();
    _checkPeer();

    // Build map of all remote participants and their video tracks
    final newVideos = <String, VideoTrack?>{};
    final newNames = <String, String>{};
    var remoteScreen = false;
    VideoTrack? remoteCamera;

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
      final video = screen ?? camera;
      newVideos[uid] = video;
      newNames[uid] = participant.name ?? uid;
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

    // Update notification if voice call
    if (widget.call.type == CallType.voice) {
      await PipService.updateCallNotification(
        callerName: widget.call.isGroup
            ? (widget.groupName ?? 'Group Call'.tr)
            : (widget.otherUser?.name ?? 'Call'.tr),
        isMuted: _isMuted,
        isSpeakerOn: _isSpeakerOn,
      );
    }
  }

  Future<void> toggleSpeaker() async {
    _isSpeakerOn = !_isSpeakerOn;
    await AudioManager.instance.setSpeakerOutputPreferred(
      _isSpeakerOn,
      force: _isSpeakerOn,
    );
    _updateProximity();
    if (mounted) setState(() {});

    if (widget.call.type == CallType.voice) {
      await PipService.updateCallNotification(
        callerName: widget.call.isGroup
            ? (widget.groupName ?? 'Group Call'.tr)
            : (widget.otherUser?.name ?? 'Call'.tr),
        isMuted: _isMuted,
        isSpeakerOn: _isSpeakerOn,
      );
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
      if (p.attributes['rec'] == '1') p.name.isEmpty ? p.identity : p.name,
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
    await PipService.dismissVoiceCallNotification();

    try {
      await _room?.disconnect();
    } catch (_) {}

    await PipService.setCallActive(false);

    await PipService.stopCallForegroundService();

    WakelockPlus.disable();

    if (mounted && !_popped) {
      _popped = true;
      final navigator = Navigator.of(context);
      if (navigator.canPop()) {
        navigator.pop();
      } else {
        navigator.pushNamedAndRemoveUntil(AppRoutes.main, (route) => false);
      }
    }
  }

  @override
  void dispose() {
    unawaited(AmigosNative.proximityScreenOff(false));
    CallPrep.forget(widget.call.roomName);
    _qualityTimer?.cancel();
    _durationTimer?.cancel();
    _callStatusSubscription?.cancel();
    PipService.setCallActive(false);
    PipService.stopCallForegroundService();
    _room?.removeListener(_onRoomChanged);
    _room?.disconnect();
    WakelockPlus.disable();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    ActiveCallScreenState.activeInstance = null;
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
    final isVideo = widget.call.type == CallType.video;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop) {
          if (widget.call.type == CallType.video) {
            await PipService.enterPipMode();
          } else {
            await PipService.moveToBackground();
          }
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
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
                              ? VideoTrackRenderer(
                                  _bigTrack!,
                                  fit: _remoteIsScreen && !_swapped
                                      ? VideoViewFit.contain
                                      : VideoViewFit.cover,
                                )
                              : _buildVoiceBackground()))
                  : _buildVoiceBackground(),
            ),

            // My own camera preview — drag it anywhere; it settles into the
            // nearest corner so it never covers the middle of the picture.
            // Picture-in-picture shows only the other person, never this
            // phone's camera.
            if (isVideo && !_isInPipMode && _smallWindowTrack != null)
              _buildDraggablePreview(context, _smallWindowTrack!),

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

            // ADD below the video area in the Stack for group calls:
            if (isVideo && widget.call.isGroup && _participantVideos.length > 4)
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
          colors: [Color(0xFF1A1A2E), Color(0xFF16213E)],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircleAvatar(
              radius: 56,
              backgroundColor: AppColors.primary.withValues(alpha: 0.3),
              backgroundImage:
                  (widget.otherUser?.profilePic.isNotEmpty ?? false)
                  ? CachedNetworkImageProvider(widget.otherUser!.profilePic)
                  : null,
              child: ((widget.otherUser?.profilePic.isEmpty ?? true))
                  ? Text(
                      widget.call.isGroup
                          ? (widget.groupName?[0].toUpperCase() ?? '?')
                          : (widget.otherUser?.name[0].toUpperCase() ?? '?'),
                      style: const TextStyle(
                        fontSize: 44,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    )
                  : null,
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

  Widget _buildGroupVideoGrid() {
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
      itemBuilder: (context, index) {
        final entry = participants[index];
        final name = _participantNames[entry.key] ?? '';
        final video = entry.value;

        return Stack(
          fit: StackFit.expand,
          children: [
            video != null
                ? VideoTrackRenderer(video)
                : Container(
                    color: const Color(0xFF16213E),
                    child: Center(
                      child: CircleAvatar(
                        radius: 32,
                        backgroundColor: AppColors.primary.withValues(
                          alpha: 0.3,
                        ),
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
      },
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
        !_isSpeakerOn &&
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
    final minY = padding.top + margin;
    final maxY = screen.height - _previewSize.height - padding.bottom - margin;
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
        onPanStart: (_) => setState(() => _draggingPreview = true),
        onPanUpdate: (d) => setState(() {
          final next = (_previewOffset ?? position) + d.delta;
          _previewOffset = Offset(
            next.dx.clamp(minX, maxX),
            next.dy.clamp(minY, maxY),
          );
        }),
        onTap: _canSwap ? () => setState(() => _swapped = !_swapped) : null,
        onPanEnd: (_) => setState(() {
          _draggingPreview = false;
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
          child: VideoTrackRenderer(track, fit: VideoViewFit.cover),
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
          Text(
            widget.call.isGroup
                ? (widget.groupName ?? 'Group Call'.tr)
                : (widget.otherUser?.name ?? ''),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w600,
              shadows: [Shadow(blurRadius: 8, color: Colors.black54)],
            ),
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _connectFailed
                    ? 'Could not connect'.tr
                    : _isConnecting
                    ? (_joined && widget.call.isGroup
                          ? 'Waiting for others...'.tr
                          : 'Connecting...'.tr)
                    : _formatDuration(_durationSeconds),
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
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _CallButton(
                icon: _isMuted ? Icons.mic_off : Icons.mic,
                label: _isMuted ? 'Unmute'.tr : 'Mute'.tr,
                onTap: toggleMute,
                isActive: _isMuted,
              ),
              _CallButton(
                icon: _isSpeakerOn ? Icons.volume_up : Icons.volume_off,
                label: 'Speaker'.tr,
                onTap: toggleSpeaker,
                isActive: !_isSpeakerOn,
              ),
              if (isVideo)
                _CallButton(
                  icon: _isCameraOff ? Icons.videocam_off : Icons.videocam,
                  label: _isCameraOff ? 'Camera Off'.tr : 'Camera'.tr,
                  onTap: _toggleCamera,
                  isActive: _isCameraOff,
                ),
              if (isVideo)
                _CallButton(
                  icon: _isSharingScreen
                      ? Icons.stop_screen_share_outlined
                      : Icons.screen_share_outlined,
                  label: _isSharingScreen
                      ? 'Stop sharing'.tr
                      : 'Share screen'.tr,
                  onTap: _toggleScreenShare,
                  isActive: _isSharingScreen,
                ),
              if (isVideo)
                _CallButton(
                  icon: Icons.flip_camera_ios,
                  label: 'Flip'.tr,
                  onTap: _flipCamera,
                ),
              if (CallRecorder.supported)
                _CallButton(
                  icon: _recorder.recording
                      ? Icons.stop_circle_outlined
                      : Icons.fiber_manual_record_outlined,
                  label: _recorder.recording ? 'Stop'.tr : 'Record'.tr,
                  onTap: _toggleRecording,
                  isActive: _recorder.recording,
                ),
            ],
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
class _CallButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isActive;

  const _CallButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.isActive = false,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: isActive
                  ? Colors.white.withValues(alpha: 0.3)
                  : Colors.white.withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: Colors.white, size: 26),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
        ],
      ),
    );
  }
}
