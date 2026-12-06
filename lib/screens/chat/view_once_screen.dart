import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import '../../widgets/media/full_video_player.dart';

import '../../widgets/media/zoomable_image.dart';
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

  double? _progress;

  bool get _isVideo => widget.message.type == MessageType.video;

  @override
  void initState() {
    super.initState();
    SecureScreen.enable();
    _open();
  }

  Future<void> _open() async {
    File? file;
    try {
      file = await ChatRepository.instance.openViewOnce(
        widget.message,
        onProgress: (x) {
          if (mounted) setState(() => _progress = x);
        },
      );
    } catch (e) {
      debugPrint('view once failed: $e');
    }
    if (!mounted) {
      // Left while it was downloading: the copy must not stay behind.
      if (file != null && file.existsSync()) await file.delete();
      return;
    }
    setState(() {
      _file = file;
      _failed = file == null;
    });
  }

  @override
  void dispose() {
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
      extendBodyBehindAppBar: _isVideo,
      appBar: AppBar(
        backgroundColor: _isVideo ? Colors.transparent : Colors.black,
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          'View once'.tr,
          style: const TextStyle(color: Colors.white),
        ),
      ),
      body: _failed
          ? Center(
              child: Text(
                'This photo or video is no longer available'.tr,
                style: const TextStyle(color: Colors.white70),
                textAlign: TextAlign.center,
              ),
            )
          : file == null
          ? Center(child: DownloadProgress(progress: _progress))
          : _isVideo
          // No "open in another app": a view-once video stays in Amigos.
          ? FullVideoPlayer(file: file)
          : Center(
              child: ZoomableImage(
                child: Image.file(file, fit: BoxFit.contain),
              ),
            ),
    );
  }
}
