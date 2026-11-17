import 'package:flutter/material.dart';

import 'app_colors.dart';

/// A look for one chat: its background and the colours of both sides'
/// bubbles.
class ChatTheme {
  final String name;
  final Color wallpaper;
  final List<Color> bubble;

  const ChatTheme(this.name, this.wallpaper, this.bubble);

  /// Darkened for dark mode, like the global wallpapers.
  Color get background => AppColors.dark
      ? Color.lerp(wallpaper, const Color(0xFF000000), 0.84)!
      : wallpaper;

  /// The other person's bubbles: a soft tint of the theme colour.
  Color get received => AppColors.dark
      ? Color.lerp(const Color(0xFF23232F), bubble.first, 0.22)!
      : Color.lerp(const Color(0xFFFFFFFF), bubble.first, 0.16)!;

  LinearGradient get gradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: bubble,
  );

  static const List<ChatTheme> all = [
    ChatTheme('Lavender', Color(0xFFF0EDFA), [
      Color(0xFF7B73FF),
      Color(0xFF5A52E0),
    ]),
    ChatTheme('Ocean', Color(0xFFE6F3FB), [
      Color(0xFF2F9BE8),
      Color(0xFF1C6FD1),
    ]),
    ChatTheme('Forest', Color(0xFFE8F5EC), [
      Color(0xFF2DBE7E),
      Color(0xFF14935A),
    ]),
    ChatTheme('Sunset', Color(0xFFFDF0E6), [
      Color(0xFFFF9A4D),
      Color(0xFFF0603C),
    ]),
    ChatTheme('Rose', Color(0xFFFBEAF1), [
      Color(0xFFFF7AA2),
      Color(0xFFE0457A),
    ]),
    ChatTheme('Grape', Color(0xFFF2EAFB), [
      Color(0xFFA463F2),
      Color(0xFF7B3CD6),
    ]),
    ChatTheme('Night', Color(0xFFE6E8EF), [
      Color(0xFF3B4256),
      Color(0xFF1F2433),
    ]),
    ChatTheme('Gold', Color(0xFFF7F2E3), [
      Color(0xFFE5B53C),
      Color(0xFFC48E14),
    ]),
  ];

  static ChatTheme? of(int? index) =>
      index == null || index < 0 || index >= all.length ? null : all[index];
}
