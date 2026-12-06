import '../../config/system_bars.dart';
import 'package:amigos/l10n/l10n.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Animated launch screen: the logo springs in over a soft glow, the name
/// rises underneath, and three dots show the app is getting ready.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  /// Long enough for the intro to play once; the app shows the splash for at
  /// least this long even when everything is ready sooner.
  static const Duration minimum = Duration(milliseconds: 1500);

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  late final AnimationController _intro = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  )..forward();

  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  )..repeat();

  late final Animation<double> _logoScale = CurvedAnimation(
    parent: _intro,
    curve: const Interval(0, 0.6, curve: Curves.elasticOut),
  );
  late final Animation<double> _logoFade = CurvedAnimation(
    parent: _intro,
    curve: const Interval(0, 0.3, curve: Curves.easeOut),
  );
  late final Animation<double> _text = CurvedAnimation(
    parent: _intro,
    curve: const Interval(0.45, 0.9, curve: Curves.easeOutCubic),
  );

  @override
  void dispose() {
    _intro.dispose();
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemBars.light,
      child: Scaffold(
        body: Container(
          width: double.infinity,
          decoration: const BoxDecoration(
            // Same deep blue as the app icon, so the launcher icon appears to
            // open straight into the app.
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF3A33C0), Color(0xFF14123F), Color(0xFF07081A)],
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // Logo over a breathing glow
              SizedBox(
                width: 220,
                height: 220,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    RepaintBoundary(
                      child: AnimatedBuilder(
                        animation: _loop,
                        builder: (context, _) {
                          final pulse =
                              0.5 + 0.5 * math.sin(_loop.value * 2 * math.pi);
                          return Container(
                            width: 150 + 50 * pulse,
                            height: 150 + 50 * pulse,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: RadialGradient(
                                colors: [
                                  const Color(
                                    0xFF7B73FF,
                                  ).withValues(alpha: 0.35 - 0.15 * pulse),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    FadeTransition(
                      opacity: _logoFade,
                      child: ScaleTransition(
                        scale: Tween<double>(
                          begin: 0.4,
                          end: 1,
                        ).animate(_logoScale),
                        child: Image.asset(
                          'assets/icon/logo.png',
                          width: 150,
                          height: 150,
                          cacheWidth: 450,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 8),

              // Name + tagline rise in
              FadeTransition(
                opacity: _text,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.5),
                    end: Offset.zero,
                  ).animate(_text),
                  child: Column(
                    children: [
                      Text(
                        'Amigos',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 38,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5,
                        ),
                      ),
                      SizedBox(height: 6),
                      Text(
                        'Chat, call and share with your friends'.tr,
                        style: TextStyle(color: Colors.white70, fontSize: 14.5),
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 44),

              // Three dots, one after another
              FadeTransition(
                opacity: _text,
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _loop,
                    builder: (context, _) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: List.generate(3, (i) {
                        final t = (_loop.value * 2 - i * 0.18) % 1.0;
                        final lift = t < 0.5 ? math.sin(t * 2 * math.pi) : 0.0;
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Transform.translate(
                            offset: Offset(0, -6 * lift.clamp(0.0, 1.0)),
                            child: Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(
                                  alpha: 0.45 + 0.55 * lift.clamp(0.0, 1.0),
                                ),
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                        );
                      }),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
