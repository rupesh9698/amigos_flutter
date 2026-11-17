import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../../config/app_colors.dart';

/// iOS-style call slider.
///
/// One pill-shaped track with the handset in the middle: drag it right to
/// answer, left to decline. Letting go early springs it back, so a call can
/// never be answered or rejected by an accidental tap in a pocket.
class SlideToAnswer extends StatefulWidget {
  final VoidCallback onAnswer;
  final VoidCallback onDecline;
  final bool isVideo;
  final bool enabled;

  const SlideToAnswer({
    super.key,
    required this.onAnswer,
    required this.onDecline,
    this.isVideo = false,
    this.enabled = true,
  });

  @override
  State<SlideToAnswer> createState() => _SlideToAnswerState();
}

class _SlideToAnswerState extends State<SlideToAnswer>
    with TickerProviderStateMixin {
  static const double _height = 76;
  static const double _knob = 64;
  static const double _commitAt = 0.82;

  /// −1 (fully left = decline) … 0 (rest) … +1 (fully right = answer).
  late final AnimationController _position = AnimationController(
    vsync: this,
    lowerBound: -1,
    upperBound: 1,
    value: 0,
  );

  /// Idle "nudge" that hints the knob can be dragged.
  late final AnimationController _hint = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  )..repeat();

  bool _dragging = false;
  bool _committed = false;
  bool _passedThreshold = false;

  @override
  void dispose() {
    _position.dispose();
    _hint.dispose();
    super.dispose();
  }

  void _onDragStart(DragStartDetails _) {
    if (!widget.enabled || _committed) return;
    _position.stop();
    setState(() => _dragging = true);
  }

  void _onDragUpdate(DragUpdateDetails d, double travel) {
    if (!_dragging || _committed) return;
    _position.value = (_position.value + d.delta.dx / travel).clamp(-1.0, 1.0);
    final passed = _position.value.abs() >= _commitAt;
    if (passed != _passedThreshold) {
      _passedThreshold = passed;
      if (passed) HapticFeedback.mediumImpact();
    }
  }

  Future<void> _onDragEnd([DragEndDetails? details]) async {
    if (!_dragging || _committed) return;
    final value = _position.value;
    final velocity = details?.primaryVelocity ?? 0;
    final flung = velocity.abs() > 900 && value.abs() > 0.35;
    final commit =
        value.abs() >= _commitAt || (flung && velocity.sign == value.sign);

    if (commit) {
      setState(() {
        _committed = true;
        _dragging = false;
      });
      final answer = value > 0;
      HapticFeedback.heavyImpact();
      await _position.animateTo(
        answer ? 1 : -1,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
      );
      if (!mounted) return;
      answer ? widget.onAnswer() : widget.onDecline();
      // If the action did not navigate away (e.g. permission denied), reset.
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (mounted) {
        setState(() => _committed = false);
        _passedThreshold = false;
        _position.animateTo(
          0,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutBack,
        );
      }
    } else {
      setState(() => _dragging = false);
      _passedThreshold = false;
      _position.animateTo(
        0,
        duration: const Duration(milliseconds: 320),
        curve: Curves.elasticOut,
      );
    }
  }

  /// A tap is not enough — show which way to go instead.
  Future<void> _onTap() async {
    if (_committed || _dragging) return;
    HapticFeedback.selectionClick();
    await _position.animateTo(
      0.22,
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOut,
    );
    await _position.animateTo(
      -0.22,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeInOut,
    );
    if (mounted && !_dragging) {
      await _position.animateTo(
        0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutBack,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Slide right to answer, slide left to decline'.tr,
      // Screen-reader users get plain actions instead of a drag gesture.
      customSemanticsActions: {
        CustomSemanticsAction(label: 'Answer'.tr): widget.onAnswer,
        CustomSemanticsAction(label: 'Decline'.tr): widget.onDecline,
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final travel = (width - _knob - 12) / 2;

          return AnimatedBuilder(
            animation: Listenable.merge([_position, _hint]),
            builder: (context, _) {
              final v = _position.value;
              final towardAnswer = v.clamp(0.0, 1.0);
              final towardDecline = (-v).clamp(0.0, 1.0);
              final knobColor = Color.lerp(
                Color.lerp(Colors.white, AppColors.callAccept, towardAnswer),
                AppColors.callDecline,
                towardDecline,
              )!;
              final trackColor = Color.lerp(
                Color.lerp(
                  Colors.white.withValues(alpha: 0.12),
                  AppColors.callAccept.withValues(alpha: 0.35),
                  towardAnswer,
                ),
                AppColors.callDecline.withValues(alpha: 0.35),
                towardDecline,
              )!;

              // Idle hint: the chevrons ripple outwards.
              final idle = !_dragging && !_committed && v.abs() < 0.02;
              final wave = idle ? _hint.value : 0.0;

              return SizedBox(
                height: _height,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    // Track
                    Container(
                      height: _height,
                      decoration: BoxDecoration(
                        color: trackColor,
                        borderRadius: BorderRadius.circular(_height / 2),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.18),
                        ),
                      ),
                    ),

                    // Decline side
                    Positioned(
                      left: 18,
                      child: Opacity(
                        opacity: (1 - towardAnswer * 1.6).clamp(0.0, 1.0),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.call_end_rounded,
                              color: AppColors.callDecline,
                              size: 26,
                            ),
                            const SizedBox(width: 6),
                            _Chevrons(
                              pointingLeft: true,
                              phase: wave,
                              color: AppColors.callDecline,
                            ),
                          ],
                        ),
                      ),
                    ),

                    // Answer side
                    Positioned(
                      right: 18,
                      child: Opacity(
                        opacity: (1 - towardDecline * 1.6).clamp(0.0, 1.0),
                        child: Row(
                          children: [
                            _Chevrons(
                              pointingLeft: false,
                              phase: wave,
                              color: AppColors.callAccept,
                            ),
                            const SizedBox(width: 6),
                            Icon(
                              widget.isVideo
                                  ? Icons.videocam_rounded
                                  : Icons.call_rounded,
                              color: AppColors.callAccept,
                              size: 26,
                            ),
                          ],
                        ),
                      ),
                    ),

                    // Knob
                    Transform.translate(
                      offset: Offset(v * travel, 0),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _onTap,
                        onHorizontalDragStart: _onDragStart,
                        onHorizontalDragUpdate: (d) => _onDragUpdate(d, travel),
                        onHorizontalDragEnd: _onDragEnd,
                        onHorizontalDragCancel: _onDragEnd,
                        child: Container(
                          width: _knob,
                          height: _knob,
                          decoration: BoxDecoration(
                            color: knobColor,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.28),
                                blurRadius: 12,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Transform.rotate(
                            // The handset tips over as it nears "decline".
                            angle: towardDecline * 2.35,
                            child: Icon(
                              Icons.call_rounded,
                              size: 30,
                              color: v.abs() < 0.15
                                  ? AppColors.callAccept
                                  : Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _Chevrons extends StatelessWidget {
  final bool pointingLeft;
  final double phase;
  final Color color;

  const _Chevrons({
    required this.pointingLeft,
    required this.phase,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final icon = pointingLeft
        ? Icons.chevron_left_rounded
        : Icons.chevron_right_rounded;
    final children = List.generate(3, (i) {
      // Chevron nearest the knob lights first, the wave travels outwards.
      final order = pointingLeft ? 2 - i : i;
      final t = (phase * 1.6 - order * 0.2).clamp(0.0, 1.0);
      final glow = t < 0.5 ? t * 2 : (1 - t) * 2;
      return SizedBox(
        width: 13,
        child: Icon(
          icon,
          size: 22,
          color: color.withValues(alpha: 0.25 + 0.75 * glow),
        ),
      );
    });
    return Row(mainAxisSize: MainAxisSize.min, children: children);
  }
}
