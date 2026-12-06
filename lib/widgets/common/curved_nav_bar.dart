import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';

class CurvedNavItem {
  final IconData icon;
  final IconData selectedIcon;
  final String label;

  /// Unread count shown as a small badge (optional).
  final ValueListenable<int>? badge;

  const CurvedNavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    this.badge,
  });
}

/// Bottom navigation with a notch: the bar's top edge dips into a semicircle
/// under the selected tab, cradling a raised circle that holds the tab's
/// icon, with a small dot below it. The other tabs show icon and label.
///
/// The notch follows [position] (a fractional tab index), so it glides while
/// the user swipes between pages and when a tab is tapped. Everything above
/// the bar is transparent: the page scrolls on underneath (use
/// `Scaffold(extendBody: true)`).
class CurvedNavBar extends StatelessWidget {
  final List<CurvedNavItem> items;
  final ValueListenable<double> position;
  final ValueChanged<int> onTap;

  const CurvedNavBar({
    super.key,
    required this.items,
    required this.position,
    required this.onTap,
  });

  /// Space above the bar for the part of the circle that sticks out.
  static const double _above = 36;

  /// Height of the bar itself (icons and labels).
  static const double _bar = 64;

  static const double _circle = 56;

  /// The circle's centre sits this far above the bar's top edge.
  static const double _lift = 4;

  /// Total height, without the system navigation inset.
  static const double height = _above + _bar;

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.paddingOf(context).bottom;
    return SizedBox(
      height: height + inset,
      child: LayoutBuilder(
        builder: (context, box) {
          final itemWidth = box.maxWidth / items.length;
          return ValueListenableBuilder<double>(
            valueListenable: position,
            builder: (context, pos, _) {
              final centerX = (pos + 0.5) * itemWidth;
              final nearest = pos.round().clamp(0, items.length - 1);
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _NotchPainter(
                          centerX: centerX,
                          top: _above,
                          notchRadius: _circle / 2 + 8,
                          color: AppColors.surface,
                          dark: AppColors.dark,
                        ),
                      ),
                    ),
                  ),
                  // Icons and labels of the tabs.
                  Positioned(
                    left: 0,
                    right: 0,
                    top: _above,
                    height: _bar,
                    child: Row(
                      children: [
                        for (var i = 0; i < items.length; i++)
                          Expanded(
                            child: _Item(
                              item: items[i],
                              // 1 when this tab is the selected one.
                              selection: (1 - (i - pos).abs()).clamp(0.0, 1.0),
                              onTap: () => onTap(i),
                            ),
                          ),
                      ],
                    ),
                  ),
                  // The raised circle in the notch.
                  Positioned(
                    left: centerX - _circle / 2,
                    top: _above - _lift - _circle / 2,
                    width: _circle,
                    height: _circle,
                    child: GestureDetector(
                      onTap: () => onTap(nearest),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: AppColors.surface,
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: AppColors.dark ? 0.55 : 0.18,
                              ),
                              blurRadius: 12,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        // A thin 1 dp ring of the bar's colour around the
                        // brand circle (it was 7 dp).
                        child: Padding(
                          padding: const EdgeInsets.all(1),
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: AppColors.brandGradient,
                            ),
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 180),
                              transitionBuilder: (child, animation) =>
                                  ScaleTransition(
                                    scale: animation,
                                    child: FadeTransition(
                                      opacity: animation,
                                      child: child,
                                    ),
                                  ),
                              child: _Badge(
                                key: ValueKey(nearest),
                                count: items[nearest].badge,
                                child: Icon(
                                  items[nearest].selectedIcon,
                                  color: Colors.white,
                                  size: 24,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _Item extends StatelessWidget {
  final CurvedNavItem item;
  final double selection;
  final VoidCallback onTap;

  const _Item({
    required this.item,
    required this.selection,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final rest = (1 - selection * 1.6).clamp(0.0, 1.0);
    return Semantics(
      button: true,
      selected: selection > 0.5,
      label: item.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Stack(
          alignment: Alignment.topCenter,
          children: [
            // Icon and label fade out as the notch arrives…
            Positioned(
              top: 10,
              child: Opacity(
                opacity: rest,
                child: _Badge(
                  count: item.badge,
                  child: Icon(
                    item.icon,
                    color: AppColors.textSecondary,
                    size: 25,
                  ),
                ),
              ),
            ),
            Positioned(
              top: 38,
              left: 2,
              right: 2,
              child: Opacity(
                opacity: rest,
                child: ExcludeSemantics(
                  child: Text(
                    item.label,
                    maxLines: 1,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
            // …and a dot appears under the notch instead.
            Positioned(
              top: 44,
              child: Opacity(
                opacity: selection,
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(
                    color: AppColors.primary,
                    shape: BoxShape.circle,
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

class _Badge extends StatelessWidget {
  final ValueListenable<int>? count;
  final Widget child;
  const _Badge({super.key, required this.count, required this.child});

  @override
  Widget build(BuildContext context) {
    final source = count;
    if (source == null) return Center(child: child);
    return Center(
      child: ValueListenableBuilder<int>(
        valueListenable: source,
        builder: (_, value, _) => Badge(
          isLabelVisible: value > 0,
          backgroundColor: AppColors.accent,
          label: Text(value > 99 ? '99+' : '$value'),
          child: child,
        ),
      ),
    );
  }
}

/// The bar: a flat top edge that dips into a smooth semicircular notch
/// around [centerX]. Nothing is painted above the bar.
class _NotchPainter extends CustomPainter {
  final double centerX;
  final double top;
  final double notchRadius;
  final Color color;
  final bool dark;

  _NotchPainter({
    required this.centerX,
    required this.top,
    required this.notchRadius,
    required this.color,
    required this.dark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cx = centerX;
    final r = notchRadius;
    const shoulder = 14.0; // how wide the rounded lip into the notch is
    const lip = 9.0; // how far the lip drops before the circle part starts

    final path = Path()
      ..moveTo(0, top)
      ..lineTo(cx - r - shoulder, top)
      // Rounded lip down into the notch…
      ..quadraticBezierTo(cx - r, top, cx - r + 2, top + lip)
      // …the semicircle under the selected tab…
      ..arcToPoint(
        Offset(cx + r - 2, top + lip),
        radius: Radius.circular(r),
        clockwise: false,
      )
      // …and back up.
      ..quadraticBezierTo(cx + r, top, cx + r + shoulder, top)
      ..lineTo(size.width, top)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    canvas.drawShadow(
      path,
      Colors.black.withValues(alpha: dark ? 0.7 : 0.3),
      5,
      false,
    );
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_NotchPainter old) =>
      old.centerX != centerX || old.color != color || old.dark != dark;
}
