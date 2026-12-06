import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:amigos/l10n/l10n.dart';
import 'package:amigos_native/amigos_native.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:video_player/video_player.dart';

import '../../config/app_colors.dart';
import '../../widgets/media/crop_frame.dart';

/// Trim, crop, rotate and mute a video before it is sent (like WhatsApp).
///
/// Returns the edited video, the original file when nothing was changed, or
/// null when the user backs out. [maxDuration] limits the kept part (stories).
Future<File?> editVideo(
  BuildContext context, {
  required String path,
  Duration? maxDuration,
  String? title,
}) {
  return Navigator.of(context).push<File>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) =>
          VideoEditorScreen(path: path, maxDuration: maxDuration, title: title),
    ),
  );
}

class VideoEditorScreen extends StatefulWidget {
  final String path;
  final Duration? maxDuration;
  final String? title;

  const VideoEditorScreen({
    super.key,
    required this.path,
    this.maxDuration,
    this.title,
  });

  @override
  State<VideoEditorScreen> createState() => _VideoEditorScreenState();
}

class _VideoEditorScreenState extends State<VideoEditorScreen> {
  VideoPlayerController? _player;
  List<Uint8List> _frames = const [];
  Duration _length = Duration.zero;

  /// The kept part, in milliseconds.
  int _start = 0;
  int _end = 0;

  int _turns = 0;
  bool _mute = false;
  bool _cropping = false;
  Rect _crop = const Rect.fromLTRB(0, 0, 1, 1);
  double? _aspect;

  bool _saving = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _player?.removeListener(_onTick);
    _player?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final player = VideoPlayerController.file(File(widget.path));
    try {
      await player.initialize();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (!mounted) {
      player.dispose();
      return;
    }
    _length = player.value.duration;
    _end = _length.inMilliseconds;
    final max = widget.maxDuration?.inMilliseconds;
    if (max != null && _end > max) _end = max;
    player.addListener(_onTick);
    setState(() => _player = player);
    unawaited(player.play());
    final info = await AmigosNative.videoFrames(widget.path, count: 10);
    if (mounted && info != null) setState(() => _frames = info.frames);
  }

  /// Loops inside the kept part.
  void _onTick() {
    final v = _player;
    if (v == null) return;
    final at = v.value.position.inMilliseconds;
    if (v.value.isPlaying && (at >= _end || at < _start - 300)) {
      v.seekTo(Duration(milliseconds: _start));
    }
    if (mounted) setState(() {});
  }

  /// The picture as shown on screen (after the file's own rotation).
  Size get _videoSize {
    final v = _player;
    if (v == null || !v.value.isInitialized) return Size.zero;
    return v.value.size;
  }

  /// After the user's quarter turns.
  Size get _shownSize {
    final s = _videoSize;
    return _turns.isOdd ? Size(s.height, s.width) : s;
  }

  bool get _trimmed => _start > 0 || _end < _length.inMilliseconds - 100;

  bool get _cropped =>
      _crop.left > 0.001 ||
      _crop.top > 0.001 ||
      _crop.right < 0.999 ||
      _crop.bottom < 0.999;

  bool get _changed => _trimmed || _cropped || _turns != 0 || _mute;

  void _rotate() {
    setState(() {
      _turns = (_turns + 1) % 4;
      _crop = _aspect == null
          ? CropFrame.rotateClockwise(_crop)
          : CropFrame.initialRect(_shownSize, _aspect);
    });
  }

  void _setAspect(double? a) {
    setState(() {
      _aspect = a;
      _crop = CropFrame.initialRect(_shownSize, a);
    });
  }

  /// The crop in fractions of the upright video before the user's turns
  /// (what the exporter expects).
  Rect get _cropBeforeTurns {
    var r = _crop;
    // Undo each clockwise turn with a counter-clockwise one.
    for (var i = 0; i < _turns; i++) {
      r = Rect.fromLTRB(r.top, 1 - r.right, r.bottom, 1 - r.left);
    }
    return r;
  }

  Future<void> _done() async {
    if (_saving) return;
    if (!_changed) {
      Navigator.of(context).pop(File(widget.path));
      return;
    }
    setState(() => _saving = true);
    await _player?.pause();
    try {
      final dir = await getTemporaryDirectory();
      final out = p.join(dir.path, 'edit_${const Uuid().v4()}.mp4');
      final c = _cropBeforeTurns;
      await AmigosNative.editVideo(
        input: widget.path,
        output: out,
        startMs: _start,
        endMs: _end >= _length.inMilliseconds - 100 ? -1 : _end,
        rotate: _turns * 90,
        crop: [c.left, c.top, c.right, c.bottom],
        mute: _mute,
      );
      if (mounted) Navigator.of(context).pop(File(out));
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not edit the video.'.tr)));
      }
    }
  }

  static String _clock(int ms) {
    final s = (ms / 1000).round();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final v = _player;
    final ready = v != null && v.value.isInitialized;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(widget.title ?? 'Edit video'.tr),
        actions: [
          if (ready && _changed && !_saving)
            TextButton(
              onPressed: () => setState(() {
                _start = 0;
                _end = _length.inMilliseconds;
                final max = widget.maxDuration?.inMilliseconds;
                if (max != null && _end > max) _end = max;
                _turns = 0;
                _mute = false;
                _aspect = null;
                _crop = const Rect.fromLTRB(0, 0, 1, 1);
              }),
              child: Text(
                'Reset'.tr,
                style: const TextStyle(color: Colors.white70),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: _failed
            ? Center(
                child: Text(
                  'Could not open this video.'.tr,
                  style: const TextStyle(color: Colors.white70),
                ),
              )
            : !ready
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  Expanded(child: _preview(v)),
                  if (_cropping) _aspectRow(),
                  _trimBar(),
                  _toolbar(),
                ],
              ),
      ),
    );
  }

  Widget _preview(VideoPlayerController v) {
    final picture = RotatedBox(
      quarterTurns: _turns,
      child: AspectRatio(
        aspectRatio: v.value.aspectRatio,
        child: VideoPlayer(v),
      ),
    );
    if (_cropping) {
      return CropFrame(
        contentSize: _shownSize,
        rect: _crop,
        aspect: _aspect,
        onChanged: (r) => setState(() => _crop = r),
        child: picture,
      );
    }
    // Not cropping: show the kept part only.
    final shown = _shownSize;
    return GestureDetector(
      onTap: () => v.value.isPlaying ? v.pause() : v.play(),
      child: Container(
        color: Colors.black,
        padding: const EdgeInsets.all(24),
        alignment: Alignment.center,
        child: Stack(
          alignment: Alignment.center,
          children: [
            AspectRatio(
              aspectRatio: shown.isEmpty
                  ? 1
                  : (shown.width * _crop.width) / (shown.height * _crop.height),
              child: ClipRect(
                child: FittedBox(
                  fit: BoxFit.fill,
                  child: SizedBox.fromSize(
                    size: Size(
                      shown.width * _crop.width,
                      shown.height * _crop.height,
                    ),
                    child: OverflowBox(
                      alignment: Alignment.topLeft,
                      minWidth: shown.width,
                      maxWidth: shown.width,
                      minHeight: shown.height,
                      maxHeight: shown.height,
                      child: Transform.translate(
                        offset: Offset(
                          -_crop.left * shown.width,
                          -_crop.top * shown.height,
                        ),
                        child: SizedBox.fromSize(size: shown, child: picture),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (!v.value.isPlaying)
              Container(
                width: 64,
                height: 64,
                decoration: const BoxDecoration(
                  color: Colors.black54,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 40,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _aspectRow() {
    final s = _shownSize;
    final options = <(String, double?)>[
      ('Free'.tr, null),
      ('Original'.tr, s.isEmpty ? null : s.width / s.height),
      ('1:1', 1),
      ('4:5', 4 / 5),
      ('9:16', 9 / 16),
      ('16:9', 16 / 9),
    ];
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          for (final (label, a) in options)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(label),
                selected: a == null
                    ? _aspect == null
                    : _aspect != null && (_aspect! - a).abs() < 0.001,
                onSelected: (_) => _setAspect(a),
                labelStyle: const TextStyle(fontSize: 13),
              ),
            ),
        ],
      ),
    );
  }

  Widget _trimBar() {
    final total = _length.inMilliseconds;
    final pos = _player?.value.position.inMilliseconds ?? 0;
    final max = widget.maxDuration?.inMilliseconds;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Column(
        children: [
          Row(
            children: [
              Text(
                _clock(_start),
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const Spacer(),
              Text(
                '${_clock(_end - _start)}${_mute ? '  ·  ${'Muted'.tr}' : ''}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                _clock(_end),
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _TrimStrip(
            frames: _frames,
            total: total,
            start: _start,
            end: _end,
            position: pos,
            maxLength: max,
            onChanged: (s, e, seekTo) {
              setState(() {
                _start = s;
                _end = e;
              });
              _player?.seekTo(Duration(milliseconds: seekTo));
            },
            onStart: () => _player?.pause(),
          ),
        ],
      ),
    );
  }

  Widget _toolbar() {
    Widget tool(IconData icon, String label, VoidCallback onTap, bool on) =>
        Expanded(
          child: InkWell(
            onTap: _saving ? null : onTap,
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, color: on ? AppColors.primary : Colors.white),
                  const SizedBox(height: 2),
                  Text(
                    label,
                    style: TextStyle(
                      color: on ? AppColors.primary : Colors.white70,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 12, 12),
      child: Row(
        children: [
          tool(
            Icons.crop_rounded,
            'Crop'.tr,
            () => setState(() => _cropping = !_cropping),
            _cropping || _cropped,
          ),
          tool(
            Icons.rotate_90_degrees_cw_outlined,
            'Rotate'.tr,
            _rotate,
            _turns != 0,
          ),
          tool(
            _mute ? Icons.volume_off_rounded : Icons.volume_up_rounded,
            _mute ? 'Muted'.tr : 'Sound'.tr,
            () {
              setState(() => _mute = !_mute);
              _player?.setVolume(_mute ? 0 : 1);
            },
            _mute,
          ),
          const SizedBox(width: 8),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.primary,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
            onPressed: _saving ? null : _done,
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.check_rounded),
            label: Text(_saving ? 'Saving…'.tr : 'Done'.tr),
          ),
        ],
      ),
    );
  }
}

/// Frames of the video with two handles: drag a handle to trim, drag the
/// kept part to move it.
class _TrimStrip extends StatefulWidget {
  final List<Uint8List> frames;
  final int total;
  final int start;
  final int end;
  final int position;
  final int? maxLength;
  final void Function(int start, int end, int seekTo) onChanged;
  final VoidCallback onStart;

  const _TrimStrip({
    required this.frames,
    required this.total,
    required this.start,
    required this.end,
    required this.position,
    required this.onChanged,
    required this.onStart,
    this.maxLength,
  });

  @override
  State<_TrimStrip> createState() => _TrimStripState();
}

enum _Drag { start, end, move }

class _TrimStripState extends State<_TrimStrip> {
  static const double _height = 56;
  static const double _handle = 16;
  static const int _minMs = 1000;

  _Drag? _drag;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth - _handle * 2;
        final total = widget.total <= 0 ? 1 : widget.total;
        double x(int ms) => _handle + width * ms / total;
        int ms(double px) =>
            ((px - _handle) / width * total).round().clamp(0, total);
        final left = x(widget.start);
        final right = x(widget.end);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (d) {
            final at = d.localPosition.dx;
            widget.onStart();
            if ((at - left).abs() < _handle * 1.6) {
              _drag = _Drag.start;
            } else if ((at - right).abs() < _handle * 1.6) {
              _drag = _Drag.end;
            } else {
              _drag = _Drag.move;
            }
          },
          onHorizontalDragUpdate: (d) {
            var s = widget.start, e = widget.end;
            final max = widget.maxLength;
            switch (_drag) {
              case _Drag.start:
                s = ms(x(s) + d.delta.dx).clamp(0, e - _minMs);
                if (max != null && e - s > max) s = e - max;
                widget.onChanged(s, e, s);
              case _Drag.end:
                e = ms(x(e) + d.delta.dx).clamp(s + _minMs, total);
                if (max != null && e - s > max) e = s + max;
                widget.onChanged(s, e, e);
              case _Drag.move:
                final len = e - s;
                s = ms(x(s) + d.delta.dx).clamp(0, total - len);
                widget.onChanged(s, s + len, s);
              case null:
                break;
            }
          },
          onHorizontalDragEnd: (_) => _drag = null,
          child: SizedBox(
            height: _height,
            child: Stack(
              children: [
                // Frames.
                Positioned(
                  left: _handle,
                  right: _handle,
                  top: 4,
                  bottom: 4,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: widget.frames.isEmpty
                        ? Container(color: Colors.white12)
                        : Row(
                            children: [
                              for (final f in widget.frames)
                                Expanded(
                                  child: Image.memory(
                                    f,
                                    fit: BoxFit.cover,
                                    height: double.infinity,
                                    gaplessPlayback: true,
                                  ),
                                ),
                            ],
                          ),
                  ),
                ),
                // Dim the parts that are cut away.
                Positioned(
                  left: _handle,
                  width: (left - _handle).clamp(0, double.infinity),
                  top: 4,
                  bottom: 4,
                  child: const ColoredBox(color: Color(0xAA000000)),
                ),
                Positioned(
                  left: right,
                  right: _handle,
                  top: 4,
                  bottom: 4,
                  child: const ColoredBox(color: Color(0xAA000000)),
                ),
                // Frame around the kept part, with handles.
                Positioned(
                  left: left - _handle,
                  width: right - left + _handle * 2,
                  top: 0,
                  bottom: 0,
                  child: CustomPaint(painter: _TrimPainter(_handle)),
                ),
                // Play head.
                if (widget.position >= widget.start &&
                    widget.position <= widget.end)
                  Positioned(
                    left: x(widget.position) - 1,
                    top: 2,
                    bottom: 2,
                    child: Container(width: 2, color: Colors.white),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _TrimPainter extends CustomPainter {
  final double handle;
  _TrimPainter(this.handle);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = AppColors.primary;
    final r = Radius.circular(handle / 2);
    // Handles.
    canvas.drawRRect(
      RRect.fromLTRBAndCorners(
        0,
        0,
        handle,
        size.height,
        topLeft: r,
        bottomLeft: r,
      ),
      paint,
    );
    canvas.drawRRect(
      RRect.fromLTRBAndCorners(
        size.width - handle,
        0,
        size.width,
        size.height,
        topRight: r,
        bottomRight: r,
      ),
      paint,
    );
    // Top and bottom edges.
    canvas.drawRect(
      Rect.fromLTWH(handle, 0, size.width - handle * 2, 4),
      paint,
    );
    canvas.drawRect(
      Rect.fromLTWH(handle, size.height - 4, size.width - handle * 2, 4),
      paint,
    );
    // Grips.
    final grip = Paint()
      ..color = Colors.white
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final cy = size.height / 2;
    canvas.drawLine(
      Offset(handle / 2, cy - 8),
      Offset(handle / 2, cy + 8),
      grip,
    );
    canvas.drawLine(
      Offset(size.width - handle / 2, cy - 8),
      Offset(size.width - handle / 2, cy + 8),
      grip,
    );
  }

  @override
  bool shouldRepaint(_TrimPainter old) => old.handle != handle;
}
