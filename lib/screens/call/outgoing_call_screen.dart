import '../../services/ringback.dart';
import '../../config/system_bars.dart';
import 'package:amigos/l10n/l10n.dart';
import '../../services/call_log.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/app_colors.dart';
import '../../models/call_model.dart';
import '../../models/user_model.dart';
import '../../services/call_service.dart';
import '../../services/call_session.dart';
import '../../widgets/common/animations.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../models/message_model.dart';
import '../../services/chat_repository.dart';
import '../../widgets/call/start_call.dart';
import '../../widgets/chat/voice_recorder_sheet.dart';
import 'active_call_screen.dart';

class OutgoingCallScreen extends StatefulWidget {
  final CallModel call;
  final UserModel? receiver; // null for group calls
  final String? groupName; // set for group calls
  final String? groupImage;

  const OutgoingCallScreen({
    super.key,
    required this.call,
    this.receiver,
    this.groupName,
    this.groupImage,
  });

  @override
  State<OutgoingCallScreen> createState() => _OutgoingCallScreenState();
}

class _OutgoingCallScreenState extends State<OutgoingCallScreen> {
  static const Duration _ringFor = Duration(seconds: 60);

  final CallService _callService = CallService();
  StreamSubscription? _callSubscription;
  Timer? _timeout;
  bool _isEnding = false;
  bool _left = false;
  String _status = 'Calling'.tr;

  /// 1:1 call not picked up / declined: instead of closing at once the
  /// screen offers to call again or leave a voice message.
  bool _unanswered = false;
  bool _busy = false;

  String get _name => widget.call.isGroup
      ? (widget.groupName ?? 'Group call'.tr)
      : (widget.receiver?.name ?? '');

  @override
  void initState() {
    super.initState();
    // Token and server connection ready before the other side answers.
    CallPrep.warmUp(widget.call.roomName);
    // Tring-tring while the other phone rings (speaker for video calls).
    unawaited(Ringback.start(speaker: widget.call.type == CallType.video));
    _callSubscription = _callService.streamCall(widget.call.id).listen((call) {
      if (!mounted || _left) return;
      if (call == null) {
        _leave();
        return;
      }
      switch (call.status) {
        case CallStatus.accepted:
          unawaited(Ringback.stop());
          unawaited(CallLog.answered(call.id));
          _left = true;
          _timeout?.cancel();
          unawaited(
            CallSession.instance.start(
              context,
              ActiveCallScreen(
                call: call,
                otherUser: widget.receiver,
                isCaller: true,
                groupName: widget.groupName,
                groupImage: widget.groupImage,
              ),
              replace: true,
            ),
          );
        case CallStatus.declined:
          unawaited(CallLog.declined(call.id));
          if (widget.receiver != null) {
            _showUnanswered('Call declined'.tr);
          } else {
            _leave(message: '$_name declined the call');
          }
        case CallStatus.ended:
        case CallStatus.missed:
          _leave();
        case CallStatus.ringing:
          // "Ringing" only once the other phone says it rings; until then
          // the call is still on its way.
          if (call.rang && _status != 'Ringing'.tr) {
            setState(() => _status = 'Ringing'.tr);
          }
      }
    });

    // Nobody picked up.
    _timeout = Timer(_ringFor, () {
      if (mounted && !_isEnding) _handleEnd(noAnswer: true);
    });
  }

  void _leave({String? message}) {
    unawaited(Ringback.stop());
    if (_left || !mounted) return;
    _timeout?.cancel();
    if (message != null) showAppSnack(context, message);
    // Rebuilt first so PopScope allows it (maybePop was refused while
    // canPop was still false, leaving the caller stuck on this screen).
    setState(() => _left = true);
    final nav = Navigator.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && nav.canPop()) nav.pop();
    });
  }

  Future<void> _handleEnd({bool noAnswer = false}) async {
    if (_isEnding) return;
    _isEnding = true;
    // No answer: the "ended" this write causes must not close the screen
    // before the call-again / voice-message choices are shown.
    if (noAnswer && widget.receiver != null) {
      await _callSubscription?.cancel();
      _callSubscription = null;
    }
    HapticFeedback.mediumImpact();
    unawaited(Ringback.stop());
    // Offline, the write waits for the network (it is sent later): do not
    // keep the caller stuck on this screen meanwhile.
    try {
      await _callService
          .endCall(widget.call.id)
          .timeout(const Duration(seconds: 4));
    } catch (_) {}
    if (noAnswer && widget.receiver != null) {
      _showUnanswered('No answer'.tr);
      return;
    }
    _leave(message: noAnswer ? 'No answer'.tr : null);
  }

  void _showUnanswered(String status) {
    unawaited(Ringback.stop());
    _timeout?.cancel();
    if (!mounted || _left) return;
    _callSubscription?.cancel();
    HapticFeedback.mediumImpact();
    setState(() {
      _unanswered = true;
      _isEnding = true;
      _status = status;
    });
  }

  Future<void> _callAgain() async {
    final peer = widget.receiver;
    if (peer == null || _busy) return;
    setState(() => _busy = true);
    final call = await startCallWithLoader(
      context,
      () => _callService.initiateCall(
        receiverId: peer.uid,
        type: widget.call.type,
      ),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (call == null) return;
    unawaited(CallLog.outgoing(call));
    setState(() => _left = true);
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => OutgoingCallScreen(call: call, receiver: peer),
      ),
    );
  }

  Future<void> _voiceMessage() async {
    final peer = widget.receiver;
    final me = FirebaseAuth.instance.currentUser?.uid;
    if (peer == null || me == null || _busy) return;
    final recording = await showVoiceRecorder(context);
    if (recording == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final convId = ChatRepository.chatIdFor(me, peer.uid);
      // Same disappearing-message timer as the chat itself.
      var ttl = 0;
      try {
        final doc = await FirebaseFirestore.instance
            .collection('chats')
            .doc(convId)
            .get()
            .timeout(const Duration(seconds: 3));
        ttl = (doc.data()?['ttl'] as num?)?.toInt() ?? 0;
      } catch (_) {}
      await ChatRepository.instance.send(
        convId: convId,
        isGroup: false,
        recipients: [peer.uid],
        type: MessageType.audio,
        localFile: recording.file,
        ttlSeconds: ttl,
        extra: {'d': recording.durationMs, 'w': recording.waveform},
      );
      if (!mounted) return;
      _leave(message: '${'Voice message sent to'.tr} ${peer.name}');
    } catch (e) {
      debugPrint('missed call voice message: $e');
      if (!mounted) return;
      setState(() => _busy = false);
      showAppSnack(context, 'Could not send the voice message'.tr, error: true);
    }
  }

  Widget _roundAction({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback? onTap,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PressableScale(
          onTap: onTap,
          pressedScale: 0.9,
          child: Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(icon, color: Colors.white, size: 28),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          label,
          style: const TextStyle(color: Colors.white70, fontSize: 13),
        ),
      ],
    );
  }

  Widget _unansweredActions() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _roundAction(
          icon: Icons.close_rounded,
          label: 'Close'.tr,
          color: Colors.white24,
          onTap: _busy ? null : () => _leave(),
        ),
        _roundAction(
          icon: Icons.mic_rounded,
          label: 'Voice message'.tr,
          color: AppColors.primary,
          onTap: _busy ? null : _voiceMessage,
        ),
        _roundAction(
          icon: widget.call.type == CallType.video
              ? Icons.videocam_rounded
              : Icons.call_rounded,
          label: 'Call again'.tr,
          color: AppColors.callAccept,
          onTap: _busy ? null : _callAgain,
        ),
      ],
    );
  }

  @override
  void dispose() {
    unawaited(Ringback.stop());
    _timeout?.cancel();
    _callSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isVideo = widget.call.type == CallType.video;

    return PopScope(
      canPop: _left,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _unanswered ? _leave() : _handleEnd();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemBars.light,
        child: Scaffold(
          body: Container(
            width: double.infinity,
            decoration: const BoxDecoration(gradient: AppColors.callGradient),
            child: SafeArea(
              child: Column(
                children: [
                  const SizedBox(height: 52),

                  FadeSlideIn(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          isVideo ? Icons.videocam_rounded : Icons.call_rounded,
                          color: Colors.white60,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          isVideo ? 'Video call'.tr : 'Voice call'.tr,
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 36),

                  FadeSlideIn(
                    index: 1,
                    child: PulseRings(
                      size: 250,
                      child: AppAvatar(
                        imageUrl: widget.call.isGroup
                            ? widget.groupImage
                            : widget.receiver?.profilePic,
                        name: _name,
                        radius: 68,
                        fallbackIcon: widget.call.isGroup
                            ? Icons.groups_rounded
                            : null,
                      ),
                    ),
                  ),

                  const SizedBox(height: 22),

                  FadeSlideIn(
                    index: 2,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Text(
                        _name,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 30,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),

                  const SizedBox(height: 12),

                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 200),
                        child: Text(
                          _status,
                          key: ValueKey(_status),
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 17,
                          ),
                        ),
                      ),
                      if (!_unanswered) ...[
                        const SizedBox(width: 8),
                        const TypingDots(color: Colors.white60, size: 5),
                      ],
                    ],
                  ),

                  const Spacer(),

                  if (_unanswered)
                    FadeSlideIn(
                      from: const Offset(0, 0.4),
                      child: _unansweredActions(),
                    )
                  else
                    FadeSlideIn(
                      index: 3,
                      from: const Offset(0, 0.4),
                      child: Column(
                        children: [
                          PressableScale(
                            onTap: _handleEnd,
                            pressedScale: 0.9,
                            child: Container(
                              width: 76,
                              height: 76,
                              decoration: BoxDecoration(
                                color: AppColors.callDecline,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: AppColors.callDecline.withValues(
                                      alpha: 0.4,
                                    ),
                                    blurRadius: 18,
                                    offset: const Offset(0, 6),
                                  ),
                                ],
                              ),
                              child: const Icon(
                                Icons.call_end_rounded,
                                color: Colors.white,
                                size: 34,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'Cancel'.tr,
                            style: TextStyle(
                              color: Colors.white60,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                    ),

                  const SizedBox(height: 52),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
