import 'dart:async';

import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Crash reports (Crashlytics) and anonymous usage counts (Analytics).
///
/// Nothing personal is sent: no names, numbers, message text or user ids,
/// only which screens and features are used and why the app crashed. Both
/// can be turned off in Settings → Privacy.
class Telemetry {
  Telemetry._();

  static const String _key = 'telemetry_enabled';
  static bool enabled = true;

  static final FirebaseAnalytics analytics = FirebaseAnalytics.instance;

  /// Screen views, for MaterialApp.navigatorObservers.
  static final FirebaseAnalyticsObserver observer = FirebaseAnalyticsObserver(
    analytics: analytics,
  );

  static Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled = prefs.getBool(_key) ?? true;
    } catch (_) {}
    await _apply();

    // Every uncaught error, Flutter or not, becomes a crash report.
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      if (enabled && !kDebugMode) {
        FirebaseCrashlytics.instance.recordFlutterFatalError(details);
      }
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      // Debug builds: show it in the log (it was swallowed silently).
      if (kDebugMode) debugPrint('Uncaught error: $error\n$stack');
      if (enabled && !kDebugMode) {
        FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
      }
      return true;
    };
  }

  static Future<void> setEnabled(bool value) async {
    enabled = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key, value);
    } catch (_) {}
    await _apply();
  }

  static Future<void> _apply() async {
    final on = enabled && !kDebugMode;
    try {
      await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(on);
      await analytics.setAnalyticsCollectionEnabled(on);
    } catch (e) {
      debugPrint('telemetry setup failed: $e');
    }
  }

  /// A feature was used. [params] must never hold personal data.
  static void event(String name, [Map<String, Object>? params]) {
    if (!enabled) return;
    unawaited(
      analytics.logEvent(name: name, parameters: params).catchError((_) {}),
    );
  }
}
