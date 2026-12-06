import 'package:flutter/material.dart';

/// A picture that fills the whole screen and zooms like the gallery app:
/// pinch to zoom, drag to look around, double-tap to zoom in where you
/// tapped and double-tap again to go back.
///
/// [onZoomChanged] says when the picture is zoomed in, so a surrounding
/// PageView can stop swiping while the user pans the picture.
class ZoomableImage extends StatefulWidget {
  final Widget child;
  final ValueChanged<bool>? onZoomChanged;
  final VoidCallback? onTap;
  final double maxScale;
  final double doubleTapScale;

  const ZoomableImage({
    super.key,
    required this.child,
    this.onZoomChanged,
    this.onTap,
    this.maxScale = 5,
    this.doubleTapScale = 2.5,
  });

  @override
  State<ZoomableImage> createState() => _ZoomableImageState();
}

class _ZoomableImageState extends State<ZoomableImage>
    with SingleTickerProviderStateMixin {
  final TransformationController _controller = TransformationController();
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addListener(() => _controller.value = _tween!.evaluate(_curve));
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _anim,
    curve: Curves.easeOutCubic,
  );
  Matrix4Tween? _tween;
  Offset _tapAt = Offset.zero;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    _controller.dispose();
    _curve.dispose();
    _anim.dispose();
    super.dispose();
  }

  void _onChanged() {
    final zoomed = _controller.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed != _zoomed) {
      _zoomed = zoomed;
      widget.onZoomChanged?.call(zoomed);
    }
  }

  void _animateTo(Matrix4 target) {
    _tween = Matrix4Tween(begin: _controller.value, end: target);
    _anim.forward(from: 0);
  }

  void _onDoubleTap() {
    if (_zoomed) {
      _animateTo(Matrix4.identity());
      return;
    }
    final s = widget.doubleTapScale;
    // Keep the tapped point under the finger while zooming in.
    final target = Matrix4.identity()
      ..translateByDouble(-_tapAt.dx * (s - 1), -_tapAt.dy * (s - 1), 0, 1)
      ..scaleByDouble(s, s, 1, 1);
    _animateTo(target);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onTap,
      onDoubleTapDown: (d) => _tapAt = d.localPosition,
      onDoubleTap: _onDoubleTap,
      child: InteractiveViewer(
        transformationController: _controller,
        minScale: 1,
        maxScale: widget.maxScale,
        // The whole screen is the zoom area, not just the picture's box.
        child: SizedBox.expand(child: widget.child),
      ),
    );
  }
}
