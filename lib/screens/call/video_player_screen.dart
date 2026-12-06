import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import '../../config/app_colors.dart';
import '../../services/secure_media.dart';

class VideoPlayerScreen extends StatefulWidget {
  final String videoUrl;

  /// A copy already saved on this device — played instead of streaming.
  final String? localPath;

  const VideoPlayerScreen({super.key, required this.videoUrl, this.localPath});

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  VideoPlayerController _controller = VideoPlayerController.networkUrl(
    Uri.parse('about:blank'),
  );
  bool _isInitialized = false;
  bool _failed = false;
  bool _showControls = true;
  bool _isBuffering = false;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    _initializePlayer();
  }

  Future<void> _initializePlayer() async {
    final local = widget.localPath;
    final blank = _controller;
    try {
      if (local != null && File(local).existsSync()) {
        _controller = VideoPlayerController.file(File(local));
      } else if (SecureMedia.isEncrypted(widget.videoUrl)) {
        // An encrypted story video: opened into a private file first.
        final file = await SecureMedia.file(widget.videoUrl);
        if (!mounted) return;
        _controller = VideoPlayerController.file(file);
      } else {
        _controller = VideoPlayerController.networkUrl(
          Uri.parse(widget.videoUrl),
        );
      }
      if (!identical(blank, _controller)) await blank.dispose();
      await _controller.initialize().timeout(const Duration(seconds: 20));
    } catch (e) {
      debugPrint('video cannot play: $e');
      if (mounted) setState(() => _failed = true);
      return;
    }
    _controller.addListener(_onPlayerChanged);
    _controller.play();

    if (mounted) setState(() => _isInitialized = true);
  }

  void _onPlayerChanged() {
    if (!mounted) return;
    setState(() {
      _isBuffering = _controller.value.isBuffering;
    });

    // Hide controls after 3 seconds of playing
    if (_controller.value.isPlaying && _showControls) {
      Future.delayed(const Duration(seconds: 3), () {
        if (mounted && _controller.value.isPlaying) {
          setState(() => _showControls = false);
        }
      });
    }
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
  }

  void _togglePlay() {
    if (_controller.value.isPlaying) {
      _controller.pause();
      setState(() => _showControls = true);
    } else {
      _controller.play();
    }
  }

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  void dispose() {
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    _controller.removeListener(_onPlayerChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onTap: _toggleControls,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // ── Video ────────────────────────────────────────────────────────
            Center(
              child: _isInitialized
                  ? AspectRatio(
                      aspectRatio: _controller.value.aspectRatio,
                      child: VideoPlayer(_controller),
                    )
                  : _failed
                  ? const Icon(
                      Icons.videocam_off_outlined,
                      color: Colors.white54,
                      size: 52,
                    )
                  : const CircularProgressIndicator(color: Colors.white),
            ),

            // ── Buffering indicator ──────────────────────────────────────────
            if (_isBuffering)
              const Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),

            // ── Controls overlay ─────────────────────────────────────────────
            AnimatedOpacity(
              opacity: _showControls ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 300),
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.6),
                      Colors.transparent,
                      Colors.transparent,
                      Colors.black.withValues(alpha: 0.8),
                    ],
                  ),
                ),
                child: Column(
                  children: [
                    // ── Top bar ───────────────────────────────────────────
                    SafeArea(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Row(
                          children: [
                            IconButton(
                              icon: const Icon(
                                Icons.arrow_back,
                                color: Colors.white,
                              ),
                              onPressed: () => Navigator.pop(context),
                            ),
                          ],
                        ),
                      ),
                    ),

                    // ── Center play/pause ─────────────────────────────────
                    Expanded(
                      child: Center(
                        child: _isInitialized
                            ? GestureDetector(
                                onTap: _togglePlay,
                                child: AnimatedOpacity(
                                  opacity: _showControls ? 1.0 : 0.0,
                                  duration: const Duration(milliseconds: 300),
                                  child: Container(
                                    width: 64,
                                    height: 64,
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(
                                        alpha: 0.5,
                                      ),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      _controller.value.isPlaying
                                          ? Icons.pause
                                          : Icons.play_arrow,
                                      color: Colors.white,
                                      size: 36,
                                    ),
                                  ),
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ),

                    // ── Bottom seek bar ───────────────────────────────────
                    if (_isInitialized)
                      Padding(
                        padding: EdgeInsets.only(
                          left: 16,
                          right: 16,
                          bottom: MediaQuery.of(context).padding.bottom + 16,
                        ),
                        child: Column(
                          children: [
                            ValueListenableBuilder(
                              valueListenable: _controller,
                              builder: (_, value, _) {
                                return Column(
                                  children: [
                                    // Seek bar
                                    SliderTheme(
                                      data: SliderTheme.of(context).copyWith(
                                        activeTrackColor: AppColors.primary,
                                        inactiveTrackColor: Colors.white
                                            .withValues(alpha: 0.3),
                                        thumbColor: AppColors.primary,
                                        thumbShape: const RoundSliderThumbShape(
                                          enabledThumbRadius: 8,
                                        ),
                                        overlayShape:
                                            const RoundSliderOverlayShape(
                                              overlayRadius: 16,
                                            ),
                                        trackHeight: 3,
                                      ),
                                      child: Slider(
                                        value: value.position.inMilliseconds
                                            .toDouble()
                                            .clamp(
                                              0,
                                              value.duration.inMilliseconds
                                                  .toDouble(),
                                            ),
                                        min: 0,
                                        max: value.duration.inMilliseconds
                                            .toDouble(),
                                        onChanged: (pos) {
                                          _controller.seekTo(
                                            Duration(milliseconds: pos.toInt()),
                                          );
                                        },
                                      ),
                                    ),

                                    // Time labels
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text(
                                            _formatDuration(value.position),
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 12,
                                            ),
                                          ),
                                          Text(
                                            _formatDuration(value.duration),
                                            style: const TextStyle(
                                              color: Colors.white70,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
