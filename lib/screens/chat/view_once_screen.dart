import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../../models/message_model.dart';
import '../../services/chat_repository.dart';
import '../../services/secure_screen.dart';

/// Shows a view-once photo or video one time. Screenshots are blocked on
/// Android while it is open; when it closes the copy is destroyed and the
/// sender sees "Opened".
class ViewOnceScreen extends StatefulWidget {
  final MessageModel message;
  final List<String> recipients;

  const ViewOnceScreen({
    super.key,
    required this.message,
    required this.recipients,
  });

  @override
  State<ViewOnceScreen> createState() => _ViewOnceScreenState();
}

class _ViewOnceScreenState extends State<ViewOnceScreen> {
  File? _file;
  bool _failed = false;
  VideoPlayerController? _video;

  bool get _isVideo => widget.message.type == MessageType.video;

  @override
  void initState() {
    super.initState();
    SecureScreen.enable();
    _open();
  }

  Future<void> _open() async {
    final file = await ChatRepository.instance.openViewOnce(widget.message);
    if (!mounted) return;
    if (file == null) {
      setState(() => _failed = true);
      return;
    }
    if (_isVideo) {
      final controller = VideoPlayerController.file(file);
      await controller.initialize();
      await controller.play();
      _video = controller;
    }
    setState(() => _file = file);
  }

  @override
  void dispose() {
    _video?.dispose();
    SecureScreen.disable();
    // Opened (or tried): it is gone for good either way.
    if (_file != null) {
      ChatRepository.instance.closeViewOnce(
        widget.message,
        _file,
        widget.recipients,
      );
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final file = _file;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          'View once'.tr,
          style: const TextStyle(color: Colors.white),
        ),
      ),
      body: Center(
        child: _failed
            ? Text(
                'This photo or video is no longer available'.tr,
                style: const TextStyle(color: Colors.white70),
                textAlign: TextAlign.center,
              )
            : file == null
            ? const CircularProgressIndicator(color: Colors.white)
            : _isVideo
            ? AspectRatio(
                aspectRatio: _video!.value.aspectRatio,
                child: VideoPlayer(_video!),
              )
            : InteractiveViewer(child: Image.file(file)),
      ),
    );
  }
}
