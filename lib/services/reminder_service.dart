import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../models/message_model.dart';

/// "Remind me about this message": a notification on this phone at the
/// chosen time that opens the chat at that message. Nothing leaves the
/// phone; the list of reminders is kept per account.
class ReminderService {
  ReminderService._();
  static final ReminderService instance = ReminderService._();

  static const String channelId = 'amigos_reminders';
  static const String _channelName = 'Message reminders';

  final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();

  /// Message id → when it reminds (ms since epoch), for the signed-in user.
  final ValueNotifier<Map<String, int>> reminders = ValueNotifier(const {});
  String _loadedFor = '';
  bool _tzReady = false;

  String get _me => FirebaseAuth.instance.currentUser?.uid ?? '';
  String get _key => 'reminders_$_me';

  static int notificationId(String messageId) =>
      messageId.hashCode & 0x3fffffff;

  Future<void> load() async {
    final me = _me;
    if (me.isEmpty || _loadedFor == me) return;
    _loadedFor = me;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    final now = DateTime.now().millisecondsSinceEpoch;
    final map = <String, int>{};
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            final at = e.value;
            // Reminders that already went off are forgotten.
            if (at is num && at > now) map[e.key.toString()] = at.toInt();
          }
        }
      } catch (_) {}
    }
    reminders.value = map;
  }

  /// Forgets the previous account's reminders (in memory only).
  void reset() {
    _loadedFor = '';
    reminders.value = const {};
  }

  DateTime? of(String messageId) {
    final at = reminders.value[messageId];
    return at == null ? null : DateTime.fromMillisecondsSinceEpoch(at);
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(reminders.value));
  }

  /// Reminds about [m] at [at]. [chatName] is the chat it is in (person or
  /// group), [peerUid] the other person of a 1:1 chat (for opening it).
  Future<void> set(
    MessageModel m,
    DateTime at, {
    required String chatName,
    String? peerUid,
  }) async {
    await load();
    if (!_tzReady) {
      tz_data.initializeTimeZones();
      _tzReady = true;
    }
    final android = _local
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    await android?.createNotificationChannel(
      const AndroidNotificationChannel(
        channelId,
        _channelName,
        description: 'Reminders you set on messages',
        importance: Importance.high,
      ),
    );
    // Exact when the phone allows it ("Alarms & reminders"); otherwise
    // Android may deliver it a few minutes late.
    final exact = await android?.canScheduleExactNotifications() ?? false;

    final preview = m.preview.trim();
    await _local.zonedSchedule(
      id: notificationId(m.id),
      title: 'Reminder: $chatName',
      body: preview.isEmpty ? 'A message you wanted to come back to' : preview,
      // One moment in time: the phone's time zone does not matter.
      scheduledDate: tz.TZDateTime.from(at.toUtc(), tz.UTC),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          _channelName,
          channelDescription: 'Reminders you set on messages',
          importance: Importance.high,
          priority: Priority.high,
          icon: 'ic_notification',
          category: AndroidNotificationCategory.reminder,
          styleInformation: BigTextStyleInformation(preview),
        ),
        iOS: const DarwinNotificationDetails(),
      ),
      androidScheduleMode: exact
          ? AndroidScheduleMode.exactAllowWhileIdle
          : AndroidScheduleMode.inexactAllowWhileIdle,
      payload: jsonEncode({
        'type': 'reminder',
        'messageId': m.id,
        if (m.isGroup) 'groupId': m.convId else 'fromUserId': peerUid ?? '',
      }),
    );
    reminders.value = {
      ...reminders.value,
      m.id: at.millisecondsSinceEpoch,
    };
    await _save();
  }

  Future<void> cancel(String messageId) async {
    await load();
    try {
      await _local.cancel(id: notificationId(messageId));
    } catch (_) {}
    reminders.value = {...reminders.value}..remove(messageId);
    await _save();
  }
}
