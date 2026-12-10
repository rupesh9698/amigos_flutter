import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class PipService {
  static const _channel = MethodChannel('amigos/pip');
  static final _notifications = FlutterLocalNotificationsPlugin();

  static Future<void> enterPipMode() async {
    try {
      await _channel.invokeMethod('enterPipMode');
    } catch (_) {}
  }

  /// A call started / ended. Picture-in-picture (going home shrinks the
  /// call into a small window) is only used for video calls: a voice call
  /// just keeps running behind its notification.
  static Future<void> setCallActive(bool active, {bool video = false}) async {
    try {
      await _channel.invokeMethod('setCallActive', {
        'active': active,
        'pip': active && video,
      });
    } catch (_) {}
  }

  /// The ongoing-call notification (voice and video): Mute / Unmute, where
  /// the sound goes (tap for the next output) and End. Text only, no icons.
  static Future<void> showCallNotification({
    required String callerName,
    bool isVideo = false,
    bool isMuted = false,
    String output = 'Speaker',
    // A group voice room says so (and "Leave" rather than "End call").
    bool isRoom = false,
  }) async {
    await _notifications.show(
      id: 99999,
      title: callerName,
      body: isRoom ? 'Voice room' : (isVideo ? 'Video call' : 'Voice call'),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          // Not "low": that files the call under Silent notifications.
          'amigos_ongoing_call',
          'Ongoing calls',
          channelDescription: 'The call you are on: mute, sound output, end',
          importance: Importance.defaultImportance,
          priority: Priority.high,
          ongoing: true,
          autoCancel: false,
          onlyAlertOnce: true,
          silent: true,
          playSound: false,
          enableVibration: false,
          icon: 'ic_notification',
          category: AndroidNotificationCategory.call,
          actions: [
            AndroidNotificationAction(
              'mute_call',
              isMuted ? 'Unmute' : 'Mute',
              showsUserInterface: false,
              cancelNotification: false,
            ),
            AndroidNotificationAction(
              'speaker_call',
              output,
              showsUserInterface: false,
              cancelNotification: false,
            ),
            AndroidNotificationAction(
              'end_call',
              isRoom ? 'Leave' : 'End call',
              showsUserInterface: false,
              cancelNotification: false,
            ),
          ],
        ),
      ),
    );
  }

  /// The phone's ringtone (and vibration) while an incoming call shows;
  /// follows the silent / vibrate switch.
  static Future<void> startRingtone() async {
    try {
      await _channel.invokeMethod('startRingtone');
    } catch (_) {}
  }

  static Future<void> stopRingtone() async {
    try {
      await _channel.invokeMethod('stopRingtone');
    } catch (_) {}
  }

  /// A message arrived during the call: a short vibration, and a soft tone
  /// in the sound of the call.
  static Future<void> messageAlert() async {
    try {
      await _channel.invokeMethod('messageAlert');
    } catch (_) {}
  }

  /// Lets the call see Bluetooth headsets once "Nearby devices" has been
  /// allowed (see BluetoothAudioFix on Android). True if it changed.
  static Future<bool> refreshBluetooth() async {
    try {
      return await _channel.invokeMethod<bool>('refreshBluetooth') ?? false;
    } catch (_) {
      return false;
    }
  }

  // ── Call audio outputs (Android) ─────────────────────────────────────────

  static final StreamController<void> _outputChanges =
      StreamController<void>.broadcast();
  static bool _handlerSet = false;

  static void _listen() {
    if (_handlerSet) return;
    _handlerSet = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'audioOutputsChanged':
          _outputChanges.add(null);
        case 'pipChanged':
          _windowEvents.add(
            call.arguments == true
                ? CallWindowEvent.pipEntered
                : CallWindowEvent.pipLeft,
          );
        case 'appOpened':
          _windowEvents.add(CallWindowEvent.appOpened);
        case 'callOpened':
          _windowEvents.add(CallWindowEvent.callOpened);
      }
    });
  }

  /// Fires when a headset connects or goes away during a call.
  static Stream<void> get audioOutputChanges {
    _listen();
    return _outputChanges.stream;
  }

  static final StreamController<CallWindowEvent> _windowEvents =
      StreamController<CallWindowEvent>.broadcast();

  /// Picture-in-picture starting and ending, and the app being opened while
  /// it runs (Android).
  static Stream<CallWindowEvent> get windowEvents {
    _listen();
    return _windowEvents.stream;
  }

  /// Another app is open for a result (photo picker, camera…).
  static Future<bool> isPicking() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('isPicking') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// The phone's lock screen is on (a call can be answered over it).
  static Future<bool> isPhoneLocked() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('isPhoneLocked') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Earpiece, speaker and connected headsets (Bluetooth by name), and the
  /// one in use. Null where the phone cannot say (not Android).
  static Future<({List<AudioOutput> outputs, String? current})?>
  audioOutputs() async {
    if (!Platform.isAndroid) return null;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'audioOutputs',
      );
      if (raw == null) return null;
      final outputs = [
        for (final o in (raw['outputs'] as List? ?? const []))
          if (o is Map)
            AudioOutput('${o['id']}', '${o['kind']}', '${o['name'] ?? ''}'),
      ];
      return (outputs: outputs, current: raw['current'] as String?);
    } catch (_) {
      return null;
    }
  }

  static Future<bool> selectAudioOutput(String id) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('selectAudioOutput', id) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> watchAudioOutputs(bool on) async {
    if (!Platform.isAndroid) return;
    if (on) audioOutputChanges; // make sure the handler is in place
    try {
      await _channel.invokeMethod('watchAudioOutputs', on);
      if (!on) await _channel.invokeMethod('resetAudioOutput');
    } catch (_) {}
  }

  static Future<void> moveToBackground() async {
    try {
      await _channel.invokeMethod('moveToBackground');
    } catch (_) {}
  }

  static Future<void> dismissCallNotification() async {
    await _notifications.cancel(id: 99999);
  }

  static Future<void> startCallForegroundService() async {
    try {
      await _channel.invokeMethod('startCallService');
    } catch (_) {}
  }

  /// Tells the call's foreground service that screen capture is starting or
  /// has ended (Android only allows capture while such a service runs).
  static Future<bool> setScreenShare(bool on) async {
    try {
      await _channel.invokeMethod('setScreenShare', on);
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopCallForegroundService() async {
    try {
      await _channel.invokeMethod('stopCallService');
    } catch (_) {}
  }
}

enum CallWindowEvent {
  pipEntered,

  /// By its full-screen button, or because the app was opened.
  pipLeft,

  /// From the app icon, a notification or a link.
  appOpened,

  /// From the ongoing-call notification.
  callOpened,
}

/// One place a call's sound can go.
class AudioOutput {
  /// "earpiece", "speaker", `bt:<n>` or `wired:<n>`.
  final String id;

  /// "earpiece", "speaker", "bt" or "wired".
  final String kind;

  /// The headset's own name ("Galaxy Buds2"); empty for the phone's own.
  final String name;

  const AudioOutput(this.id, this.kind, this.name);
}
