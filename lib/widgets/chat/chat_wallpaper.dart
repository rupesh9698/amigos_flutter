import 'dart:io';

import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/app_settings.dart';

/// A chat background: one of the solid colours or a photo from the phone,
/// placed (moved / zoomed) the way the user set it in the preview.
class ChatWallpaper {
  /// Index into [AppSettings.wallpapers], for a solid colour.
  final int? color;

  /// A photo kept in the app's own files.
  final String? path;

  /// Zoom over "fill the screen" (1 = just fills it).
  final double scale;

  /// Shift of the photo, as a fraction of the screen's width / height.
  final double dx;
  final double dy;

  const ChatWallpaper.color(int this.color)
    : path = null,
      scale = 1,
      dx = 0,
      dy = 0;

  const ChatWallpaper.photo(
    String this.path, {
    this.scale = 1,
    this.dx = 0,
    this.dy = 0,
  }) : color = null;

  bool get isPhoto => path != null;

  Map<String, dynamic> toJson() =>
      isPhoto ? {'p': path, 's': scale, 'x': dx, 'y': dy} : {'c': color};

  static ChatWallpaper? fromJson(Object? json) {
    if (json is! Map) return null;
    final c = json['c'];
    if (c is int) {
      return ChatWallpaper.color(c.clamp(0, AppSettings.wallpapers.length - 1));
    }
    final p = json['p'];
    if (p is String && p.isNotEmpty) {
      double n(Object? v, double f) => v is num ? v.toDouble() : f;
      return ChatWallpaper.photo(
        p,
        scale: n(json['s'], 1),
        dx: n(json['x'], 0),
        dy: n(json['y'], 0),
      );
    }
    return null;
  }
}

/// Draws a [ChatWallpaper] over the whole screen. The photo is laid out for
/// the full screen size, so opening the keyboard never squashes it.
class WallpaperBackground extends StatelessWidget {
  final ChatWallpaper? wallpaper;

  /// Shown when there is no wallpaper (or the photo is gone).
  final Color fallback;

  const WallpaperBackground({
    super.key,
    required this.wallpaper,
    required this.fallback,
  });

  @override
  Widget build(BuildContext context) {
    final wp = wallpaper;
    if (wp == null) return ColoredBox(color: fallback);
    if (!wp.isPhoto) {
      return ColoredBox(color: AppSettings.wallpaperColor(wp.color!));
    }
    final file = File(wp.path!);
    final screen = MediaQuery.sizeOf(context);
    return ColoredBox(
      color: fallback,
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: screen.width,
          maxWidth: screen.width,
          minHeight: screen.height,
          maxHeight: screen.height,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Transform(
                transform: Matrix4.identity()
                  ..translateByDouble(
                    wp.dx * screen.width,
                    wp.dy * screen.height,
                    0,
                    1,
                  )
                  ..scaleByDouble(wp.scale, wp.scale, 1, 1),
                child: Image.file(
                  file,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => ColoredBox(color: fallback),
                ),
              ),
              // Dark mode: dim the photo so bubbles and text stay readable.
              if (AppColors.dark) const ColoredBox(color: Color(0x66000000)),
            ],
          ),
        ),
      ),
    );
  }
}
