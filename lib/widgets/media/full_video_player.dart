import 'dart:async';
import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../../config/app_colors.dart';

/// A full-screen video like a phone's own player: the picture in the
/// middle and, along the bottom, the time played on the left, a seek bar,
/// the length on the right and play / pause. Tapping the picture shows or
/// hides the controls.
///
/// A video this phone cannot play says so (with "Open in another app" when
/// [onOpenElsewhere] is given) instead of spinning for ever.
class FullVideoPlayer extends StatefulWidget {
  final File file;

  /// Plays as soon as it is ready (and while true; false pauses).
  final bool autoPlay;
  final int quarterTurns;
  final VoidCallback? onOpenElsewhere;

  /// Lifts the controls above something drawn over the bottom (a caption,
  /// a reply button).
  final double bottomInset;

  /// Also told about taps on the picture (e.g. to hide the app bar).
  final VoidCallback? onTap;

  const FullVideoPlayer({
    super.key,
    required this.file,
    this.autoPlay = true,
    this.quarterTurns = 0,
    this.onOpenElsewhere,
    this.bottomInset = 0,
    this.onTap,
  });

  @override
  State<FullVideoPlayer> createState() => _FullVideoPlayerState();
}

class _FullVideoPlayerState extends State<FullVideoPlayer> {
  VideoPlayerController? _video;
  bool _failed = false;
  bool _controls = true;
  Timer? _hide;

  /// While dragging the seek bar: where the thumb is.
  double? _dragMs;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final controller = VideoPlayerController.file(widget.file);
    _video = controller;
    try {
      // A file the decoder chokes on never finishes initialising on some
      // phones: give up after a while.
      await controller.initialize().timeout(const Duration(seconds: 15));
      if (controller.value.hasError ||
          controller.value.size.isEmpty ||
          controller.value.duration == Duration.zero) {
        throw StateError(controller.value.errorDescription ?? 'no video');
      }
    } catch (e) {
      debugPrint('video cannot play: $e');
      if (mounted) setState(() => _failed = true);
      return;
    }
    controller.addListener(_onTick);
    if (!mounted) return;
    if (widget.autoPlay) {
      await controller.play();
      _scheduleHide();
    }
    setState(() {});
  }

  void _onTick() {
    final v = _video;
    if (v == null || !mounted) return;
    if (v.value.hasError && !_failed) {
      setState(() => _failed = true);
      return;
    }
    // Finished: controls back, ready to play again.
    if (!v.value.isPlaying && v.value.position >= v.value.duration) {
      _hide?.cancel();
      _controls = true;
    }
    setState(() {});
  }

  @override
  void didUpdateWidget(FullVideoPlayer old) {
    super.didUpdateWidget(old);
    if (old.autoPlay && !widget.autoPlay) _video?.pause();
  }

  @override
  void dispose() {
    _hide?.cancel();
    _video?.removeListener(_onTick);
    _video?.dispose();
    super.dispose();
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 3), () {
      if (mounted && (_video?.value.isPlaying ?? false)) {
        setState(() => _controls = false);
      }
    });
  }

  Future<void> _togglePlay() async {
    final v = _video;
    if (v == null) return;
    if (v.value.isPlaying) {
      await v.pause();
      _hide?.cancel();
    } else {
      if (v.value.position >= v.value.duration) await v.seekTo(Duration.zero);
      await v.play();
      _scheduleHide();
    }
    setState(() => _controls = true);
  }

  void _toggleControls() {
    widget.onTap?.call();
    setState(() => _controls = !_controls);
    if (_controls) _scheduleHide();
  }

  static String _time(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(h > 0 ? 2 : 1, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return _error();
    final v = _video;
    if (v == null || !v.value.isInitialized) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }
    final value = v.value;
    final totalMs = value.duration.inMilliseconds.toDouble();
    final posMs = (_dragMs ?? value.position.inMilliseconds.toDouble()).clamp(
      0.0,
      totalMs <= 0 ? 0.0 : totalMs,
    );
    final bottom = MediaQuery.paddingOf(context).bottom + widget.bottomInset;

    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleControls,
          child: Center(
            child: RotatedBox(
              quarterTurns: widget.quarterTurns,
              child: AspectRatio(
                aspectRatio: value.aspectRatio,
                child: VideoPlayer(v),
              ),
            ),
          ),
        ),
        // Big play button in the middle while paused.
        if (!value.isPlaying && _controls)
          Center(
            child: GestureDetector(
              onTap: _togglePlay,
              child: Container(
                width: 68,
                height: 68,
                decoration: const BoxDecoration(
                  color: Colors.black54,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 42,
                ),
              ),
            ),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: IgnorePointer(
            ignoring: !_controls,
            child: AnimatedOpacity(
              opacity: _controls ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: Container(
                padding: EdgeInsets.fromLTRB(8, 24, 12, bottom + 8),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.black87],
                  ),
                ),
                child: Row(
                  children: [
                    IconButton(
                      onPressed: _togglePlay,
                      icon: Icon(
                        value.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 30,
                      ),
                    ),
                    Text(
                      _time(Duration(milliseconds: posMs.round())),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 3,
                          activeTrackColor: AppColors.primary,
                          inactiveTrackColor: Colors.white24,
                          thumbColor: Colors.white,
                          overlayColor: Colors.white24,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 7,
                          ),
                        ),
                        child: Slider(
                          value: posMs,
                          max: totalMs <= 0 ? 1 : totalMs,
                          onChangeStart: (x) {
                            _hide?.cancel();
                            setState(() => _dragMs = x);
                          },
                          onChanged: (x) => setState(() => _dragMs = x),
                          onChangeEnd: (x) async {
                            await v.seekTo(Duration(milliseconds: x.round()));
                            if (mounted) setState(() => _dragMs = null);
                            if (v.value.isPlaying) _scheduleHide();
                          },
                        ),
                      ),
                    ),
                    Text(
                      _time(value.duration),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _error() => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.videocam_off_outlined,
            color: Colors.white54,
            size: 52,
          ),
          const SizedBox(height: 12),
          Text(
            "This video can't be played on this phone".tr,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, fontSize: 15),
          ),
          if (widget.onOpenElsewhere != null) ...[
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: widget.onOpenElsewhere,
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Colors.white38),
              ),
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: Text('Open in another app'.tr),
            ),
          ],
        ],
      ),
    ),
  );
}

/// A ring that fills as a file arrives, with the percentage inside (a plain
/// spinner until the size is known).
class DownloadProgress extends StatelessWidget {
  final double? progress;
  final String? label;

  const DownloadProgress({super.key, this.progress, this.label});

  @override
  Widget build(BuildContext context) {
    final p = progress;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 64,
          height: 64,
          child: Stack(
            alignment: Alignment.center,
            children: [
              SizedBox.expand(
                child: CircularProgressIndicator(
                  value: p == null || p <= 0 ? null : p,
                  strokeWidth: 4,
                  color: Colors.white,
                  backgroundColor: Colors.white12,
                ),
              ),
              if (p != null)
                Text(
                  '${(p * 100).floor()}%',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        ),
        if (label != null) ...[
          const SizedBox(height: 14),
          Text(
            label!,
            style: const TextStyle(color: Colors.white70, fontSize: 14),
          ),
        ],
      ],
    );
  }
}
