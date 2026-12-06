import '../../services/secure_media.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'package:visibility_detector/visibility_detector.dart';

class PostVideoPlayer extends StatefulWidget {
  final String videoUrl;
  final String? thumbnailUrl;
  final bool autoplay;
  final VoidCallback? onTap;
  final String postId; // unique key for visibility detector

  const PostVideoPlayer({
    super.key,
    required this.videoUrl,
    required this.postId,
    this.thumbnailUrl,
    this.autoplay = false,
    this.onTap,
  });

  @override
  State<PostVideoPlayer> createState() => _PostVideoPlayerState();
}

class _PostVideoPlayerState extends State<PostVideoPlayer> {
  VideoPlayerController? _controller;
  bool _initialized = false;
  bool _visible = false;
  bool _isMuted = true;

  @override
  void initState() {
    super.initState();
    if (widget.autoplay) _initPlayer();
  }

  Future<void> _initPlayer() async {
    if (_controller != null) return; // already initialized

    // Story videos are always encrypted.
    try {
      final file = await SecureMedia.file(widget.videoUrl);
      if (!mounted) return;
      _controller = VideoPlayerController.file(file);
    } catch (e) {
      debugPrint('Video decrypt error: $e');
      return;
    }

    try {
      await _controller!.initialize();
      _controller!.setLooping(true);
      _controller!.setVolume(0); // muted in feed
      _isMuted = true;

      if (mounted) {
        setState(() => _initialized = true);
        // Only play if currently visible
        if (_visible) _controller!.play();
      }
    } catch (e) {
      debugPrint('Video init error: $e');
    }
  }

  void _onVisibilityChanged(VisibilityInfo info) {
    final isVisible = info.visibleFraction > 0.5;

    if (isVisible == _visible) return;
    _visible = isVisible;

    if (!_initialized) {
      if (isVisible) _initPlayer();
      return;
    }

    if (isVisible) {
      _controller?.play();
    } else {
      _controller?.pause();
    }
  }

  @override
  void dispose() {
    _controller?.pause();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return VisibilityDetector(
      key: Key('post_video_${widget.postId}'),
      onVisibilityChanged: _onVisibilityChanged,
      child: GestureDetector(
        onTap: widget.onTap,
        child: ClipRect(
          child: SizedBox(
            width: double.infinity,
            height: double.infinity,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // ── Video or thumbnail ─────────────────────────────────
                if (_initialized && _controller != null)
                  OverflowBox(
                    maxWidth: double.infinity,
                    maxHeight: double.infinity,
                    child: FittedBox(
                      fit: BoxFit.cover,
                      child: SizedBox(
                        width: _controller!.value.size.width,
                        height: _controller!.value.size.height,
                        child: VideoPlayer(_controller!),
                      ),
                    ),
                  )
                else if (widget.thumbnailUrl != null &&
                    widget.thumbnailUrl!.isNotEmpty)
                  SecureNetworkImage(
                    imageUrl: widget.thumbnailUrl!,
                    story: true,
                    fit: BoxFit.cover,
                    width: double.infinity,
                    height: double.infinity,
                    placeholder: (_) => Container(color: Colors.black87),
                    errorWidget: (_) => Container(color: Colors.black87),
                  )
                else
                  Container(color: Colors.black87),

                // ── Loading indicator ─────────────────────────────────
                if (!_initialized)
                  const Center(
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2,
                    ),
                  ),

                // ── Mute badge ────────────────────────────────────────
                // FIND the mute badge Positioned and REPLACE:
                if (_initialized)
                  Positioned(
                    top: 8,
                    right: 8,
                    child: GestureDetector(
                      onTap: () {
                        setState(() {
                          _isMuted = !_isMuted;
                          _controller!.setVolume(_isMuted ? 0 : 1.0);
                        });
                      },
                      behavior: HitTestBehavior.opaque, // ← absorbs tap
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: const BoxDecoration(
                          color: Colors.black54,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          _isMuted ? Icons.volume_off : Icons.volume_up,
                          color: Colors.white,
                          size: 18,
                        ),
                      ),
                    ),
                  ),

                // ── Video label ───────────────────────────────────────
                Positioned(
                  bottom: 8,
                  left: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.videocam, color: Colors.white, size: 13),
                        SizedBox(width: 3),
                        Text(
                          'Video'.tr,
                          style: TextStyle(color: Colors.white, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
