import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/app_colors.dart';
import '../../services/app_settings.dart';
import '../../widgets/common/animations.dart';

class _Page {
  final IconData icon;
  final Color color;
  final String title;
  final String body;
  const _Page(this.icon, this.color, this.title, this.body);
}

/// Shown once, the first time the app is opened.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  static final List<_Page> _pages = [
    _Page(
      Icons.forum_rounded,
      AppColors.primary,
      'Welcome to Amigos'.tr,
      'One place to chat, call and share moments with the people who '
      'matter to you.',
    ),
    _Page(
      Icons.lock_rounded,
      AppColors.success,
      'Private by design'.tr,
      'Messages, photos and calls are end-to-end encrypted. Only you and '
      'the people you talk to can read them. Not even we can.',
    ),
    _Page(
      Icons.videocam_rounded,
      AppColors.accent,
      'Voice and video calls'.tr,
      'Call a friend or a whole group, with clear audio that keeps going '
      'even when the network is weak.',
    ),
    _Page(
      Icons.smartphone_rounded,
      AppColors.warning,
      'Your chats stay with you'.tr,
      'Your history lives on your phone, not on our servers. Back it up to '
      'your own Google Drive whenever you like.',
    ),
  ];

  final PageController _controller = PageController();
  int _index = 0;

  bool get _last => _index == _pages.length - 1;

  void _finish() {
    HapticFeedback.lightImpact();
    AppSettings.instance.completeOnboarding();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: AnimatedOpacity(
                opacity: _last ? 0 : 1,
                duration: const Duration(milliseconds: 200),
                child: TextButton(
                  onPressed: _last ? null : _finish,
                  child: Text('Skip'.tr),
                ),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _controller,
                itemCount: _pages.length,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (context, i) {
                  final page = _pages[i];
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 34),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        // Icon with soft rings; re-plays when the page shows
                        FadeSlideIn(
                          key: ValueKey('icon_$i$_index'),
                          from: const Offset(0, 0.08),
                          child: PulseRings(
                            size: 230,
                            color: page.color,
                            child: Container(
                              width: 118,
                              height: 118,
                              decoration: BoxDecoration(
                                color: page.color,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: page.color.withValues(alpha: 0.35),
                                    blurRadius: 26,
                                    offset: const Offset(0, 10),
                                  ),
                                ],
                              ),
                              child: i == 0
                                  ? ClipOval(
                                      child: Image.asset(
                                        'assets/icon/app_logo.png',
                                        fit: BoxFit.cover,
                                        cacheWidth: 360,
                                      ),
                                    )
                                  : Icon(
                                      page.icon,
                                      color: Colors.white,
                                      size: 54,
                                    ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 30),
                        Text(
                          page.title,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.w800,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          page.body,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 15.5,
                            height: 1.5,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),

            // Page dots
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < _pages.length; i++)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOut,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    width: i == _index ? 26 : 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: i == _index
                          ? AppColors.primary
                          : AppColors.divider,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
              ],
            ),

            Padding(
              padding: const EdgeInsets.fromLTRB(24, 26, 24, 22),
              child: ElevatedButton(
                onPressed: _last
                    ? _finish
                    : () => _controller.nextPage(
                        duration: const Duration(milliseconds: 320),
                        curve: Curves.easeOutCubic,
                      ),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: Text(
                    _last ? 'Get started'.tr : 'Next'.tr,
                    key: ValueKey(_last),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
