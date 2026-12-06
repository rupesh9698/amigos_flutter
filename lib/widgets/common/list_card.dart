import 'package:flutter/material.dart';

import '../../config/app_colors.dart';

/// One row of a list, drawn like a row of the Chats list: a rounded card on
/// the page background, with the tap ripple kept inside it. Wrap a
/// [ListTile] (or any row) in it so every list in the app looks the same.
class ListCard extends StatelessWidget {
  final Widget child;
  final bool selected;

  const ListCard({super.key, required this.child, this.selected = false});

  static const double radius = 18;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: selected ? AppColors.surfaceTint : AppColors.surface,
        borderRadius: BorderRadius.circular(radius),
        // A hairline edge and a faint lift: cards read as cards on the
        // soft page colour without heavy shadows.
        border: Border.all(
          color: selected
              ? AppColors.primary
              : (AppColors.dark
                    ? Colors.white.withValues(alpha: 0.04)
                    : const Color(0xFFE9E9F1)),
          width: selected ? 1.2 : 1,
        ),
        boxShadow: AppColors.dark || selected
            ? null
            : const [
                BoxShadow(
                  color: Color(0x0A14161E),
                  blurRadius: 10,
                  offset: Offset(0, 3),
                ),
              ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Material(type: MaterialType.transparency, child: child),
      ),
    );
  }
}
