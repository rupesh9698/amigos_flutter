import 'package:amigos/l10n/l10n.dart';
import '../../services/call_log.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/app_colors.dart';
import '../../models/call_model.dart';
import '../../models/user_model.dart';
import '../../services/call_service.dart';
import '../../widgets/common/animations.dart';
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

  String get _name => widget.call.isGroup
      ? (widget.groupName ?? 'Group call'.tr)
      : (widget.receiver?.name ?? '');

  @override
  void initState() {
    super.initState();
    // Token and server connection ready before the other side answers.
    CallPrep.warmUp(widget.call.roomName);
    _callSubscription = _callService.streamCall(widget.call.id).listen((call) {
      if (!mounted || _left) return;
      if (call == null) {
        _leave();
        return;
      }
      switch (call.status) {
        case CallStatus.accepted:
          unawaited(CallLog.answered(call.id));
          _left = true;
          _timeout?.cancel();
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(
              builder: (_) => ActiveCallScreen(
                call: call,
                otherUser: widget.receiver,
                isCaller: true,
                groupName: widget.groupName,
                groupImage: widget.groupImage,
              ),
            ),
          );
        case CallStatus.declined:
          unawaited(CallLog.declined(call.id));
          _leave(message: '$_name declined the call');
        case CallStatus.ended:
        case CallStatus.missed:
          _leave();
        case CallStatus.ringing:
          if (_status != 'Ringing'.tr) setState(() => _status = 'Ringing'.tr);
      }
    });

    // Nobody picked up.
    _timeout = Timer(_ringFor, () {
      if (mounted && !_isEnding) _handleEnd(noAnswer: true);
    });
  }

  void _leave({String? message}) {
    if (_left || !mounted) return;
    _left = true;
    _timeout?.cancel();
    if (message != null) showAppSnack(context, message);
    Navigator.of(context).maybePop();
  }

  Future<void> _handleEnd({bool noAnswer = false}) async {
    if (_isEnding) return;
    _isEnding = true;
    HapticFeedback.mediumImpact();
    try {
      await _callService.endCall(widget.call.id);
    } catch (_) {}
    _leave(message: noAnswer ? 'No answer'.tr : null);
  }

  @override
  void dispose() {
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
        if (!didPop) _handleEnd();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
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
                      const SizedBox(width: 8),
                      const TypingDots(color: Colors.white60, size: 5),
                    ],
                  ),

                  const Spacer(),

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
                          style: TextStyle(color: Colors.white60, fontSize: 14),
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
