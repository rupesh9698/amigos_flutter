import 'package:flutter/material.dart';

class AppColors {
  /// True while the app is showing its dark theme. Set by the app root; the
  /// colours below that depend on it are getters, so they follow it.
  static bool dark = false;

  // ── The three colours of the app ──────────────────────────────────────
  // Everything below is made from these (plus red / green, kept only where
  // they carry meaning: errors, decline / accept, online).

  /// Ink: a deep blue-black for text, dark surfaces and calls.
  static const Color ink = Color(0xFF14161E);

  /// Indigo: the one accent (buttons, selection, sent bubbles).
  static const Color primary = Color(0xFF5B5BD6);

  /// Mist: a soft, cool off-white for light backgrounds.
  static const Color mist = Color(0xFFF4F4F8);

  // Tones of the accent.
  static const Color primaryDark = Color(0xFF4545B8);
  static const Color primaryLight = Color(0xFF8B8BEA);
  static const Color secondary = primary;
  static const Color accent = primaryLight;

  // Surfaces
  static Color get background => dark ? ink : mist;
  static Color get surface =>
      dark ? const Color(0xFF1D2029) : const Color(0xFFFFFFFF);
  static Color get surfaceTint =>
      dark ? const Color(0xFF272A36) : const Color(0xFFEDEDF6);
  static Color get chatBackground =>
      dark ? const Color(0xFF0F1117) : const Color(0xFFEEEEF4);

  /// Top bars blend into the page (modern, calmer); the brand colour is
  /// kept for accents, buttons and the selection bar.
  static Color get appBar => background;

  /// Text and icons on top bars.
  static Color get onAppBar => textPrimary;

  /// Snack bars and other "inverse" surfaces.
  static Color get inverseSurface => dark ? const Color(0xFF363A48) : ink;

  // Feedback
  static const Color error = Color(0xFFD93654);
  static const Color success = Color(0xFF22B573);
  static const Color warning = Color(0xFFF5A524);

  // Text
  static Color get textPrimary => dark ? const Color(0xFFECEDF3) : ink;
  static Color get textSecondary =>
      dark ? const Color(0xFF9A9DAD) : const Color(0xFF6B6E7E);
  static Color get divider =>
      dark ? const Color(0xFF2E3140) : const Color(0xFFE3E4EC);

  // Presence
  static const Color online = Color(0xFF22B573);
  static Color get offline =>
      dark ? const Color(0xFF5C5F6E) : const Color(0xFFB3B5C2);

  // Chat
  static const Color chatBubbleSent = primary;
  static Color get chatBubbleReceived =>
      dark ? const Color(0xFF232632) : const Color(0xFFFFFFFF);
  static const Color readTick = Color(0xFFBFD4FF);

  // Calls
  static const Color callBackgroundTop = Color(0xFF1E2130);
  static const Color callBackgroundBottom = Color(0xFF0B0C11);

  /// Sheets and panels shown over a call.
  static const Color callPanel = Color(0xFF1D2029);
  static const Color callAccept = Color(0xFF22C55E);
  static const Color callDecline = Color(0xFFEF4444);

  static const LinearGradient brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF6767DE), primaryDark],
  );

  static const LinearGradient callGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [callBackgroundTop, callBackgroundBottom],
  );
}
