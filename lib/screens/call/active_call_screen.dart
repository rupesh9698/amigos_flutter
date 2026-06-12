import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/call_model.dart';
import '../../models/user_model.dart';
import '../../services/call_service.dart';
import '../../services/pip_service.dart';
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
  bool _isSpeakerOn = true;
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
  Future<void> _connectToRoom() async {
    try {
      final tokenData = await _callService.getLiveKitToken(
        roomName: widget.call.roomName,
        participantName: widget.otherUser?.name ?? 'User',
      );

      final roomOptions = RoomOptions(
        defaultVideoPublishOptions: VideoPublishOptions(
          simulcast: true,
          videoEncoding: VideoEncoding(
            maxBitrate: 800 * 1000, // reduced to 800kbps for better stability
            maxFramerate: 24,
          ),
        ),
        defaultAudioPublishOptions: const AudioPublishOptions(dtx: true),
        adaptiveStream: true,
        dynacast: true,
      );

      _room = Room(roomOptions: roomOptions);
      _room!.addListener(_onRoomChanged);

      await _room!.connect(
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

      _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() => _durationSeconds++);
      });

      await PipService.setCallActive(true);

      await PipService.startCallForegroundService();

      if (widget.call.type == CallType.voice) {
        _isSpeakerOn = false;
        await Hardware.instance.setSpeakerphoneOn(false);
        PipService.showVoiceCallNotification(
          callerName: widget.call.isGroup
              ? (widget.groupName ?? 'Group Call')
              : (widget.otherUser?.name ?? 'Call'),
          callId: widget.call.id,
        );
      } else {
        _isSpeakerOn = true;
        await Hardware.instance.setSpeakerphoneOn(true);
      }

      if (mounted) setState(() => _isConnecting = false);
    } catch (e) {
      if (!mounted) return;

      final errorMsg = e.toString();
      if (errorMsg.contains('ice connectivity') ||
          errorMsg.contains('PeerConnection') ||
          errorMsg.contains('Timed out')) {
        // ICE/Network error — show user-friendly message
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Network issue. Check your connection and try again.',
            ),
            backgroundColor: AppColors.error,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            margin: const EdgeInsets.all(12),
            duration: const Duration(seconds: 4),
            action: SnackBarAction(
              label: 'Retry',
              textColor: Colors.white,
              onPressed: _connectToRoom, // retry
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to connect: $e')));
        handleEnd();
      }

      await _disconnectAndPop();
    }
  }

  void _onRoomChanged() {
    if (!mounted) return;

    final roomState = _room?.connectionState;
    if (roomState?.name == 'reconnecting') {
      setState(() => _isReconnecting = true);
    } else if (roomState?.name == 'connected') {
      setState(() => _isReconnecting = false);
    }

    // Build map of all remote participants and their video tracks
    final newVideos = <String, VideoTrack?>{};
    final newNames = <String, String>{};

    for (final entry in (_room?.remoteParticipants ?? {}).entries) {
      final uid = entry.key;
      final participant = entry.value;

      VideoTrack? video;
      for (final pub in participant.videoTrackPublications) {
        if (pub.track != null) {
          video = pub.track as VideoTrack;
          break;
        }
      }
      newVideos[uid] = video;
      newNames[uid] = participant.name ?? uid;
    }

    // Local video
    VideoTrack? localVideo;
    for (final pub in _room!.localParticipant?.videoTrackPublications ?? []) {
      if (pub.track != null) {
        localVideo = pub.track as VideoTrack;
        break;
      }
    }

    setState(() {
      _participantVideos.clear();
      _participantVideos.addAll(newVideos);
      _participantNames.clear();
      _participantNames.addAll(newNames);
      _localVideoTrack = localVideo;
      // Legacy single participant support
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
      if (call.status == CallStatus.ended) {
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
            ? (widget.groupName ?? 'Group Call')
            : (widget.otherUser?.name ?? 'Call'),
        isMuted: _isMuted,
        isSpeakerOn: _isSpeakerOn,
      );
    }
  }

  Future<void> toggleSpeaker() async {
    _isSpeakerOn = !_isSpeakerOn;
    await Hardware.instance.setSpeakerphoneOn(_isSpeakerOn);
    if (mounted) setState(() {});

    if (widget.call.type == CallType.voice) {
      await PipService.updateCallNotification(
        callerName: widget.call.isGroup
            ? (widget.groupName ?? 'Group Call')
            : (widget.otherUser?.name ?? 'Call'),
        isMuted: _isMuted,
        isSpeakerOn: _isSpeakerOn,
      );
    }
  }

  Future<void> _toggleCamera() async {
    final localParticipant = _room?.localParticipant;
    if (localParticipant == null) return;

    _isCameraOff = !_isCameraOff;
    await localParticipant.setCameraEnabled(!_isCameraOff);
    setState(() {});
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
    await _callService.endCall(widget.call.id);
    await _disconnectAndPop();
  }

  Future<void> _disconnectAndPop() async {
    _durationTimer?.cancel();
    _callStatusSubscription?.cancel();
    await PipService.dismissVoiceCallNotification();

    try {
      await _room?.disconnect();
    } catch (_) {}

    await PipService.setCallActive(false);

    await PipService.stopCallForegroundService();

    WakelockPlus.disable();

    if (mounted) {
      // Use pushNamedAndRemoveUntil to ensure we always land on MainScreen
      Navigator.pushNamedAndRemoveUntil(
        context,
        AppRoutes.main,
        (route) => false,
      );
    }
  }

  @override
  void dispose() {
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
            // Remote video or voice background
            if (isVideo)
              widget.call.isGroup
                  ? _buildGroupVideoGrid()
                  : (_remoteVideoTrack != null
                        ? VideoTrackRenderer(_remoteVideoTrack!)
                        : _buildVoiceBackground())
            else
              _buildVoiceBackground(),

            // Local PiP video
            if (isVideo && _localVideoTrack != null)
              Positioned(
                top: _isInPipMode ? 0 : MediaQuery.of(context).padding.top + 16,
                right: _isInPipMode ? 0 : 16,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(_isInPipMode ? 0 : 12),
                  child: SizedBox(
                    width: _isInPipMode ? 120 : 100,
                    height: _isInPipMode ? 160 : 150,
                    child: VideoTrackRenderer(
                      _localVideoTrack!,
                      fit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    ),
                  ),
                ),
              ),

            // Only show controls when NOT in PiP mode
            if (!_isInPipMode) ...[
              // Top bar
              _buildTopBar(),
              // Reconnecting overlay
              if (_isReconnecting) _buildReconnectingOverlay(),
              // Bottom controls
              _buildBottomControls(isVideo),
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
                        'Swipe to see more participants',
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
                  ? (widget.groupName ?? 'Group Call')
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

  Positioned _buildTopBar() {
    return Positioned(
      top: MediaQuery.of(context).padding.top + 16,
      left: 16,
      right: (_localVideoTrack != null && widget.call.type == CallType.video)
          ? 132
          : 16,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.call.isGroup
                ? (widget.groupName ?? 'Group Call')
                : (widget.otherUser?.name ?? ''),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w600,
              shadows: [Shadow(blurRadius: 8, color: Colors.black54)],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            _isConnecting ? 'Connecting...' : _formatDuration(_durationSeconds),
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 14,
              shadows: [Shadow(blurRadius: 8, color: Colors.black54)],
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
        child: const Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(color: Colors.white),
            SizedBox(height: 16),
            Text(
              'Reconnecting...',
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
                label: _isMuted ? 'Unmute' : 'Mute',
                onTap: toggleMute,
                isActive: _isMuted,
              ),
              _CallButton(
                icon: _isSpeakerOn ? Icons.volume_up : Icons.volume_off,
                label: 'Speaker',
                onTap: toggleSpeaker,
                isActive: !_isSpeakerOn,
              ),
              if (isVideo)
                _CallButton(
                  icon: _isCameraOff ? Icons.videocam_off : Icons.videocam,
                  label: _isCameraOff ? 'Camera Off' : 'Camera',
                  onTap: _toggleCamera,
                  isActive: _isCameraOff,
                ),
              if (isVideo)
                _CallButton(
                  icon: Icons.flip_camera_ios,
                  label: 'Flip',
                  onTap: _flipCamera,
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
