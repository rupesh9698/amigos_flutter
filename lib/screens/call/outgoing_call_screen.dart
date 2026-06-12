import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../config/app_colors.dart';
import '../../models/call_model.dart';
import '../../models/user_model.dart';
import '../../services/call_service.dart';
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
  final CallService _callService = CallService();
  StreamSubscription? _callSubscription;
  bool _isEnding = false;

  @override
  void initState() {
    super.initState();
    _listenToCallStatus();

    // Wait 2 seconds before starting the 60s timeout
    // (gives Firestore time to propagate the new document)
    // Auto-cancel after 60 seconds (missed call)
    Future.delayed(const Duration(seconds: 2), () {
      if (!mounted) return;
      Future.delayed(const Duration(seconds: 60), () {
        if (mounted && !_isEnding) {
          _handleEnd();
        }
      });
    });
  }

  void _listenToCallStatus() {
    _callSubscription = _callService.streamCall(widget.call.id).listen((call) {
      if (!mounted || call == null) return;

      if (call.status == CallStatus.accepted) {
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
      } else if (call.status == CallStatus.declined) {
        _showSnack('Call declined');
        if (mounted) Navigator.pop(context);
      } else if (call.status == CallStatus.ended) {
        if (mounted) Navigator.pop(context);
      }
    });
  }

  Future<void> _handleEnd() async {
    if (_isEnding) return;
    _isEnding = true;
    await _callService.endCall(widget.call.id);
    if (mounted) Navigator.pop(context);
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(12),
      ),
    );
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

              // Call type label
              Text(
                widget.call.type == CallType.video
                    ? 'Video Call'
                    : 'Voice Call',
                style: const TextStyle(color: Colors.white70, fontSize: 16),
              ),

              const SizedBox(height: 40),

              // Avatar
              CircleAvatar(
                radius: 64,
                backgroundColor: AppColors.primary.withValues(alpha: 0.3),
                backgroundImage:
                    (widget.receiver?.profilePic.isNotEmpty ?? false)
                    ? CachedNetworkImageProvider(widget.receiver!.profilePic)
                    : (widget.groupImage?.isNotEmpty ?? false)
                    ? CachedNetworkImageProvider(widget.groupImage!)
                    : null,
                child:
                    (widget.receiver?.profilePic.isEmpty ?? true) &&
                        (widget.groupImage?.isEmpty ?? true)
                    ? Text(
                        widget.call.isGroup
                            ? (widget.groupName?.isNotEmpty == true
                                  ? widget.groupName![0].toUpperCase()
                                  : '?')
                            : (widget.receiver?.name.isNotEmpty == true
                                  ? widget.receiver!.name[0].toUpperCase()
                                  : '?'),
                        style: const TextStyle(
                          fontSize: 52,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      )
                    : null,
              ),

              const SizedBox(height: 24),

              // Name
              Text(
                widget.call.isGroup
                    ? (widget.groupName ?? 'Group Call')
                    : (widget.receiver?.name ?? ''),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),

              const SizedBox(height: 12),

              // Ringing animation
              _RingingText(),

              const Spacer(),

              // End call button
              Padding(
                padding: const EdgeInsets.only(bottom: 60),
                child: GestureDetector(
                  onTap: _handleEnd,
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
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RingingText extends StatefulWidget {
  @override
  State<_RingingText> createState() => _RingingTextState();
}

class _RingingTextState extends State<_RingingText> {
  int _dots = 1;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 600), (_) {
      if (mounted) setState(() => _dots = (_dots % 3) + 1);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      'Ringing${'.' * _dots}',
      style: const TextStyle(color: Colors.white60, fontSize: 18),
    );
  }
}
