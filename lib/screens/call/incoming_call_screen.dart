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
import '../../services/notification_service.dart';
import '../../services/permission_service.dart';
import '../../services/pip_service.dart';
import '../../widgets/call/slide_to_answer.dart';
import '../../widgets/common/animations.dart';
import 'active_call_screen.dart';

class IncomingCallScreen extends StatefulWidget {
  final CallModel call;
  final UserModel caller;
  final String? groupName; // set for group calls
  final String? groupImage;

  const IncomingCallScreen({
    super.key,
    required this.call,
    required this.caller,
    this.groupName,
    this.groupImage,
  });

  @override
  State<IncomingCallScreen> createState() => _IncomingCallScreenState();
}

class _IncomingCallScreenState extends State<IncomingCallScreen> {
  static const Duration _ringFor = Duration(seconds: 45);

  final CallService _callService = CallService();
  StreamSubscription? _callSubscription;
  Timer? _ringTimer;
  bool _busy = false;
  bool _closed = false;

  bool get _isVideo => widget.call.type == CallType.video;

  @override
  void initState() {
    super.initState();
    // The in-app screen replaces the ringing notification.
    NotificationService.instance.dismissCallNotification(widget.call.id);
    // ...so the screen rings itself, until answered, declined or gone.
    unawaited(PipService.startRingtone());
    unawaited(CallService.markRinging(widget.call.id));
    // Token and server connection ready before "Answer" is tapped.
    CallPrep.warmUp(widget.call.roomName);

    _callSubscription = _callService.streamCall(widget.call.id).listen((call) {
      if (!mounted) return;
      // Caller gave up, or the call document is gone.
      if (call == null ||
          call.status == CallStatus.ended ||
          call.status == CallStatus.missed ||
          call.status == CallStatus.declined) {
        _close();
      }
    });

    // Stop ringing on our side even if the caller's app died.
    _ringTimer = Timer(_ringFor, _close);

    // "Answer" tapped on the notification — before or after we appeared.
    NotificationService.instance.answerCallRequest.addListener(
      _onAnswerRequest,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _onAnswerRequest());
  }

  void _onAnswerRequest() {
    final request = NotificationService.instance.answerCallRequest;
    if (!mounted || request.value != widget.call.id) return;
    request.value = null;
    _acceptCall();
  }

  void _close() {
    unawaited(PipService.stopRingtone());
    if (_closed || !mounted) return;
    // setState first: the PopScope below only lets the screen close once it
    // has been rebuilt with canPop: true (maybePop used to be refused, and
    // the screen stayed up, frozen, after Decline).
    setState(() => _closed = true);
    final nav = Navigator.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && nav.canPop()) nav.pop();
    });
  }

  Future<void> _acceptCall() async {
    if (_busy || _closed) return;
    unawaited(PipService.stopRingtone());
    setState(() => _busy = true);

    final granted = _isVideo
        ? await PermissionService.requestCameraAndMicPermission(context)
        : await PermissionService.requestMicrophonePermission(context);
    if (!mounted) return;
    if (!granted) {
      setState(() => _busy = false);
      return;
    }

    try {
      // Offline the answer could never reach the caller: say so.
      await _callService
          .updateCallStatus(widget.call.id, CallStatus.accepted)
          .timeout(const Duration(seconds: 8));
      unawaited(CallLog.answered(widget.call.id));
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      showAppSnack(context, 'The call is no longer available'.tr, error: true);
      _close();
      return;
    }
    if (!mounted || _closed) return;

    _closed = true;
    _ringTimer?.cancel();
    unawaited(
      CallSession.instance.start(
        context,
        ActiveCallScreen(
          call: widget.call,
          otherUser: widget.caller,
          isCaller: false,
          groupName: widget.groupName,
          groupImage: widget.groupImage,
        ),
        replace: true,
      ),
    );
  }

  Future<void> _declineCall() async {
    if (_busy || _closed) return;
    unawaited(PipService.stopRingtone());
    setState(() => _busy = true);
    unawaited(CallLog.declined(widget.call.id));
    try {
      // Declining a group call only dismisses it for me.
      if (!widget.call.isGroup) {
        await _callService
            .declineCall(widget.call.id)
            .timeout(const Duration(seconds: 4));
      }
    } catch (_) {}
    _close();
  }

  @override
  void dispose() {
    NotificationService.instance.answerCallRequest.removeListener(
      _onAnswerRequest,
    );
    unawaited(PipService.stopRingtone());
    _ringTimer?.cancel();
    _callSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.caller.name.isEmpty
        ? 'Unknown'.tr
        : widget.caller.name;

    return PopScope(
      // Back must not silently leave a ringing call behind.
      canPop: _closed,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemBars.light,
        child: Scaffold(
          body: Container(
            width: double.infinity,
            decoration: const BoxDecoration(gradient: AppColors.callGradient),
            child: SafeArea(
              child: Column(
                children: [
                  const SizedBox(height: 44),

                  FadeSlideIn(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _isVideo
                                ? Icons.videocam_rounded
                                : Icons.call_rounded,
                            color: Colors.white70,
                            size: 17,
                          ),
                          const SizedBox(width: 7),
                          Text(
                            _isVideo
                                ? 'Incoming video call'.tr
                                : 'Incoming voice call'.tr,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 36),

                  FadeSlideIn(
                    index: 1,
                    child: PulseRings(
                      size: 250,
                      child: AppAvatar(
                        imageUrl: widget.caller.profilePic,
                        name: title,
                        radius: 68,
                      ),
                    ),
                  ),

                  const SizedBox(height: 22),

                  FadeSlideIn(
                    index: 2,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Text(
                        title,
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

                  if (widget.call.isGroup)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        widget.groupName ?? 'Group call'.tr,
                        style: const TextStyle(
                          color: Colors.white60,
                          fontSize: 15,
                        ),
                      ),
                    ),

                  const SizedBox(height: 10),
                  const TypingDots(color: Colors.white54, size: 5),

                  const Spacer(),

                  FadeSlideIn(
                    index: 3,
                    from: const Offset(0, 0.4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 26),
                      child: Column(
                        children: [
                          AnimatedOpacity(
                            opacity: _busy ? 0.5 : 1,
                            duration: const Duration(milliseconds: 200),
                            child: SlideToAnswer(
                              isVideo: _isVideo,
                              enabled: !_busy,
                              onAnswer: _acceptCall,
                              onDecline: _declineCall,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Slide to decline'.tr,
                                style: TextStyle(
                                  color: Colors.white54,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                'Slide to answer'.tr,
                                style: TextStyle(
                                  color: Colors.white54,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 48),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
