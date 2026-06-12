import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../config/app_colors.dart';
import '../../models/call_model.dart';
import '../../models/user_model.dart';
import '../../services/call_service.dart';
import 'active_call_screen.dart';
import '../../services/permission_service.dart';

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
  final CallService _callService = CallService();
  StreamSubscription? _callSubscription;

  @override
  void initState() {
    super.initState();
    _listenForCallEnd();
  }

  void _listenForCallEnd() {
    _callSubscription = _callService.streamCall(widget.call.id).listen((call) {
      if (!mounted || call == null) return;
      // Caller ended before we answered
      if (call.status == CallStatus.ended || call.status == CallStatus.missed) {
        if (mounted) Navigator.pop(context);
      }
    });
  }

  Future<void> _acceptCall() async {
    // Request permissions before accepting
    bool granted;
    if (widget.call.type == CallType.video) {
      granted = await PermissionService.requestCameraAndMicPermission(context);
    } else {
      granted = await PermissionService.requestMicrophonePermission(context);
    }

    if (!granted || !mounted) return;

    await _callService.updateCallStatus(widget.call.id, CallStatus.accepted);
    if (!mounted) return;

    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => ActiveCallScreen(
          call: widget.call,
          otherUser: widget.caller,
          isCaller: false,
          groupName: widget.groupName,
          groupImage: widget.groupImage,
        ),
      ),
    );
  }

  Future<void> _declineCall() async {
    await _callService.declineCall(widget.call.id);
    if (mounted) Navigator.pop(context);
  }

  @override
  void dispose() {
    _callSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF1A1A2E),
      body: SafeArea(
        child: SizedBox(
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const SizedBox(height: 60),

              // Call type
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    widget.call.type == CallType.video
                        ? Icons.videocam
                        : Icons.call,
                    color: Colors.white70,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    widget.call.type == CallType.video
                        ? 'Incoming Video Call'
                        : 'Incoming Voice Call',
                    style: const TextStyle(color: Colors.white70, fontSize: 16),
                  ),
                ],
              ),

              const SizedBox(height: 40),

              // Caller avatar with pulse animation
              _PulsingAvatar(user: widget.caller),

              const SizedBox(height: 24),

              // Caller name
              Text(
                widget.caller.name,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                ),
              ),

              if (widget.call.isGroup)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    widget.groupName ?? 'Group Call',
                    style: const TextStyle(color: Colors.white54, fontSize: 14),
                  ),
                ),

              const Spacer(),

              // Accept / Decline buttons
              Padding(
                padding: const EdgeInsets.only(bottom: 60),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    // Decline
                    Column(
                      children: [
                        GestureDetector(
                          onTap: _declineCall,
                          child: Container(
                            width: 72,
                            height: 72,
                            decoration: const BoxDecoration(
                              color: Colors.red,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.call_end,
                              color: Colors.white,
                              size: 32,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Decline',
                          style: TextStyle(color: Colors.white70),
                        ),
                      ],
                    ),

                    // Accept
                    Column(
                      children: [
                        GestureDetector(
                          onTap: _acceptCall,
                          child: Container(
                            width: 72,
                            height: 72,
                            decoration: const BoxDecoration(
                              color: AppColors.online,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              widget.call.type == CallType.video
                                  ? Icons.videocam
                                  : Icons.call,
                              color: Colors.white,
                              size: 32,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Accept',
                          style: TextStyle(color: Colors.white70),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Pulsing Avatar ────────────────────────────────────────────────────────────
class _PulsingAvatar extends StatefulWidget {
  final UserModel user;
  const _PulsingAvatar({required this.user});

  @override
  State<_PulsingAvatar> createState() => _PulsingAvatarState();
}

class _PulsingAvatarState extends State<_PulsingAvatar>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(seconds: 1),
      vsync: this,
    )..repeat(reverse: true);
    _animation = Tween<double>(
      begin: 1.0,
      end: 1.15,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        return Transform.scale(
          scale: _animation.value,
          child: CircleAvatar(
            radius: 64,
            backgroundColor: AppColors.primary.withValues(alpha: 0.3),
            backgroundImage: widget.user.profilePic.isNotEmpty
                ? CachedNetworkImageProvider(widget.user.profilePic)
                : null,
            child: widget.user.profilePic.isEmpty
                ? Text(
                    widget.user.name.isNotEmpty
                        ? widget.user.name[0].toUpperCase()
                        : '?',
                    style: const TextStyle(
                      fontSize: 52,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  )
                : null,
          ),
        );
      },
    );
  }
}
