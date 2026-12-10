import 'dart:async';

import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/app_colors.dart';
import '../../config/system_bars.dart';
import '../../screens/call/active_call_screen.dart';
import '../../services/call_session.dart';

/// Wraps the whole app: keeps the call in progress alive above every page,
/// full screen or (a minimized video call) as a small window.
class CallHost extends StatefulWidget {
  final Widget child;
  const CallHost({super.key, required this.child});

  @override
  State<CallHost> createState() => _CallHostState();
}

class _CallHostState extends State<CallHost> {
  StreamSubscription<User?>? _authSub;

  @override
  void initState() {
    super.initState();
    _authSub = FirebaseAuth.instance.authStateChanges().listen((user) {
      if (user == null) CallSession.instance.close();
    });
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = CallSession.instance;
    return ListenableBuilder(
      listenable: session,
      child: widget.child,
      builder: (context, child) {
        final screen = session.screen;
        return Stack(
          fit: StackFit.expand,
          children: [
            child!,
            if (screen != null)
              Offstage(
                key: ObjectKey(screen),
                offstage: !session.showing,
                child: TickerMode(
                  enabled: session.showing,
                  child: ExcludeFocus(
                    excluding: !session.showing,
                    child: _CallNavigator(
                      navigatorKey: session.navigatorKey,
                      screen: screen,
                    ),
                  ),
                ),
              ),
            if (session.minimized &&
                (ActiveCallScreenState.activeInstance?.isVideo ?? false))
              const Positioned.fill(child: _CallWindow()),
          ],
        );
      },
    );
  }
}

/// The call screen in a navigator of its own, for its dialogs and sheets.
class _CallNavigator extends StatelessWidget {
  final GlobalKey<NavigatorState> navigatorKey;
  final ActiveCallScreen screen;
  const _CallNavigator({required this.navigatorKey, required this.screen});

  @override
  Widget build(BuildContext context) {
    // Back is handled on the app's own navigator (see CallSession).
    return NotificationListener<NavigationNotification>(
      onNotification: (_) => true,
      child: HeroControllerScope.none(
        child: Navigator(
          key: navigatorKey,
          onGenerateRoute: (settings) => PageRouteBuilder<void>(
            settings: settings,
            transitionDuration: Duration.zero,
            pageBuilder: (_, _, _) => screen,
          ),
        ),
      ),
    );
  }
}

/// A video call while the app is being used: the other person's picture in
/// a small window that can be dragged, and made bigger or smaller with two
/// fingers or its corner; tap it for full screen.
class _CallWindow extends StatefulWidget {
  const _CallWindow();

  @override
  State<_CallWindow> createState() => _CallWindowState();
}

class _CallWindowState extends State<_CallWindow> {
  static const double _margin = 12;
  static const double _minWidth = 100;

  /// As the phone's own picture-in-picture window.
  static const double _ratio = 9 / 16;

  /// How wide the user made it, kept for the next time it shows.
  static double _width = 120;

  /// Where it was dragged to (null: top right, below the header).
  Offset? _at;

  /// A finger is on it: it follows at once instead of gliding.
  bool _held = false;

  /// What it was when the pinch or the corner drag began.
  Rect _from = Rect.zero;

  @override
  Widget build(BuildContext context) {
    // The call's pictures change while it is small, too.
    return ListenableBuilder(
      listenable: CallSession.instance,
      builder: (context, _) => _buildWindow(context),
    );
  }

  Widget _buildWindow(BuildContext context) {
    final call = ActiveCallScreenState.activeInstance;
    if (call == null) return const SizedBox.shrink();
    final screen = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;

    const minX = _margin;
    final minY = padding.top + _margin;
    final bottom = keyboard > padding.bottom ? keyboard : padding.bottom;
    final roomX = screen.width - _margin * 2;
    final roomY = screen.height - minY - bottom - _margin;

    /// The size it may have: part of the app always stays in reach. (Tiny
    /// rooms: the whole app is shrinking into picture-in-picture.)
    Size fit(double width) {
      var most = roomX * 0.8;
      if (roomY * _ratio < most) most = roomY * _ratio;
      if (most < 1) most = 1;
      final least = _minWidth < most ? _minWidth : most;
      final w = width.clamp(least, most).toDouble();
      return Size(w, w / _ratio);
    }

    Offset keep(Offset o, Size size) {
      var maxX = screen.width - size.width - _margin;
      if (maxX < minX) maxX = minX;
      var maxY = screen.height - size.height - bottom - _margin;
      if (maxY < minY) maxY = minY;
      return Offset(o.dx.clamp(minX, maxX), o.dy.clamp(minY, maxY));
    }

    final size = fit(_width);
    final position = keep(_at ?? Offset(screen.width, padding.top + 132), size);
    final rect = position & size;
    final onRight = rect.center.dx >= screen.width / 2;

    void hold() => setState(() {
      _held = true;
      _from = rect;
      _at = position;
    });

    // To the nearest side, at the height it was left.
    void release() => setState(() {
      _held = false;
      _at = Offset(onRight ? screen.width : minX, position.dy);
    });

    return Stack(
      children: [
        AnimatedPositioned(
          duration: _held ? Duration.zero : const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          left: position.dx,
          top: position.dy,
          width: size.width,
          height: size.height,
          child: Semantics(
            button: true,
            label: 'Full screen'.tr,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: CallSession.instance.expand,
              onScaleStart: (_) => hold(),
              // From the state, not from this build: several moves can
              // come between two frames.
              onScaleUpdate: (d) => setState(() {
                final now = fit(_width);
                final next = d.pointerCount > 1
                    ? fit(_from.width * d.scale)
                    : now;
                _width = next.width;
                final center =
                    (_at ?? position) +
                    d.focalPointDelta +
                    Offset(now.width, now.height) / 2;
                _at = keep(center - Offset(next.width, next.height) / 2, next);
              }),
              onScaleEnd: (_) => release(),
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white24),
                  boxShadow: const [
                    BoxShadow(color: Colors.black45, blurRadius: 14),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: Material(
                  type: MaterialType.transparency,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      call.buildSmallPicture(
                        corner: onRight
                            ? Alignment.bottomRight
                            : Alignment.bottomLeft,
                      ),
                      const Positioned(
                        top: 6,
                        right: 6,
                        child: CircleAvatar(
                          radius: 14,
                          backgroundColor: Color(0x8C000000),
                          child: Icon(
                            Icons.open_in_full_rounded,
                            color: Colors.white,
                            size: 15,
                          ),
                        ),
                      ),
                      // Drag the corner towards the middle of the screen to
                      // make it bigger.
                      Positioned(
                        bottom: 0,
                        left: onRight ? 0 : null,
                        right: onRight ? null : 0,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          dragStartBehavior: DragStartBehavior.down,
                          onPanStart: (_) => hold(),
                          onPanUpdate: (d) => setState(() {
                            final dx = onRight ? -d.delta.dx : d.delta.dx;
                            // Whichever way the finger goes the most.
                            final dy = d.delta.dy * _ratio;
                            final by = dx.abs() > dy.abs() ? dx : dy;
                            final next = fit(fit(_width).width + by);
                            _width = next.width;
                            // The edge at the side of the screen stays.
                            _at = keep(
                              Offset(
                                onRight ? _from.right - next.width : _from.left,
                                _from.top,
                              ),
                              next,
                            );
                          }),
                          onPanEnd: (_) => release(),
                          onPanCancel: release,
                          child: SizedBox.square(
                            dimension: 38,
                            child: Align(
                              alignment: onRight
                                  ? Alignment.bottomLeft
                                  : Alignment.bottomRight,
                              child: Padding(
                                padding: const EdgeInsets.all(8),
                                child: CustomPaint(
                                  size: const Size.square(14),
                                  painter: _GripPainter(left: onRight),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The curved mark in the corner that resizes the window.
class _GripPainter extends CustomPainter {
  final bool left;
  const _GripPainter({required this.left});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final path = Path()
      ..moveTo(left ? 0 : w, 0)
      ..quadraticBezierTo(left ? 0 : w, h, left ? w : 0, h);
    for (final (color, width) in const [
      (Color(0x80000000), 5.0),
      (Colors.white, 2.5),
    ]) {
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = width,
      );
    }
  }

  @override
  bool shouldRepaint(_GripPainter old) => old.left != left;
}

/// Puts the call bar above a screen while a call is minimized.
class CallBarFrame extends StatelessWidget {
  final Widget child;
  const CallBarFrame({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    // A chat in the tablet's right pane: the main screen has the bar.
    if (context.findAncestorWidgetOfExactType<CallBarFrame>() != null) {
      return child;
    }
    final session = CallSession.instance;
    return ListenableBuilder(
      listenable: session,
      child: child,
      builder: (context, child) {
        final call = ActiveCallScreenState.activeInstance;
        final show = session.minimized && call != null;
        return Column(
          children: [
            show ? CallBar(call: call) : const SizedBox.shrink(),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                // The bar already keeps clear of the status bar.
                removeTop: show,
                child: child!,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The call going on: mute, who it is with and for how long, hang up. Tap
/// it to open the call.
class CallBar extends StatelessWidget {
  final ActiveCallScreenState call;
  const CallBar({super.key, required this.call});

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final status = call.statusLabel;
    final dark = AppColors.dark;
    // The call's own green is too pale to read on white.
    final green = dark ? AppColors.callAccept : const Color(0xFF15803D);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dark ? SystemBars.light : SystemBars.dark,
      child: Material(
        color: dark ? AppColors.callBackgroundBottom : AppColors.surface,
        shape: dark
            ? null
            : Border(bottom: BorderSide(color: AppColors.divider)),
        child: InkWell(
          onTap: CallSession.instance.expand,
          child: Padding(
            padding: EdgeInsets.fromLTRB(12, top + 6, 12, 8),
            child: Row(
              children: [
                _RoundButton(
                  icon: call.isMuted
                      ? Icons.mic_off_rounded
                      : Icons.mic_rounded,
                  label: call.isMuted ? 'Unmute'.tr : 'Mute'.tr,
                  // Turned around while muted, so that it stands out.
                  color: call.isMuted
                      ? (dark ? Colors.white : AppColors.ink)
                      : (dark
                            ? const Color(0xFF23262F)
                            : AppColors.surfaceTint),
                  iconColor: call.isMuted == dark
                      ? AppColors.ink
                      : Colors.white,
                  onTap: () => unawaited(call.toggleMute()),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          call.isVideo
                              ? Icons.videocam_rounded
                              : Icons.call_rounded,
                          color: green,
                          size: 21,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            call.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: green,
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Text(
                          ' - $status',
                          maxLines: 1,
                          style: TextStyle(
                            color: green,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            // The seconds do not push the name about.
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                _RoundButton(
                  icon: Icons.call_end_rounded,
                  label: 'End call'.tr,
                  color: AppColors.callDecline,
                  iconColor: Colors.white,
                  onTap: () => unawaited(call.handleEnd()),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final Color iconColor;
  final VoidCallback onTap;

  const _RoundButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.iconColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: color,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox.square(
            dimension: 44,
            child: Icon(icon, color: iconColor, size: 22),
          ),
        ),
      ),
    );
  }
}
