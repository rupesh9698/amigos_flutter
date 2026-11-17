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

  static Future<void> setCallActive(bool active) async {
    try {
      await _channel.invokeMethod('setCallActive', active);
    } catch (_) {}
  }

  static Future<void> showVoiceCallNotification({
    required String callerName,
    required String callId,
    bool isMuted = false,
    bool isSpeakerOn = false,
  }) async {
    await _notifications.show(
      id: 99999,
      title: '📞 Voice Call',
      body: callerName,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'call_channel',
          'Call Controls',
          importance: Importance.high,
          priority: Priority.high,
          ongoing: true,
          autoCancel: false,
          icon: 'ic_notification',
          actions: [
            AndroidNotificationAction(
              'mute_call',
              isMuted ? '🔇 Unmute' : '🎤 Mute',
              showsUserInterface: false,
              cancelNotification: false,
            ),
            AndroidNotificationAction(
              'speaker_call',
              isSpeakerOn ? '🔈 Earphone' : '🔊 Speaker',
              showsUserInterface: false,
              cancelNotification: false,
            ),
            const AndroidNotificationAction(
              'end_call',
              '📵 End Call',
              showsUserInterface: true,
              cancelNotification: true,
            ),
          ],
        ),
      ),
    );
  }

  static Future<void> updateCallNotification({
    required String callerName,
    required bool isMuted,
    required bool isSpeakerOn,
  }) async {
    await showVoiceCallNotification(
      callerName: callerName,
      callId: '',
      isMuted: isMuted,
      isSpeakerOn: isSpeakerOn,
    );
  }

  static Future<void> moveToBackground() async {
    try {
      await _channel.invokeMethod('moveToBackground');
    } catch (_) {}
  }

  static Future<void> dismissVoiceCallNotification() async {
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
