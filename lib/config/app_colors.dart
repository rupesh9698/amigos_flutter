import 'package:flutter/material.dart';

class AppColors {
  /// True while the app is showing its dark theme. Set by the app root; the
  /// colours below that depend on it are getters, so they follow it.
  static bool dark = false;

  // Brand
  static const Color primary = Color(0xFF6C63FF);
  static const Color primaryDark = Color(0xFF4B44CC);
  static const Color primaryLight = Color(0xFF9D97FF);
  static const Color secondary = Color(0xFF03DAC6);
  static const Color accent = Color(0xFFFF7AA2);

  // Surfaces
  static Color get background =>
      dark ? const Color(0xFF12111C) : const Color(0xFFF6F5FB);
  static Color get surface =>
      dark ? const Color(0xFF1D1C2B) : const Color(0xFFFFFFFF);
  static Color get surfaceTint =>
      dark ? const Color(0xFF2A2840) : const Color(0xFFF1EFFF);
  static Color get chatBackground =>
      dark ? const Color(0xFF0E0D17) : const Color(0xFFF0EDFA);

  /// Top bars blend into the page (modern, calmer); the brand colour is
  /// kept for accents, buttons and the selection bar.
  static Color get appBar => background;

  /// Text and icons on top bars.
  static Color get onAppBar => textPrimary;

  /// Snack bars and other "inverse" surfaces.
  static Color get inverseSurface =>
      dark ? const Color(0xFF3A3852) : const Color(0xFF1B1B2F);

  // Feedback
  static const Color error = Color(0xFFD93654);
  static const Color success = Color(0xFF22B573);
  static const Color warning = Color(0xFFF5A524);

  // Text
  static Color get textPrimary =>
      dark ? const Color(0xFFEDECF7) : const Color(0xFF1B1B2F);
  static Color get textSecondary =>
      dark ? const Color(0xFFA3A2B8) : const Color(0xFF6E6E85);
  static Color get divider =>
      dark ? const Color(0xFF34324A) : const Color(0xFFE2E0EE);

  // Presence
  static const Color online = Color(0xFF22B573);
  static Color get offline =>
      dark ? const Color(0xFF5E5D70) : const Color(0xFFB4B3C2);

  // Chat
  static const Color chatBubbleSent = Color(0xFF6C63FF);
  static Color get chatBubbleReceived =>
      dark ? const Color(0xFF262437) : const Color(0xFFFFFFFF);
  static const Color readTick = Color(0xFF7FE3FF);

  // Calls
  static const Color callBackgroundTop = Color(0xFF1B1840);
  static const Color callBackgroundBottom = Color(0xFF0D0C1F);
  static const Color callAccept = Color(0xFF22C55E);
  static const Color callDecline = Color(0xFFEF4444);

  static const LinearGradient brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF7B73FF), Color(0xFF5A52E0)],
  );

  static const LinearGradient callGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [callBackgroundTop, callBackgroundBottom],
  );
}
