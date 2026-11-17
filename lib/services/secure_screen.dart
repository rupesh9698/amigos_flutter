import 'dart:io';

import 'package:flutter/services.dart';

/// Screenshot and screen-recording protection (Android). Nested requests
/// are counted, so leaving one protected screen does not unprotect another.
/// iOS cannot block screenshots; there the app is told when one is taken.
class SecureScreen {
  SecureScreen._();

  static const MethodChannel _channel = MethodChannel('amigos/pip');
  static int _depth = 0;

  static Future<void> enable() async {
    _depth++;
    if (_depth == 1) await _set(true);
  }

  static Future<void> disable() async {
    if (_depth == 0) return;
    _depth--;
    if (_depth == 0) await _set(false);
  }

  static Future<void> _set(bool on) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('setSecure', on);
    } catch (_) {}
  }
}
