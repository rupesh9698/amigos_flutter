import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../config/app_colors.dart';
import '../../widgets/media/crop_frame.dart';

/// Crop & rotate a photo inside the app (replaces the old system cropper,
/// which forced portrait and used deprecated status-bar calls).
///
/// [aspect] locks the shape (1 = square, for profile and group photos);
/// [circle] shows a round guide. Returns the edited picture, or null when
/// the user backs out.
Future<File?> cropImage(
  BuildContext context, {
  required String path,
  double? aspect,
  bool circle = false,
  String? title,
  bool png = false,
}) {
  return Navigator.of(context).push<File>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => ImageCropScreen(
        path: path,
        aspect: aspect,
        circle: circle,
        title: title,
        png: png,
      ),
    ),
  );
}

class ImageCropScreen extends StatefulWidget {
  final String path;
  final double? aspect;
  final bool circle;
  final String? title;

  /// Keep transparency (stickers) instead of saving a JPEG.
  final bool png;

  const ImageCropScreen({
    super.key,
    required this.path,
    this.aspect,
    this.circle = false,
    this.title,
    this.png = false,
  });

  @override
  State<ImageCropScreen> createState() => _ImageCropScreenState();
}

class _ImageCropScreenState extends State<ImageCropScreen> {
  /// Big enough for any phone screen, small enough to never run out of
  /// memory with a 200-megapixel photo.
  static const int _maxSide = 3072;

  ui.Image? _image;
  int _turns = 0;
  Rect _rect = const Rect.fromLTRB(0, 0, 1, 1);
  double? _aspect;
  bool _saving = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _aspect = widget.aspect;
    _load();
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final bytes = await File(widget.path).readAsBytes();
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final desc = await ui.ImageDescriptor.encoded(buffer);
      final w = desc.width, h = desc.height;
      final scale = math.min(1.0, _maxSide / math.max(w, h));
      final codec = await desc.instantiateCodec(
        targetWidth: (w * scale).round(),
        targetHeight: (h * scale).round(),
      );
      final frame = await codec.getNextFrame();
      if (!mounted) return;
      setState(() {
        _image = frame.image;
        _rect = CropFrame.initialRect(_shownSize, _aspect);
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Size get _shownSize {
    final img = _image;
    if (img == null) return Size.zero;
    final w = img.width.toDouble(), h = img.height.toDouble();
    return _turns.isOdd ? Size(h, w) : Size(w, h);
  }

  void _rotate() {
    setState(() {
      _turns = (_turns + 1) % 4;
      _rect = _aspect == null
          ? CropFrame.rotateClockwise(_rect)
          : CropFrame.initialRect(_shownSize, _aspect);
    });
  }

  void _setAspect(double? a) {
    setState(() {
      _aspect = a;
      _rect = CropFrame.initialRect(_shownSize, a);
    });
  }

  void _reset() {
    setState(() {
      _turns = 0;
      _aspect = widget.aspect;
      _rect = CropFrame.initialRect(_shownSize, _aspect);
    });
  }

  Future<void> _done() async {
    final img = _image;
    if (img == null || _saving) return;
    setState(() => _saving = true);
    try {
      final w = img.width.toDouble(), h = img.height.toDouble();
      final shown = _shownSize;
      final crop = Rect.fromLTRB(
        _rect.left * shown.width,
        _rect.top * shown.height,
        _rect.right * shown.width,
        _rect.bottom * shown.height,
      );
      final outW = math.max(1, crop.width.round());
      final outH = math.max(1, crop.height.round());
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)
        ..translate(-crop.left, -crop.top)
        ..translate(shown.width / 2, shown.height / 2)
        ..rotate(_turns * math.pi / 2)
        ..translate(-w / 2, -h / 2);
      canvas.drawImage(
        img,
        Offset.zero,
        Paint()..filterQuality = FilterQuality.high,
      );
      final out = await recorder.endRecording().toImage(outW, outH);
      final data = await out.toByteData(format: ui.ImageByteFormat.png);
      out.dispose();
      if (data == null) throw StateError('encode');
      final pngBytes = data.buffer.asUint8List();
      final dir = await getTemporaryDirectory();
      final id = const Uuid().v4();
      File file;
      if (widget.png) {
        file = File(p.join(dir.path, 'crop_$id.png'));
        await file.writeAsBytes(pngBytes, flush: true);
      } else {
        final jpg = await FlutterImageCompress.compressWithList(
          pngBytes,
          minWidth: outW,
          minHeight: outH,
          quality: 92,
          format: CompressFormat.jpeg,
        );
        file = File(p.join(dir.path, 'crop_$id.jpg'));
        await file.writeAsBytes(jpg, flush: true);
      }
      if (mounted) Navigator.of(context).pop(file);
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not edit the photo.'.tr)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final img = _image;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(widget.title ?? 'Crop & rotate'.tr),
        actions: [
          TextButton(
            onPressed: img == null ? null : _reset,
            child: Text(
              'Reset'.tr,
              style: const TextStyle(color: Colors.white70),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _failed
                  ? Center(
                      child: Text(
                        'Could not open this photo.'.tr,
                        style: const TextStyle(color: Colors.white70),
                      ),
                    )
                  : img == null
                  ? const Center(child: CircularProgressIndicator())
                  : CropFrame(
                      contentSize: _shownSize,
                      rect: _rect,
                      aspect: _aspect,
                      circle: widget.circle,
                      onChanged: (r) => setState(() => _rect = r),
                      child: RotatedBox(
                        quarterTurns: _turns,
                        child: RawImage(image: img, fit: BoxFit.fill),
                      ),
                    ),
            ),
            if (widget.aspect == null && img != null) _aspectRow(),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Rotate'.tr,
                    onPressed: img == null ? null : _rotate,
                    icon: const Icon(
                      Icons.rotate_90_degrees_cw_outlined,
                      color: Colors.white,
                    ),
                  ),
                  const Spacer(),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 12,
                      ),
                    ),
                    onPressed: img == null || _saving ? null : _done,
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
                    label: Text('Done'.tr),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _aspectRow() {
    final img = _image!;
    final original = img.width / img.height;
    final options = <(String, double?)>[
      ('Free'.tr, null),
      ('Original'.tr, _turns.isOdd ? 1 / original : original),
      ('1:1', 1),
      ('4:3', 4 / 3),
      ('3:4', 3 / 4),
      ('16:9', 16 / 9),
      ('9:16', 9 / 16),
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
}
