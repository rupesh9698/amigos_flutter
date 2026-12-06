import 'dart:math' as math;

import 'package:flutter/material.dart';

/// A crop rectangle drawn over a picture or video that is shown fitted
/// (BoxFit.contain) inside the available space.
///
/// [rect] is in fractions (0..1) of the shown content. Drag a corner or an
/// edge to resize, drag inside to move. With [aspect] (width / height in real
/// pixels) the rectangle keeps that shape; [circle] shows a round mask (for
/// profile photos) over a square rectangle.
class CropFrame extends StatefulWidget {
  final Size contentSize;
  final Rect rect;
  final double? aspect;
  final bool circle;
  final ValueChanged<Rect> onChanged;
  final Widget child;
  final EdgeInsets padding;

  const CropFrame({
    super.key,
    required this.contentSize,
    required this.rect,
    required this.onChanged,
    required this.child,
    this.aspect,
    this.circle = false,
    this.padding = const EdgeInsets.all(24),
  });

  /// The biggest centred rectangle of [aspect] (real pixels) inside content
  /// of [size], in fractions. Null aspect: the whole picture.
  static Rect initialRect(Size size, double? aspect) {
    if (aspect == null || size.isEmpty) return const Rect.fromLTRB(0, 0, 1, 1);
    // Width / height in fractions for that pixel shape.
    final a = aspect * size.height / size.width;
    var w = 1.0, h = 1.0;
    if (a > 1) {
      h = 1 / a;
    } else {
      w = a;
    }
    return Rect.fromLTWH((1 - w) / 2, (1 - h) / 2, w, h);
  }

  /// [r] after turning the content a quarter turn clockwise.
  static Rect rotateClockwise(Rect r) =>
      Rect.fromLTRB(1 - r.bottom, r.left, 1 - r.top, r.right);

  @override
  State<CropFrame> createState() => _CropFrameState();
}

enum _Grip { move, tl, tr, bl, br, l, t, r, b }

class _CropFrameState extends State<CropFrame> {
  static const double _handle = 30;
  static const double _min = 0.08;

  _Grip? _grip;
  Size _shown = Size.zero;

  _Grip _gripAt(Offset p) {
    final r = _toPixels(widget.rect);
    bool near(Offset a) => (p - a).distance <= _handle;
    if (near(r.topLeft)) return _Grip.tl;
    if (near(r.topRight)) return _Grip.tr;
    if (near(r.bottomLeft)) return _Grip.bl;
    if (near(r.bottomRight)) return _Grip.br;
    if (widget.aspect == null) {
      if ((p.dx - r.left).abs() < _handle / 1.5 &&
          p.dy > r.top &&
          p.dy < r.bottom) {
        return _Grip.l;
      }
      if ((p.dx - r.right).abs() < _handle / 1.5 &&
          p.dy > r.top &&
          p.dy < r.bottom) {
        return _Grip.r;
      }
      if ((p.dy - r.top).abs() < _handle / 1.5 &&
          p.dx > r.left &&
          p.dx < r.right) {
        return _Grip.t;
      }
      if ((p.dy - r.bottom).abs() < _handle / 1.5 &&
          p.dx > r.left &&
          p.dx < r.right) {
        return _Grip.b;
      }
    }
    return _Grip.move;
  }

  Rect _toPixels(Rect f) => Rect.fromLTRB(
    f.left * _shown.width,
    f.top * _shown.height,
    f.right * _shown.width,
    f.bottom * _shown.height,
  );

  void _drag(Offset delta) {
    if (_shown.isEmpty) return;
    final dx = delta.dx / _shown.width;
    final dy = delta.dy / _shown.height;
    var r = widget.rect;
    final grip = _grip ?? _Grip.move;
    if (grip == _Grip.move) {
      final nx = (r.left + dx).clamp(0.0, 1 - r.width);
      final ny = (r.top + dy).clamp(0.0, 1 - r.height);
      widget.onChanged(Rect.fromLTWH(nx, ny, r.width, r.height));
      return;
    }
    final aspect = widget.aspect;
    if (aspect != null) {
      // Keep the shape: the corner moves along the diagonal.
      final a = aspect * widget.contentSize.height / widget.contentSize.width;
      final grow = switch (grip) {
        _Grip.br => (dx + dy * a) / 2,
        _Grip.tl => -(dx + dy * a) / 2,
        _Grip.tr => (dx - dy * a) / 2,
        _ => (-dx + dy * a) / 2, // bl
      };
      var w = (r.width + grow).clamp(_min, 1.0);
      var h = w / a;
      if (h > 1) {
        h = 1;
        w = a;
      }
      if (h < _min) {
        h = _min;
        w = h * a;
      }
      // Anchor: the opposite corner stays put.
      double left = switch (grip) {
        _Grip.tl || _Grip.bl => r.right - w,
        _ => r.left,
      };
      double top = switch (grip) {
        _Grip.tl || _Grip.tr => r.bottom - h,
        _ => r.top,
      };
      left = left.clamp(0.0, 1 - w);
      top = top.clamp(0.0, 1 - h);
      widget.onChanged(Rect.fromLTWH(left, top, w, h));
      return;
    }
    var l = r.left, t = r.top, rt = r.right, b = r.bottom;
    if (grip == _Grip.tl || grip == _Grip.bl || grip == _Grip.l) {
      l = (l + dx).clamp(0.0, rt - _min);
    }
    if (grip == _Grip.tr || grip == _Grip.br || grip == _Grip.r) {
      rt = (rt + dx).clamp(l + _min, 1.0);
    }
    if (grip == _Grip.tl || grip == _Grip.tr || grip == _Grip.t) {
      t = (t + dy).clamp(0.0, b - _min);
    }
    if (grip == _Grip.bl || grip == _Grip.br || grip == _Grip.b) {
      b = (b + dy).clamp(t + _min, 1.0);
    }
    widget.onChanged(Rect.fromLTRB(l, t, rt, b));
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final avail = widget.padding.deflateSize(box.biggest);
        final c = widget.contentSize;
        final scale = c.isEmpty
            ? 1.0
            : math.min(avail.width / c.width, avail.height / c.height);
        _shown = Size(c.width * scale, c.height * scale);
        return Center(
          child: SizedBox.fromSize(
            size: _shown,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (d) => _grip = _gripAt(d.localPosition),
              onPanUpdate: (d) => _drag(d.delta),
              onPanEnd: (_) => _grip = null,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  widget.child,
                  CustomPaint(
                    painter: _CropPainter(
                      rect: _toPixels(widget.rect),
                      circle: widget.circle,
                      showEdges: widget.aspect == null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CropPainter extends CustomPainter {
  final Rect rect;
  final bool circle;
  final bool showEdges;

  _CropPainter({
    required this.rect,
    required this.circle,
    required this.showEdges,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size);
    if (circle) {
      outside.addOval(rect);
    } else {
      outside.addRect(rect);
    }
    canvas.drawPath(outside, Paint()..color = const Color(0xAA000000));

    final line = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    if (circle) {
      canvas.drawOval(rect, line);
    }
    canvas.drawRect(rect, line..color = Colors.white.withValues(alpha: 0.9));

    // Rule of thirds.
    final grid = Paint()
      ..color = Colors.white.withValues(alpha: 0.35)
      ..strokeWidth = 0.8;
    for (var i = 1; i < 3; i++) {
      final x = rect.left + rect.width * i / 3;
      final y = rect.top + rect.height * i / 3;
      canvas.drawLine(Offset(x, rect.top), Offset(x, rect.bottom), grid);
      canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), grid);
    }

    // Corner grips.
    final grip = Paint()
      ..color = Colors.white
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    const len = 18.0;
    void corner(Offset p, double sx, double sy) {
      canvas.drawLine(p, p + Offset(len * sx, 0), grip);
      canvas.drawLine(p, p + Offset(0, len * sy), grip);
    }

    corner(rect.topLeft, 1, 1);
    corner(rect.topRight, -1, 1);
    corner(rect.bottomLeft, 1, -1);
    corner(rect.bottomRight, -1, -1);
    if (showEdges) {
      void mid(Offset a, Offset b) => canvas.drawLine(a, b, grip);
      final c = rect.center;
      mid(Offset(rect.left, c.dy - 10), Offset(rect.left, c.dy + 10));
      mid(Offset(rect.right, c.dy - 10), Offset(rect.right, c.dy + 10));
      mid(Offset(c.dx - 10, rect.top), Offset(c.dx + 10, rect.top));
      mid(Offset(c.dx - 10, rect.bottom), Offset(c.dx + 10, rect.bottom));
    }
  }

  @override
  bool shouldRepaint(_CropPainter old) =>
      old.rect != rect || old.circle != circle || old.showEdges != showEdges;
}
