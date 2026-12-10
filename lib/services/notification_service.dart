import 'package:amigos/l10n/l10n.dart';
import 'call_service.dart';
import 'app_settings.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' show IsolateNameServer;

import 'package:amigos/config/app_routes.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:amigos_native/amigos_native.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../firebase_options.dart';
import '../models/call_model.dart';
import '../models/message_model.dart';
import '../screens/call/active_call_screen.dart';
import 'call_log.dart';
import 'call_messages.dart';
import 'call_session.dart';
import 'chat_repository.dart';
import 'contact_names.dart';
import 'notification_art.dart';
import 'secure_media.dart';
import 'pip_service.dart';
import 'session_service.dart';
import 'user_cache.dart';
import 'voice_room_service.dart';

// ── Background entry points (must be top-level) ───────────────────────────────

/// A freshly started isolate restores the signed-in user asynchronously, so
/// `currentUser` is null for the first moments. Reading it straight away is
/// what used to make pushes vanish (and replies fail) when the app was killed.
Future<User?> _restoredUser() async {
  final current = FirebaseAuth.instance.currentUser;
  if (current != null) return current;
  try {
    return await FirebaseAuth.instance.authStateChanges().first.timeout(
      const Duration(seconds: 5),
    );
  } catch (_) {
    return FirebaseAuth.instance.currentUser;
  }
}

Future<void> _ensureFirebase() async {
  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  }
}

/// The app is still running (only minimized): its own isolate builds the
/// notification. Messages are end-to-end encrypted and each one can be
/// decrypted only once, so two isolates must never both try (that is what
/// left notifications saying "New message").
Future<bool> _handOverToApp(Map<String, dynamic> data) async {
  final port = IsolateNameServer.lookupPortByName(NotificationService.appPort);
  if (port == null) return false;
  final reply = ReceivePort();
  try {
    port.send(<Object>[
      {for (final e in data.entries) e.key: '${e.value}'},
      reply.sendPort,
    ]);
    await reply.first.timeout(const Duration(seconds: 2));
    return true;
  } catch (_) {
    // Registered by an app that is gone: do it here.
    return false;
  } finally {
    reply.close();
  }
}

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (await _handOverToApp(message.data)) return;
  await _ensureFirebase();
  if (await _restoredUser() == null) return;
  await NotificationService.instance.handleBackgroundPush(message);
}

@pragma('vm:entry-point')
Future<void> _backgroundNotificationHandler(
  NotificationResponse response,
) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Mute / audio output / end on the ongoing-call notification act on the
  // call, which lives in the app's own isolate: pass them over.
  const callActions = {'mute_call', 'speaker_call', 'end_call'};
  if (callActions.contains(response.actionId)) {
    await _handOverToApp({'type': '_call_action', 'action': response.actionId});
    return;
  }
  await _ensureFirebase();
  if (await _restoredUser() == null) return;
  await NotificationService.instance._handleAction(response, background: true);
}

// ── Service ───────────────────────────────────────────────────────────────────

/// What became of a reply.
enum ReplyResult {
  sent,

  /// In the chat as not sent; the app tries again by itself.
  waiting,

  /// Not even that.
  failed,
}

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  // One Android channel per kind, so each can be tuned (or silenced) in the
  // system settings on its own.
  static const String _chatChannel = 'amigos_messages';
  static const String _groupChannel = 'amigos_group_messages';
  static const String _socialChannel = 'amigos_channel'; // everything else
  static const String _friendsChannel = 'amigos_friend_requests';
  static const String _storiesChannel = 'amigos_stories';
  static const String _groupActivityChannel = 'amigos_group_activity';
  static const String _missedCallChannel = 'amigos_missed_calls';
  static const String _securityChannel = 'amigos_security';
  static const String _incomingCallChannel = 'amigos_incoming_call';
  static const String _downloadChannel = 'amigos_downloads';

  /// White, transparent app logo (Android draws small icons as a mask).
  static const String smallIcon = 'ic_notification';

  /// (id, name, description) of the channel for each push type.
  static const Map<String, (String, String, String)> _channels = {
    'friendRequest': (
      _friendsChannel,
      'Friend requests',
      'New and accepted friend requests',
    ),
    'friendRequestAccepted': (
      _friendsChannel,
      'Friend requests',
      'New and accepted friend requests',
    ),
    'newStory': (
      _storiesChannel,
      'Stories',
      'New stories and mentions from friends',
    ),
    'groupAdded': (
      _groupActivityChannel,
      'Group activity',
      'When you are added to a group',
    ),
    'login_alert': (
      _securityChannel,
      'Security alerts',
      'Sign-ins to your account on other phones',
    ),
  };

  /// Pushes that pop up on screen like messages: someone wants to be your
  /// friend, or your account was used on another phone. Stories, group
  /// activity and the rest still sound, but stay in the list.
  static const Set<String> _important = {_friendsChannel, _securityChannel};

  static const String _iosChatCategory = 'chat_message';
  static const int _maxLines = 8;

  /// Name of the running app's port (see [_handOverToApp]).
  static const String appPort = 'amigos_app_push';

  /// All chat notifications are bundled under one summary, like WhatsApp
  /// ("5 messages from 2 chats").
  static const String _chatGroupKey = 'com.chat.amigos.CHATS';
  static final int _summaryId = _id('chat_summary');
  ReceivePort? _appPort;

  final FirebaseMessaging _fcm = FirebaseMessaging.instance;
  final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;
  StreamSubscription<String>? _tokenSub;

  /// Conversation currently on screen — its notifications are suppressed.
  String? currentOpenChatId;

  /// Holds the id of a call the user tapped "Answer" for on a notification.
  /// The incoming-call screen (already showing, or about to be) picks it up
  /// and connects without asking a second time.
  final ValueNotifier<String?> answerCallRequest = ValueNotifier<String?>(null);

  /// Navigation requested before the UI was ready (cold start from a tap).
  Map<String, dynamic>? _pendingNavigation;

  // ── Setup ──────────────────────────────────────────────────────────────────

  /// Wires up plugins and channels. Does not prompt the user for anything —
  /// see [requestPermission] — so it is safe to run before the first frame.
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    await _local.initialize(
      settings: InitializationSettings(
        android: const AndroidInitializationSettings(smallIcon),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
          notificationCategories: [
            DarwinNotificationCategory(
              _iosChatCategory,
              actions: [
                DarwinNotificationAction.text(
                  'reply',
                  'Reply',
                  buttonTitle: 'Send',
                  placeholder: 'Message',
                ),
                DarwinNotificationAction.plain(
                  'voice_reply',
                  'Voice reply',
                  options: {DarwinNotificationActionOption.foreground},
                ),
                DarwinNotificationAction.plain('mark_read', 'Mark as read'),
              ],
            ),
          ],
        ),
      ),
      onDidReceiveNotificationResponse: (response) =>
          _handleAction(response, background: false),
      onDidReceiveBackgroundNotificationResponse:
          _backgroundNotificationHandler,
    );

    final android = _local
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android != null) {
      await android.createNotificationChannel(
        const AndroidNotificationChannel(
          _chatChannel,
          'Messages',
          description: 'New messages from your chats',
          importance: Importance.high,
        ),
      );
      await android.createNotificationChannel(
        const AndroidNotificationChannel(
          _groupChannel,
          'Group messages',
          description: 'New messages in groups',
          importance: Importance.high,
        ),
      );
      for (final c in {..._channels.values}) {
        await android.createNotificationChannel(
          AndroidNotificationChannel(
            c.$1,
            c.$2,
            description: c.$3,
            importance: _important.contains(c.$1)
                ? Importance.high
                : Importance.defaultImportance,
          ),
        );
      }
      await android.createNotificationChannel(
        const AndroidNotificationChannel(
          _downloadChannel,
          'Downloads',
          description: 'Progress of downloads, like the transcription model',
          importance: Importance.low,
          playSound: false,
          enableVibration: false,
        ),
      );
      await android.createNotificationChannel(
        const AndroidNotificationChannel(
          _missedCallChannel,
          'Missed calls',
          description: 'Calls you did not answer',
          importance: Importance.high,
        ),
      );
      await android.createNotificationChannel(
        const AndroidNotificationChannel(
          _socialChannel,
          'Other',
          description: 'Everything else',
          importance: Importance.defaultImportance,
        ),
      );
      await android.createNotificationChannel(
        AndroidNotificationChannel(
          _incomingCallChannel,
          'Incoming calls',
          description: 'Rings when someone calls you',
          importance: Importance.max,
          sound: const UriAndroidNotificationSound(
            'content://settings/system/ringtone',
          ),
          audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
          vibrationPattern: Int64List.fromList([0, 800, 600, 800, 600, 800]),
        ),
      );
      // The call you are on: listed with the important notifications (a
      // "low" channel puts it under Silent), but quiet.
      await android.createNotificationChannel(
        const AndroidNotificationChannel(
          'amigos_ongoing_call',
          'Ongoing calls',
          description: 'The call you are on: mute, sound output, end',
          importance: Importance.defaultImportance,
          enableVibration: false,
          playSound: false,
        ),
      );
      // A channel's importance cannot change once made: these were replaced
      // by new ones above (ongoing call was silent, friend requests quiet).
      for (final old in const ['call_channel', 'amigos_friends']) {
        await android.deleteNotificationChannel(channelId: old);
      }
    }

    // iOS: we draw foreground notifications ourselves (so an open chat can
    // stay quiet), therefore the system must not also show them.
    await _fcm.setForegroundNotificationPresentationOptions(
      alert: false,
      badge: true,
      sound: false,
    );

    // Pushes the background isolate receives while this app is running are
    // handed to it (see _handOverToApp).
    if (Platform.isAndroid) {
      _appPort?.close();
      final port = ReceivePort();
      _appPort = port;
      IsolateNameServer.removePortNameMapping(appPort);
      IsolateNameServer.registerPortWithName(port.sendPort, appPort);
      port.listen((msg) {
        if (msg is! List || msg.length != 2) return;
        final reply = msg[1];
        if (reply is SendPort) reply.send(true);
        final data = Map<String, dynamic>.from(msg[0] as Map);
        unawaited(_handleHandedOver(data));
      });
    }
    unawaited(NotificationArt.tidy());

    FirebaseMessaging.onMessage.listen(_handleForegroundPush);
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    FirebaseMessaging.onMessageOpenedApp.listen(
      (message) => _navigate(message.data),
    );

    // Cold start: the app was launched by tapping a notification.
    try {
      final launch = await _local.getNotificationAppLaunchDetails();
      final response = launch?.notificationResponse;
      if (launch?.didNotificationLaunchApp == true && response != null) {
        if (response.actionId == 'answer_call') {
          answerCallRequest.value =
              _decode(response.payload)['callId'] as String?;
        } else {
          _pendingNavigation = _decode(response.payload);
        }
      } else {
        final initial = await _fcm.getInitialMessage();
        if (initial != null) _pendingNavigation = initial.data;
      }
    } catch (_) {}
  }

  /// Asks for notification permission (Android 13+, iOS). Call once the UI is
  /// up, not before the first frame.
  Future<void> requestPermission() async {
    try {
      if (Platform.isAndroid) {
        final android = _local
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >();
        await android?.requestNotificationsPermission();
      } else {
        await _fcm.requestPermission(alert: true, badge: true, sound: true);
      }
    } catch (_) {}
  }

  /// Runs any navigation that was requested before the navigator existed.
  void handlePendingNavigation() {
    final data = _pendingNavigation;
    if (data == null) return;
    _pendingNavigation = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => _navigate(data));
  }

  // ── Download progress ──────────────────────────────────────────────────────

  /// Progress of the voice transcription model download: [percent] while it
  /// runs, then a short "ready" (or "failed") note.
  Future<void> showDownloadProgress(
    int? percent, {
    bool done = false,
    bool failed = false,
  }) async {
    final id = _id('download_whisper');
    try {
      if (done || failed) {
        await _local.cancel(id: id);
        if (failed) {
          await _local.show(
            id: id,
            title: 'Transcription download failed',
            body: 'Check your connection and tap Transcribe again.',
            notificationDetails: const NotificationDetails(
              android: AndroidNotificationDetails(
                _downloadChannel,
                'Downloads',
                importance: Importance.low,
                icon: smallIcon,
              ),
            ),
          );
        }
        return;
      }
      await _local.show(
        id: id,
        title: 'Downloading voice transcription',
        body: '${percent ?? 0}%',
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _downloadChannel,
            'Downloads',
            importance: Importance.low,
            priority: Priority.low,
            icon: smallIcon,
            showProgress: true,
            maxProgress: 100,
            progress: percent ?? 0,
            indeterminate: percent == null,
            onlyAlertOnce: true,
            ongoing: true,
            autoCancel: false,
            playSound: false,
            enableVibration: false,
          ),
        ),
      );
    } catch (_) {}
  }

  // ── Stable ids ─────────────────────────────────────────────────────────────

  /// FNV-1a. `String.hashCode` is not guaranteed to match between isolates or
  /// app versions, and the background isolate must cancel what the UI showed.
  static int _id(String key) {
    var hash = 0x811c9dc5;
    for (final unit in key.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return hash;
  }

  static int _convNotificationId(String convId) => _id('conv_$convId');
  static int _callNotificationId(String callId) => _id('call_$callId');

  static String _convIdOf(Map<String, dynamic> data) {
    final group = (data['groupId'] ?? '').toString();
    if (group.isNotEmpty) return group;
    return (data['chatId'] ?? '').toString();
  }

  static Map<String, dynamic> _decode(String? payload) {
    if (payload == null || payload.isEmpty) return const {};
    try {
      return Map<String, dynamic>.from(jsonDecode(payload) as Map);
    } catch (_) {
      return const {};
    }
  }

  String _payload(Map<String, dynamic> data) => jsonEncode({
    'type': data['type'] ?? '',
    'chatId': data['chatId'] ?? '',
    'groupId': data['groupId'] ?? '',
    'fromUserId': data['fromUserId'] ?? '',
    'postId': data['postId'] ?? '',
    'callId': data['callId'] ?? '',
    'senderName': data['senderName'] ?? '',
    'groupName': data['groupName'] ?? '',
  });

  // ── Incoming pushes ────────────────────────────────────────────────────────

  Future<void> _handleForegroundPush(RemoteMessage message) async {
    if (FirebaseAuth.instance.currentUser == null) return;
    final data = message.data;
    final type = (data['type'] ?? '').toString();

    // Another phone signed in: this one logs out straight away.
    if (type == 'login_alert') unawaited(SessionService.checkNow());

    // The in-app call screen is already driven by Firestore.
    if (type == 'incoming_call') return;
    if (type == 'call_ended') {
      await _onCallEnded(data);
      return;
    }

    final convId = _convIdOf(data);
    // The open chat needs none, unless a call covers it.
    if (convId.isNotEmpty &&
        convId == currentOpenChatId &&
        !CallSession.instance.showing) {
      return;
    }
    await _show(await _withDecryptedPreview(data));
  }

  /// A push the background isolate passed to this (running) app. In the
  /// foreground it is handled like any foreground push; minimized, it is
  /// shown even for the chat left open on screen.
  Future<void> _handleHandedOver(Map<String, dynamic> data) async {
    if (data['type'] == '_call_action') {
      _callAction(data['action']?.toString());
      return;
    }
    if (FirebaseAuth.instance.currentUser == null) return;
    final resumed =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (resumed) {
      await _handleForegroundPush(RemoteMessage(data: data));
      return;
    }
    if ((data['type'] ?? '') == 'call_ended') {
      await _onCallEnded(data);
      return;
    }
    if ((data['type'] ?? '') == 'login_alert') {
      unawaited(SessionService.checkNow());
    }
    await _show(await _withDecryptedPreview(data));
  }

  /// Called from the FCM background isolate.
  Future<void> handleBackgroundPush(RemoteMessage message) async {
    final data = message.data;
    final type = (data['type'] ?? '').toString();

    if (type == 'call_ended') {
      await _onCallEnded(data);
      return;
    }

    // Messages are end-to-end encrypted, so the push itself carries no text.
    // Like WhatsApp, the phone fetches and decrypts the message first (which
    // also stores it for offline use and gives the sender the delivered
    // tick), then shows what it says.
    final resolved = await _withDecryptedPreview(data);

    // iOS displays the push's own alert while in the background, so only
    // Android needs us to draw the notification.
    if (!Platform.isIOS) await _show(resolved);
  }

  /// For chat pushes: pull the message onto the device and put its real
  /// text into the notification data.
  Future<Map<String, dynamic>> _withDecryptedPreview(
    Map<String, dynamic> data,
  ) async {
    final type = (data['type'] ?? '').toString();
    if (type != 'message' && type != 'groupMessage') return data;
    final convId = _convIdOf(data);
    if (convId.isEmpty) return data;

    final repo = ChatRepository.instance;
    try {
      await repo
          .syncOnce(convId, type == 'groupMessage')
          .timeout(const Duration(seconds: 12));
    } catch (_) {}
    // The message may still be on its way through decryption (a moment on
    // a slow phone): wait for the real text rather than show a placeholder.
    final id = (data['messageId'] ?? '').toString();
    if (id.isEmpty) return data;
    for (var i = 0; i < 20; i++) {
      try {
        final message = await repo.getMessage(id);
        if (message != null && !message.isUndecryptable) {
          return {...data, '_body': message.preview};
        }
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return data;
  }

  Future<void> _show(Map<String, dynamic> data) async {
    final type = (data['type'] ?? '').toString();

    // Muted chats and blocked people never notify. (Read from disk: this may
    // be running in the push isolate.)
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      final settings = AppSettings.instance;
      await settings.reloadForBackground(uid);
      await ContactNames.load(uid);
      final convId = _convIdOf(data);
      final from = (data['fromUserId'] ?? data['callerId'] ?? '').toString();
      // An @-mention (or @everyone) still gets through a muted group.
      final mentioned = data['mentioned'] == 'true';
      if (convId.isNotEmpty && !mentioned && settings.muted.contains(convId)) {
        return;
      }
      if (data['isGroup'] != 'true' &&
          type != 'groupMessage' &&
          settings.blocked.contains(from)) {
        return;
      }
    }
    switch (type) {
      case 'message':
      case 'groupMessage':
        await _showChat(data);
      case 'incoming_call':
        await _showIncomingCall(data);
      default:
        await _showSocial(data);
    }
  }

  // ── Chat notifications (conversation style, stacking, reply) ───────────────

  Future<List<Map<String, dynamic>>> _lines(String convId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload(); // another isolate may have written since
    final raw = prefs.getString('notif_lines_$convId');
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveLines(
    String convId,
    List<Map<String, dynamic>> lines,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = lines.length > _maxLines
        ? lines.sublist(lines.length - _maxLines)
        : lines;
    await prefs.setString('notif_lines_$convId', jsonEncode(trimmed));
  }

  Future<void> _showChat(Map<String, dynamic> data) async {
    final convId = _convIdOf(data);
    if (convId.isEmpty) return;
    final isGroup = data['type'] == 'groupMessage';
    final senderUid = (data['fromUserId'] ?? '').toString();
    final messageId = (data['messageId'] ?? '').toString();
    final title = (data['_title'] ?? '').toString();
    final groupName = (data['groupName'] ?? '').toString();
    // Locked chats: the notification says something arrived, never what.
    final locked = AppSettings.instance.locked.contains(convId);

    MessageModel? message;
    if (messageId.isNotEmpty) {
      try {
        message = await ChatRepository.instance.getMessage(messageId);
        if (message != null && message.isUndecryptable) message = null;
      } catch (_) {}
    }

    // Who sent it: the name and photo as the app shows them.
    final profile = senderUid.isEmpty
        ? null
        : await UserCache.instance
              .get(senderUid)
              .timeout(const Duration(seconds: 6), onTimeout: () => null)
              .catchError((Object _) => null);
    final senderName = (profile?.name.isNotEmpty ?? false)
        ? profile!.name
        : ContactNames.of(senderUid) ??
              ((data['senderName'] ?? '').toString().isNotEmpty
                  ? data['senderName'].toString()
                  : title);
    final senderAvatar = locked
        ? await NotificationArt.appIcon()
        : await NotificationArt.picture(profile?.profilePic, senderName);

    var text = locked
        ? 'New message'
        : (message == null
              ? (data['_body'] ?? '').toString()
              : _describe(message, isGroup));
    if (text.isEmpty) text = 'New message';
    final picture = locked || message == null
        ? null
        : await NotificationArt.preview(message);

    // The conversation's own picture: the person, or the group's photo.
    String? convAvatar = senderAvatar;
    var convTitle = senderName;
    if (isGroup) {
      convTitle = groupName.isNotEmpty ? groupName : title;
      String? photo;
      if (!locked) {
        try {
          final group = await FirebaseFirestore.instance
              .collection('groups')
              .doc(convId)
              .get()
              .timeout(const Duration(seconds: 6));
          final name = (group.data()?['name'] ?? '').toString();
          if (name.isNotEmpty) convTitle = name;
          photo = SecureMedia.readPhoto(group.data() ?? const {});
        } catch (_) {}
        convAvatar = await NotificationArt.picture(photo, convTitle);
      }
    }
    if (convTitle.isEmpty) convTitle = 'Amigos';

    final lines = await _lines(convId);
    // The same push can arrive twice (retries): one line per message.
    if (messageId.isNotEmpty && lines.any((l) => l['id'] == messageId)) {
      return;
    }
    lines.add({
      'id': messageId,
      's': senderName,
      'k': senderUid,
      'i': ?senderAvatar,
      't': text,
      'pic': ?picture,
      'ts': message?.clientTs ?? DateTime.now().millisecondsSinceEpoch,
      'me': false,
    });
    await _saveLines(convId, lines);
    await _saveMeta(convId, convTitle, convAvatar);
    // On the call screen: a banner of the call's own, which does not depend
    // on the phone's notification settings. The notification itself only
    // goes into the list.
    final onCall = await _callFillsScreen();
    if (onCall) {
      CallMessages.add(
        CallMessage(
          id: messageId,
          convId: convId,
          isGroup: isGroup,
          title: convTitle,
          sender: isGroup && !locked ? senderName : '',
          text: locked ? 'New message'.tr : text,
          avatar: convAvatar,
          picture: picture,
          data: data,
        ),
      );
      unawaited(PipService.messageAlert());
    }
    await _postChat(
      convId: convId,
      isGroup: isGroup,
      title: convTitle,
      avatar: convAvatar,
      lines: lines,
      payload: _payload(data),
      silent: false,
      quiet: onCall,
    );
  }

  /// The user is looking at a call that fills the screen. Not with the
  /// phone locked (a call answered over the lock screen): what is shown
  /// there is for the phone's own settings to say.
  Future<bool> _callFillsScreen() async =>
      CallSession.instance.fullScreen &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      !await PipService.isPhoneLocked();

  /// What a message says in a notification: its text, or for media
  /// "📷 Sent you a photo" (in groups, "📷 Sent a photo"), like WhatsApp.
  static String _describe(MessageModel m, bool isGroup) {
    if (m.isDeleted || m.type == MessageType.text) return m.preview;
    final you = isGroup ? '' : ' you';
    final once = m.extra['vo'] == true;
    final caption = m.content.trim();
    if (!once && caption.isNotEmpty) {
      if (m.type == MessageType.image) return '📷 $caption';
      if (m.type == MessageType.video) return '🎥 $caption';
    }
    return switch (m.type) {
      MessageType.image =>
        once ? '📷 Sent$you a view once photo' : '📷 Sent$you a photo',
      MessageType.video =>
        once ? '🎥 Sent$you a view once video' : '🎥 Sent$you a video',
      MessageType.gif => '🎞 Sent$you a GIF',
      MessageType.sticker => '😊 Sent$you a sticker',
      MessageType.audio => '🎤 Sent$you a voice message',
      MessageType.file => '📄 Sent$you ${m.extra['name'] ?? 'a document'}',
      MessageType.location => '📍 Sent$you a location',
      MessageType.contact => '👤 Sent$you a contact',
      MessageType.poll => '📊 ${m.extra['q'] ?? 'Poll'}',
      _ => m.preview,
    };
  }

  Future<void> _saveMeta(String convId, String title, String? avatar) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'notif_meta_$convId',
      jsonEncode({'title': title, 'avatar': avatar}),
    );
    final active = prefs.getStringList('notif_active') ?? <String>[];
    if (!active.contains(convId)) {
      await prefs.setStringList('notif_active', [...active, convId]);
    }
  }

  Future<({String title, String? avatar})?> _meta(String convId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString('notif_meta_$convId');
    if (raw == null) return null;
    try {
      final m = jsonDecode(raw) as Map;
      return (
        title: (m['title'] ?? '').toString(),
        avatar: m['avatar'] as String?,
      );
    } catch (_) {
      return null;
    }
  }

  static Person _personOf(Map<String, dynamic> l) {
    final name = (l['s'] ?? '').toString();
    final icon = l['i'] as String?;
    return Person(
      name: name,
      key: (l['k'] ?? name).toString(),
      icon: icon != null && File(icon).existsSync()
          ? BitmapFilePathAndroidIcon(icon)
          : null,
      important: true,
    );
  }

  Future<void> _postChat({
    required String convId,
    required bool isGroup,
    required String title,
    required String? avatar,
    required List<Map<String, dynamic>> lines,
    required String payload,
    required bool silent,
    // Into the list only: no sound, vibration or pop-up.
    bool quiet = false,
  }) async {
    if (lines.isEmpty) return;
    const me = Person(name: 'You', key: 'me');
    final last = lines.last;
    final unread = lines.where((l) => l['me'] != true).length;
    final hasAvatar = avatar != null && File(avatar).existsSync();
    // The newest message is a photo / video / sticker: shown big when the
    // notification is expanded (its text stays in the collapsed view).
    final pic = last['me'] == true ? null : last['pic'] as String?;
    final picture = pic != null && File(pic).existsSync() ? pic : null;

    // A conversation shortcut makes Android 11+ show it as a conversation:
    // the person's photo in place of the app icon, like WhatsApp.
    final asConversation = await AmigosNative.pushConversation(
      id: convId,
      name: title,
      iconPath: hasAvatar ? avatar : null,
    );

    final android = AndroidNotificationDetails(
      isGroup ? _groupChannel : _chatChannel,
      isGroup ? 'Group messages' : 'Messages',
      channelDescription: isGroup
          ? 'New messages in groups'
          : 'New messages from your chats',
      importance: Importance.high,
      priority: Priority.high,
      icon: smallIcon,
      largeIcon: hasAvatar ? FilePathAndroidBitmap(avatar) : null,
      shortcutId: asConversation ? convId : null,
      category: AndroidNotificationCategory.message,
      groupKey: _chatGroupKey,
      onlyAlertOnce: silent,
      silent: quiet,
      playSound: !silent && !quiet,
      enableVibration: !silent && !quiet,
      number: unread,
      color: const Color(0xFF6C63FF),
      when: (last['ts'] as num).toInt(),
      showWhen: true,
      styleInformation: picture != null
          ? BigPictureStyleInformation(
              FilePathAndroidBitmap(picture),
              largeIcon: hasAvatar ? FilePathAndroidBitmap(avatar) : null,
              contentTitle: title,
              summaryText: isGroup
                  ? '${last['s']}: ${last['t']}'
                  : '${last['t']}',
              hideExpandedLargeIcon: true,
            )
          : MessagingStyleInformation(
              me,
              conversationTitle: isGroup ? title : null,
              groupConversation: isGroup,
              messages: [
                for (final l in lines)
                  Message(
                    (l['t'] ?? '').toString(),
                    DateTime.fromMillisecondsSinceEpoch(
                      (l['ts'] as num).toInt(),
                    ),
                    l['me'] == true ? null : _personOf(l),
                  ),
              ],
            ),
      // Shown when the notification is expanded (Android hides buttons in
      // the collapsed view).
      actions: const [
        AndroidNotificationAction(
          'reply',
          'Reply',
          inputs: [AndroidNotificationActionInput(label: 'Message')],
          showsUserInterface: false,
          cancelNotification: false,
          allowGeneratedReplies: true,
        ),
        AndroidNotificationAction(
          'mark_read',
          'Mark as read',
          showsUserInterface: false,
          cancelNotification: true,
        ),
      ],
    );

    await _local.show(
      id: _convNotificationId(convId),
      title: title,
      body: last['me'] == true
          ? 'You: ${last['t']}'
          : (isGroup ? '${last['s']}: ${last['t']}' : '${last['t']}'),
      notificationDetails: NotificationDetails(
        android: android,
        iOS: DarwinNotificationDetails(
          categoryIdentifier: _iosChatCategory,
          threadIdentifier: convId,
          presentSound: !silent,
        ),
      ),
      payload: payload,
    );
    await _updateSummary();
  }

  /// "5 messages from 2 chats" above the chat notifications (Android
  /// bundles them under it). Removed when one chat or none is left.
  Future<void> _updateSummary() async {
    if (!Platform.isAndroid) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final active = prefs.getStringList('notif_active') ?? <String>[];
      final rows = <String>[];
      var total = 0;
      final live = <String>[];
      for (final convId in active) {
        final lines = await _lines(convId);
        final unread = lines.where((l) => l['me'] != true).toList();
        if (unread.isEmpty) continue;
        live.add(convId);
        total += unread.length;
        final meta = await _meta(convId);
        rows.add('${meta?.title ?? ''}: ${unread.last['t'] ?? ''}');
      }
      if (live.length != active.length) {
        await prefs.setStringList('notif_active', live);
      }
      if (live.length < 2) {
        await _local.cancel(id: _summaryId);
        return;
      }
      final summary =
          '$total ${total == 1 ? 'message' : 'messages'} from ${live.length} chats';
      await _local.show(
        id: _summaryId,
        title: 'Amigos',
        body: summary,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _chatChannel,
            'Messages',
            channelDescription: 'New messages from your chats',
            icon: smallIcon,
            color: const Color(0xFF6C63FF),
            groupKey: _chatGroupKey,
            setAsGroupSummary: true,
            groupAlertBehavior: GroupAlertBehavior.children,
            onlyAlertOnce: true,
            playSound: false,
            enableVibration: false,
            styleInformation: InboxStyleInformation(
              rows.reversed.take(6).toList(),
              summaryText: summary,
            ),
          ),
        ),
      );
    } catch (_) {}
  }

  /// "Clear all" in the Notifications screen: every notification shown by
  /// the app goes, with the message history kept to stack them and the
  /// pictures cached for them. A call in progress, an incoming call and a
  /// running download stay (they are not history); reminders still fire.
  Future<void> clearAllShown() async {
    const keep = {
      _incomingCallChannel,
      _downloadChannel,
      'amigos_ongoing_call',
    };
    try {
      final android = _local
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      final shown = await _local.getActiveNotifications();
      for (final n in shown) {
        if (keep.contains(n.channelId)) continue;
        final id = n.id;
        if (id == null) continue;
        if (android != null) {
          await android.cancel(id: id, tag: n.tag);
        } else {
          await _local.cancel(id: id);
        }
      }
    } catch (e) {
      debugPrint('clearing notifications failed: $e');
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final k in prefs.getKeys().toList()) {
        if (k.startsWith('notif_lines_') || k.startsWith('notif_meta_')) {
          await prefs.remove(k);
        }
      }
      await prefs.remove('notif_active');
    } catch (_) {}
    await NotificationArt.clear();
  }

  /// Removes a conversation's notification and its stacked history
  /// (called when the chat is opened).
  Future<void> clearConversationNotifications(String convId) async {
    try {
      await _local.cancel(id: _convNotificationId(convId));
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('notif_lines_$convId');
      await prefs.remove('notif_meta_$convId');
      final active = prefs.getStringList('notif_active') ?? <String>[];
      if (active.remove(convId)) {
        await prefs.setStringList('notif_active', active);
      }
    } catch (_) {}
    await _updateSummary();
  }

  // ── Reply / mark-as-read straight from the notification ────────────────────

  /// A button on the ongoing-call notification.
  void _callAction(String? action) {
    final call = ActiveCallScreenState.activeInstance;
    if (call == null) {
      // The buttons of a group voice room's notification.
      final room = VoiceRoomService.instance;
      if (!room.active) return;
      switch (action) {
        case 'mute_call':
          unawaited(room.toggleMute());
        case 'speaker_call':
          unawaited(room.toggleSpeaker());
        case 'end_call':
          unawaited(room.leave());
      }
      return;
    }
    switch (action) {
      case 'mute_call':
        unawaited(call.toggleMute());
      case 'speaker_call':
        unawaited(call.nextOutput());
      case 'end_call':
        unawaited(call.handleEnd());
    }
  }

  Future<void> _handleAction(
    NotificationResponse response, {
    required bool background,
  }) async {
    switch (response.actionId) {
      case 'reply':
        await _reply(response);
      case 'mark_read':
        await _markRead(response);
      case 'decline_call':
        await _declineCall(response);
      case 'answer_call':
        answerCallRequest.value =
            _decode(response.payload)['callId'] as String?;
      case 'mute_call':
      case 'speaker_call':
      case 'end_call':
        _callAction(response.actionId);
      case 'voice_reply':
        // Recording needs the app (microphone): open the chat with the
        // recorder already running.
        final data = _decode(response.payload);
        final group = data['type'] == 'groupMessage';
        final id = (group ? data['groupId'] : data['fromUserId'] ?? '')
            .toString();
        if (id.isNotEmpty) {
          navigatorKey.currentState?.pushNamed(
            group ? AppRoutes.groupChat : AppRoutes.chat,
            arguments: group
                ? {'groupId': id, 'recordVoice': true}
                : {'otherUid': id, 'recordVoice': true},
          );
        }
      case 'call_back':
        final data = _decode(response.payload);
        final uid = (data['fromUserId'] ?? '').toString();
        if (uid.isNotEmpty) {
          navigatorKey.currentState?.pushNamed(
            AppRoutes.chat,
            arguments: {
              'otherUid': uid,
              'startCall': (data['callType'] ?? 'voice').toString(),
            },
          );
        }
      default:
        if (!background) _navigate(_decode(response.payload));
    }
  }

  Future<void> _reply(NotificationResponse response) async {
    final data = _decode(response.payload);
    final text = (response.input ?? '').trim();
    if (text.isEmpty || _convIdOf(data).isEmpty) return;
    if (await reply(data, text) == ReplyResult.sent) {
      await _showReply(data, text);
      return;
    }
    await _local.show(
      id: _id('reply_failed_${_convIdOf(data)}'),
      title: 'Reply not sent',
      body: 'Tap to open the chat and try again.',
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _chatChannel,
          'Messages',
          importance: Importance.high,
          priority: Priority.high,
          icon: smallIcon,
        ),
        iOS: DarwinNotificationDetails(),
      ),
      payload: response.payload,
    );
  }

  /// Answers the message that [data] (a push, or a notification's payload)
  /// is about.
  Future<ReplyResult> reply(Map<String, dynamic> data, String text) async {
    final convId = _convIdOf(data);
    final isGroup = data['type'] == 'groupMessage';
    try {
      final user = await _restoredUser();
      if (user == null) throw StateError('signed out');

      List<String> recipients;
      if (isGroup) {
        final group = await FirebaseFirestore.instance
            .collection('groups')
            .doc(convId)
            .get();
        if (!group.exists) throw StateError('group missing');
        recipients = List<String>.from(group.data()?['members'] ?? const [])
          ..remove(user.uid);
      } else {
        final from = (data['fromUserId'] ?? '').toString();
        recipients = [
          if (from.isNotEmpty)
            from
          else
            ...convId.split('_').where((u) => u != user.uid),
        ];
      }
      if (recipients.isEmpty) throw StateError('no recipients');

      final repo = ChatRepository.instance;
      // Make sure what we are replying to is on the phone and marked read.
      try {
        await repo
            .syncOnce(convId, isGroup)
            .timeout(const Duration(seconds: 10));
      } catch (_) {}

      final sent = await repo.send(
        convId: convId,
        isGroup: isGroup,
        recipients: recipients,
        type: MessageType.text,
        text: text,
        waitForServer: true,
      );
      if (sent.status == MessageStatus.failed) return ReplyResult.waiting;
      unawaited(repo.markRead(convId, isGroup));
      return ReplyResult.sent;
    } catch (e) {
      debugPrint('reply failed: $e');
      return ReplyResult.failed;
    }
  }

  /// Android convention: keep the notification and show the reply in it,
  /// which also stops the "sending" spinner on the reply field.
  Future<void> _showReply(Map<String, dynamic> data, String text) async {
    final convId = _convIdOf(data);
    final isGroup = data['type'] == 'groupMessage';
    final title = (data[isGroup ? 'groupName' : 'senderName'] ?? '').toString();
    final lines = await _lines(convId)
      ..add({
        's': 'You',
        't': text,
        'ts': DateTime.now().millisecondsSinceEpoch,
        'me': true,
      });
    await _saveLines(convId, lines);
    if (!Platform.isAndroid) return;
    final meta = await _meta(convId);
    await _postChat(
      convId: convId,
      isGroup: isGroup,
      title: (meta?.title.isNotEmpty ?? false)
          ? meta!.title
          : (title.isEmpty ? 'Amigos' : title),
      avatar: meta?.avatar,
      lines: lines,
      payload: _payload(data),
      silent: true,
    );
  }

  Future<void> _markRead(NotificationResponse response) async {
    final data = _decode(response.payload);
    final convId = _convIdOf(data);
    if (convId.isEmpty) return;
    final isGroup = data['type'] == 'groupMessage';
    try {
      final repo = ChatRepository.instance;
      try {
        await repo
            .syncOnce(convId, isGroup)
            .timeout(const Duration(seconds: 10));
      } catch (_) {}
      await repo.markRead(convId, isGroup);
    } catch (_) {}
    await clearConversationNotifications(convId);
  }

  // ── Calls ──────────────────────────────────────────────────────────────────

  /// Someone's photo, or the letter in its place if it does not come within
  /// [wait].
  Future<String?> _pictureOf(
    String uid,
    String name, {
    Duration wait = const Duration(seconds: 5),
  }) async {
    try {
      return await Future(() async {
        final user = uid.isEmpty ? null : await UserCache.instance.get(uid);
        return NotificationArt.picture(user?.profilePic, name);
      }).timeout(wait);
    } catch (_) {
      return NotificationArt.picture(null, name);
    }
  }

  Future<void> _showIncomingCall(Map<String, dynamic> data) async {
    final callId = (data['callId'] ?? '').toString();
    if (callId.isEmpty) return;
    final caller =
        ContactNames.of('${data['callerId'] ?? ''}') ??
        (data['callerName'] ?? 'Someone').toString();
    final isVideo = data['callType'] == 'video';
    final groupName = (data['groupName'] ?? '').toString();
    unawaited(CallService.markRinging(callId));
    // Not for long: it has to ring.
    final photo = await _pictureOf(
      '${data['callerId'] ?? ''}',
      caller,
      wait: const Duration(milliseconds: 900),
    );

    await _local.show(
      id: _callNotificationId(callId),
      title: caller,
      body: groupName.isNotEmpty
          ? 'Incoming ${isVideo ? 'video' : 'voice'} call · $groupName'
          : 'Incoming ${isVideo ? 'video' : 'voice'} call',
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _incomingCallChannel,
          'Incoming calls',
          channelDescription: 'Rings when someone calls you',
          importance: Importance.max,
          priority: Priority.max,
          icon: smallIcon,
          largeIcon: photo == null ? null : FilePathAndroidBitmap(photo),
          category: AndroidNotificationCategory.call,
          fullScreenIntent: true,
          ongoing: true,
          autoCancel: false,
          timeoutAfter: 45000,
          visibility: NotificationVisibility.public,
          color: const Color(0xFF22C55E),
          colorized: true,
          // FLAG_INSISTENT: keep ringing until answered or dismissed.
          additionalFlags: Int32List.fromList(<int>[4]),
          actions: const [
            AndroidNotificationAction(
              'decline_call',
              'Decline',
              titleColor: Color(0xFFEF4444),
              showsUserInterface: false,
              cancelNotification: true,
            ),
            AndroidNotificationAction(
              'answer_call',
              'Answer',
              titleColor: Color(0xFF22C55E),
              showsUserInterface: true,
              cancelNotification: true,
            ),
          ],
        ),
        iOS: const DarwinNotificationDetails(
          interruptionLevel: InterruptionLevel.timeSensitive,
        ),
      ),
      payload: _payload(data),
    );
    // The app may be closed: noted now, or a call nobody answered would
    // never show up in the chat and the Calls tab.
    await _logIncoming(callId);
  }

  Future<void> _logIncoming(String callId) async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('calls')
          .doc(callId)
          .get()
          .timeout(const Duration(seconds: 8));
      final data = doc.data();
      if (data != null) await CallLog.incoming(CallModel.fromMap(data, doc.id));
    } catch (_) {}
  }

  Future<void> _declineCall(NotificationResponse response) async {
    final callId = (_decode(response.payload)['callId'] ?? '').toString();
    if (callId.isEmpty) return;
    unawaited(CallLog.declined(callId));
    try {
      await FirebaseFirestore.instance.collection('calls').doc(callId).update({
        'status': 'declined',
      });
    } catch (_) {}
    await dismissCallNotification(callId);
  }

  Future<void> dismissCallNotification(String callId) async {
    try {
      await _local.cancel(id: _callNotificationId(callId));
    } catch (_) {}
  }

  /// The caller hung up (or someone else answered) before we picked up.
  Future<void> _onCallEnded(Map<String, dynamic> data) async {
    final callId = (data['callId'] ?? '').toString();
    if (callId.isEmpty) return;
    await dismissCallNotification(callId);
    if (data['missed'] == 'true') {
      final callerId = (data['callerId'] ?? '').toString();
      final me = FirebaseAuth.instance.currentUser?.uid;
      if (me != null) await ContactNames.load(me);
      final caller =
          ContactNames.of(callerId) ??
          (data['callerName'] ?? 'Someone').toString();
      final photo = await _pictureOf(callerId, caller);
      await _local.show(
        id: _id('missed_$callId'),
        title: 'Missed call',
        body: '$caller tried to call you',
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _missedCallChannel,
            'Missed calls',
            importance: Importance.high,
            priority: Priority.high,
            icon: smallIcon,
            largeIcon: photo == null ? null : FilePathAndroidBitmap(photo),
            category: AndroidNotificationCategory.missedCall,
            actions: const [
              AndroidNotificationAction(
                'call_back',
                'Call back',
                showsUserInterface: true,
              ),
              AndroidNotificationAction(
                'open_chat',
                'Message',
                showsUserInterface: true,
              ),
            ],
          ),
          iOS: const DarwinNotificationDetails(
            categoryIdentifier: 'missed_call',
          ),
        ),
        payload: jsonEncode({
          'type': 'message',
          'fromUserId': data['callerId'] ?? '',
          'callType': data['callType'] ?? 'voice',
        }),
      );
    }
  }

  // ── Everything else (likes, comments, friend requests…) ────────────────────

  /// The "X wants to be your friend" notification, once the request is
  /// answered in the app (it stayed in the list after Accept).
  Future<void> clearFriendRequest(String fromUserId) async {
    try {
      await _local.cancel(id: _id('friendRequest_${fromUserId}_'));
    } catch (_) {}
  }

  Future<void> _showSocial(Map<String, dynamic> data) async {
    var title = (data['_title'] ?? '').toString();
    var body = (data['_body'] ?? '').toString();
    if (title.isEmpty) return;
    // The server only knows the name people chose: the one they have in
    // the contacts goes in its place.
    final from = (data['fromUserId'] ?? '').toString();
    final contact = ContactNames.of(from);
    if (contact != null) {
      final user = await UserCache.instance
          .get(from)
          .timeout(const Duration(seconds: 6), onTimeout: () => null)
          .catchError((Object _) => null);
      final chosen = user?.profileName ?? '';
      if (chosen.isNotEmpty) {
        title = title.replaceFirst(chosen, contact);
        body = body.replaceFirst(chosen, contact);
      }
    }
    final type = (data['type'] ?? '').toString();

    final channel =
        _channels[type] ?? (_socialChannel, 'Other', 'Everything else');
    final urgent = _important.contains(channel.$1);
    // Who it is about (a security alert is about nobody).
    String? photo;
    if (from.isNotEmpty && type != 'login_alert') {
      final user = await UserCache.instance
          .get(from)
          .timeout(const Duration(seconds: 6), onTimeout: () => null)
          .catchError((Object _) => null);
      photo = await _pictureOf(
        from,
        user?.name ?? contact ?? (data['senderName'] ?? '').toString(),
      );
    }
    await _local.show(
      id: _id('${type}_${data['fromUserId'] ?? ''}_${data['postId'] ?? ''}'),
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          channel.$1,
          channel.$2,
          channelDescription: channel.$3,
          importance: urgent ? Importance.high : Importance.defaultImportance,
          priority: urgent ? Priority.high : Priority.defaultPriority,
          icon: smallIcon,
          largeIcon: photo == null ? null : FilePathAndroidBitmap(photo),
          color: const Color(0xFF6C63FF),
          styleInformation: BigTextStyleInformation(body),
        ),
        iOS: const DarwinNotificationDetails(),
      ),
      payload: _payload(data),
    );
  }

  // ── Navigation from a tap ──────────────────────────────────────────────────

  /// Opens the chat a message came from, out of a call that fills the
  /// screen (which goes on, small).
  Future<void> openChat(Map<String, dynamic> data) async {
    // A call answered over the lock screen must not uncover the chats.
    if (await PipService.isPhoneLocked()) {
      await PipService.moveToBackground();
      return;
    }
    CallSession.instance.minimize();
    if (_convIdOf(data) != currentOpenChatId) {
      _navigate(data);
      return;
    }
    // It was open under the call, perhaps below another page.
    navigatorKey.currentState?.popUntil(
      (route) =>
          route.isFirst ||
          route.settings.name == AppRoutes.chat ||
          route.settings.name == AppRoutes.groupChat,
    );
  }

  void _navigate(Map<String, dynamic> data) {
    final navigator = navigatorKey.currentState;
    if (navigator == null || FirebaseAuth.instance.currentUser == null) {
      _pendingNavigation = data;
      return;
    }

    final type = (data['type'] ?? '').toString();
    final fromUserId = (data['fromUserId'] ?? '').toString();
    final groupId = (data['groupId'] ?? '').toString();
    final postId = (data['postId'] ?? '').toString();

    switch (type) {
      case 'reminder':
        // A message reminder: the chat, scrolled to that message.
        final messageId = (data['messageId'] ?? '').toString();
        if (groupId.isNotEmpty) {
          navigator.pushNamedAndRemoveUntil(
            AppRoutes.groupChat,
            (route) => route.isFirst,
            arguments: {'groupId': groupId, 'scrollToMessageId': messageId},
          );
        } else if (fromUserId.isNotEmpty) {
          navigator.pushNamedAndRemoveUntil(
            AppRoutes.chat,
            (route) => route.isFirst,
            arguments: {'otherUid': fromUserId, 'scrollToMessageId': messageId},
          );
        }
      case 'message':
        if (fromUserId.isNotEmpty) {
          navigator.pushNamedAndRemoveUntil(
            AppRoutes.chat,
            (route) => route.isFirst,
            arguments: fromUserId,
          );
        }
      case 'groupMessage':
      case 'groupAdded':
        if (groupId.isNotEmpty) {
          navigator.pushNamedAndRemoveUntil(
            AppRoutes.groupChat,
            (route) => route.isFirst,
            arguments: groupId,
          );
        }
      case 'like':
      case 'comment':
        if (postId.isNotEmpty) {
          navigator.pushNamed(AppRoutes.postDetails, arguments: postId);
        }
      case 'newStory':
        if (postId.isNotEmpty) {
          navigator.pushNamed(AppRoutes.postDetails, arguments: postId);
        } else if (fromUserId.isNotEmpty) {
          navigator.pushNamed(
            AppRoutes.otherUserProfile,
            arguments: fromUserId,
          );
        }
      case 'friendRequest':
        navigator.pushNamed(AppRoutes.friendRequest);
      case 'friendRequestAccepted':
        if (fromUserId.isNotEmpty) {
          navigator.pushNamed(
            AppRoutes.otherUserProfile,
            arguments: fromUserId,
          );
        }
      case 'incoming_call':
        // The call screen is presented by the main screen's call listener.
        break;
    }
  }

  // ── Tokens ─────────────────────────────────────────────────────────────────

  Future<String?> getToken() async {
    try {
      return await _fcm.getToken();
    } catch (_) {
      return null;
    }
  }

  /// Keeps exactly one refresh listener, however often it is registered.
  void onTokenRefresh(void Function(String token) callback) {
    _tokenSub?.cancel();
    _tokenSub = _fcm.onTokenRefresh.listen(callback, onError: (_) {});
  }

  Future<void> cancelAll() async {
    try {
      await _local.cancelAll();
    } catch (_) {}
  }
}
