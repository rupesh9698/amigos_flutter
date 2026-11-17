import 'package:flutter/material.dart';

import '../../config/app_colors.dart';

/// A centred "please wait" card that blocks the screen while something
/// runs (switching account, starting a call, deleting a group). Returns a
/// function that closes it; closing twice is harmless.
VoidCallback showBlockingLoader(
  BuildContext context, {
  required String title,
  String? subtitle,
  IconData icon = Icons.sync_rounded,
}) {
  BuildContext? dialogContext;
  Route<dynamic>? route;
  var closed = false;
  showGeneralDialog<void>(
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (ctx, _, _) {
      dialogContext = ctx;
      route ??= ModalRoute.of(ctx);
      return PopScope(
        canPop: false,
        child: _LoaderCard(title: title, subtitle: subtitle, icon: icon),
      );
    },
    transitionBuilder: (_, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutBack,
        reverseCurve: Curves.easeIn,
      );
      return FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.9, end: 1).animate(curved),
          child: child,
        ),
      );
    },
  );
  return () {
    if (closed) return;
    closed = true;
    final ctx = dialogContext;
    final r = route;
    if (ctx == null || !ctx.mounted || r == null || !r.isActive) return;
    // Removed directly: a screen opened on top of the loader stays.
    Navigator.of(ctx).removeRoute(r);
  };
}

class _LoaderCard extends StatelessWidget {
  final String title;
  final String? subtitle;
  final IconData icon;

  const _LoaderCard({
    required this.title,
    required this.subtitle,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Material(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(28),
            elevation: 12,
            shadowColor: Colors.black54,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 32, 28, 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Spinner ring around a soft icon badge.
                  SizedBox(
                    width: 76,
                    height: 76,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Container(
                          width: 76,
                          height: 76,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppColors.primary.withValues(alpha: 0.12),
                          ),
                        ),
                        const SizedBox(
                          width: 76,
                          height: 76,
                          child: CircularProgressIndicator(
                            strokeWidth: 3.2,
                            strokeCap: StrokeCap.round,
                            color: AppColors.primary,
                          ),
                        ),
                        Icon(icon, size: 30, color: AppColors.primary),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      subtitle!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.35,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
