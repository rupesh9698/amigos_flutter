import 'package:amigos/config/app_routes.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import '../../firebase_options.dart';
import 'dart:convert';
import 'encryption_service.dart';
import 'dart:io';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:http/http.dart' as http;
import '../screens/call/active_call_screen.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

// Top-level handler for background messages (must be top-level function)
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  final user = FirebaseAuth.instance.currentUser;
  if (user == null) return;

  // Build a synthetic notification from data fields
  await NotificationService.instance._showFromData(message.data);
}

@pragma('vm:entry-point')
void _backgroundNotificationHandler(NotificationResponse response) {
  // Run async work in a zone
  WidgetsFlutterBinding.ensureInitialized();
  Future(() async {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }
    if (response.actionId == 'reply') {
      await NotificationService.instance._handleDirectReply(response);
    } else if (response.actionId == 'end_call') {
      NotificationService.instance._handleCallAction('end');
    }
  });
}

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  final FirebaseMessaging _fcm = FirebaseMessaging.instance;
  final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  // Track currently open chat — set this when ChatScreen opens/closes
  String? currentOpenChatId;

  Future<void> initialize() async {
    await _fcm.requestPermission(alert: true, badge: true, sound: true);

    // Android 13+ notification permission
    if (Platform.isAndroid) {
      final androidInfo = await DeviceInfoPlugin().androidInfo;
      if (androidInfo.version.sdkInt >= 33) {
        await Permission.notification.request();
      }
    }

    const androidSettings = AndroidInitializationSettings(
      '@mipmap/ic_launcher',
    );
    await _localNotifications.initialize(
      InitializationSettings(android: androidSettings),
      onDidReceiveNotificationResponse: (NotificationResponse response) {
        switch (response.actionId) {
          case 'reply':
            _handleDirectReply(response);
            break;
          case 'mute_call':
            _handleCallAction('mute');
            break;
          case 'speaker_call':
            _handleCallAction('speaker');
            break;
          case 'end_call':
            _handleCallAction('end');
            break;
          default:
            _onNotificationTap(response);
        }
      },
      onDidReceiveBackgroundNotificationResponse:
          _backgroundNotificationHandler,
    );

    // Create all needed channels
    final androidPlugin = _localNotifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();

    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'amigos_channel',
        'Amigos Notifications',
        description: 'Chat and social notifications',
        importance: Importance.high,
        enableVibration: true,
        playSound: true,
      ),
    );

    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'call_channel',
        'Call Controls',
        description: 'Active call notification',
        importance: Importance.high,
        enableVibration: false,
      ),
    );

    // Set FCM foreground presentation
    await _fcm.setForegroundNotificationPresentationOptions(
      alert: true,
      badge: true,
      sound: true,
    );

    FirebaseMessaging.onMessage.listen(_handleForegroundMessage);
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    FirebaseMessaging.onMessageOpenedApp.listen(_handleNotificationTap);
  }

  Future<void> _handleForegroundMessage(RemoteMessage message) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    final chatId = message.data['chatId'] ?? '';
    final groupId = message.data['groupId'] ?? '';
    final openId = currentOpenChatId;
    if (openId != null && (openId == chatId || openId == groupId)) return;

    await _showFromData(message.data);
  }

  Future<void> _showFromData(Map<String, dynamic> data) async {
    final title = data['_title'] ?? '';
    final body = data['_body'] ?? '';
    final imageUrl = data['_imageUrl'] ?? '';
    if (title.isEmpty) return;

    final type = data['type'] ?? '';
    final fromUserId = data['fromUserId'] ?? '';
    final chatId = data['chatId'] ?? data['groupId'] ?? '';
    final isChat = type == 'message' || type == 'groupMessage';
    final notifId = '${fromUserId}_$type'.hashCode.abs() % 100000;

    BigPictureStyleInformation? bigPicture;
    if (imageUrl.isNotEmpty) {
      try {
        final response = await http
            .get(Uri.parse(imageUrl))
            .timeout(const Duration(seconds: 5));
        if (response.statusCode == 200) {
          bigPicture = BigPictureStyleInformation(
            ByteArrayAndroidBitmap(response.bodyBytes),
            contentTitle: title,
            summaryText: body,
          );
        }
      } catch (_) {}
    }

    final androidDetails = AndroidNotificationDetails(
      'amigos_channel',
      'Amigos Notifications',
      importance: Importance.high,
      priority: Priority.high,
      icon: '@mipmap/ic_launcher',
      groupKey: chatId.isNotEmpty ? 'chat_$chatId' : null,
      tag: fromUserId,
      styleInformation: bigPicture,
      actions: isChat
          ? [
              const AndroidNotificationAction(
                'reply',
                'Reply',
                inputs: [
                  AndroidNotificationActionInput(label: 'Type a message...'),
                ],
                showsUserInterface: false,
                cancelNotification: false,
              ),
            ]
          : null,
    );

    _localNotifications.show(
      notifId,
      title,
      body,
      NotificationDetails(android: androidDetails),
      payload: _buildPayload(data),
    );
  }

  Future<void> showLocalNotification(RemoteMessage message) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    final notification = message.notification;
    if (notification == null) return;

    final type = message.data['type'] ?? '';
    final fromUserId = message.data['fromUserId'] ?? '';
    final chatId = message.data['chatId'] ?? message.data['groupId'] ?? '';
    final isChat = type == 'message' || type == 'groupMessage';

    final notifId = '${fromUserId}_$type'.hashCode.abs() % 100000;

    // Download image for notification if available
    BigPictureStyleInformation? bigPicture;
    final imageUrl = message.notification?.android?.imageUrl ?? '';
    if (imageUrl.isNotEmpty) {
      try {
        final response = await http
            .get(Uri.parse(imageUrl))
            .timeout(const Duration(seconds: 5));
        if (response.statusCode == 200) {
          bigPicture = BigPictureStyleInformation(
            ByteArrayAndroidBitmap(response.bodyBytes),
            contentTitle: notification.title,
            summaryText: notification.body,
          );
        }
      } catch (_) {}
    }

    final androidDetails = AndroidNotificationDetails(
      'amigos_channel',
      'Amigos Notifications',
      importance: Importance.high,
      priority: Priority.high,
      icon: '@mipmap/ic_launcher',
      groupKey: chatId.isNotEmpty ? 'chat_$chatId' : null,
      tag: fromUserId,
      styleInformation: bigPicture,
      actions: isChat
          ? [
              const AndroidNotificationAction(
                'reply',
                'Reply',
                inputs: [
                  AndroidNotificationActionInput(label: 'Type a message...'),
                ],
                showsUserInterface: false,
                cancelNotification: false,
              ),
            ]
          : null,
    );

    _localNotifications.show(
      notifId,
      notification.title,
      notification.body,
      NotificationDetails(android: androidDetails),
      payload: _buildPayload(message.data),
    );
  }

  Future<void> _handleDirectReply(NotificationResponse response) async {
    final replyText = response.input?.trim();
    if (replyText == null || replyText.isEmpty) return;
    final payload = response.payload;
    if (payload == null || payload.isEmpty) return;

    debugPrint('=== Reply: starting ===');

    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(
            options: DefaultFirebaseOptions.currentPlatform);
      }

      final currentUser = FirebaseAuth.instance.currentUser;
      if (currentUser == null) {
        debugPrint('Reply: ABORT — no user');
        return;
      }

      // Force token refresh to ensure Firestore auth works
      await currentUser.getIdToken(true);
      debugPrint('Reply: token refreshed, uid=${currentUser.uid}');

      final myUid = currentUser.uid;
      final data = jsonDecode(payload) as Map<String, dynamic>;
      final type = data['type'] ?? '';
      final fromUserId = data['fromUserId'] ?? '';
      final payloadChatId = data['chatId'] ?? '';
      final groupId = data['groupId'] ?? '';

      debugPrint('Reply: type=$type from=$fromUserId chatId=$payloadChatId');

      final db = FirebaseFirestore.instance;

      if (type == 'message' && fromUserId.isNotEmpty) {
        // ── Use chatId from payload directly ──────────────────────────
        String chatId = payloadChatId;
        if (chatId.isEmpty) {
          final found = await _findChatId(db, myUid, fromUserId);
          if (found == null) {
            debugPrint('Reply: ABORT — chat not found');
            return;
          }
          chatId = found;
        }
        debugPrint('Reply: chatId=$chatId');

        final chatKey = EncryptionService.deriveChatKey(myUid, fromUserId);
        final encrypted = EncryptionService.encrypt(replyText, chatKey);

        // Write message first
        final msgRef = await db
            .collection('messages')
            .doc(chatId)
            .collection('msgs')
            .add({
          'senderId': myUid,
          'content': encrypted,
          'type': 'text',
          'timestamp': FieldValue.serverTimestamp(),
          'isRead': false,
        });
        debugPrint('Reply: message written: ${msgRef.id}');

        // Update chat metadata (separate update, not set+merge)
        await db.collection('chats').doc(chatId).update({
          'lastMessage': encrypted,
          'lastMessageTime': FieldValue.serverTimestamp(),
          'lastMessageSenderId': myUid,
          'unreadCount.$fromUserId': FieldValue.increment(1),
        });
        debugPrint('Reply: chat updated');

      } else if (type == 'groupMessage' && groupId.isNotEmpty) {
        final groupDoc = await db.collection('groups').doc(groupId).get();
        if (!groupDoc.exists) {
          debugPrint('Reply: ABORT — group not found');
          return;
        }
        final members =
        List<String>.from(groupDoc.data()?['members'] ?? []);
        final groupKey = EncryptionService.deriveGroupKey(groupId);
        final encrypted = EncryptionService.encrypt(replyText, groupKey);

        final msgRef = await db
            .collection('groupMessages')
            .doc(groupId)
            .collection('msgs')
            .add({
          'senderId': myUid,
          'content': encrypted,
          'type': 'text',
          'timestamp': FieldValue.serverTimestamp(),
          'isRead': false,
        });
        debugPrint('Reply: group message written: ${msgRef.id}');

        final unread = <String, dynamic>{};
        for (final uid in members) {
          if (uid != myUid) unread['unreadCount.$uid'] = FieldValue.increment(1);
        }

        await db.collection('groups').doc(groupId).update({
          'lastMessage': encrypted,
          'lastMessageTime': FieldValue.serverTimestamp(),
          'lastMessageSenderId': myUid,
          ...unread,
        });
        debugPrint('Reply: group updated');
      }

      final notifId = '${fromUserId}_$type'.hashCode.abs() % 100000;
      await _localNotifications.cancel(notifId);
      debugPrint('=== Reply: SUCCESS ===');

    } catch (e, st) {
      debugPrint('=== Reply: FAILED: $e ===\n$st');
    }
  }

  Future<String?> _findChatId(
    FirebaseFirestore db,
    String uid1,
    String uid2,
  ) async {
    try {
      final snap = await db
          .collection('chats')
          .where('participants', arrayContains: uid1)
          .get();

      for (final doc in snap.docs) {
        final parts = List<String>.from(doc.data()['participants'] ?? []);
        if (parts.contains(uid2)) {
          debugPrint('Reply: chat found: ${doc.id}');
          return doc.id;
        }
      }
      debugPrint('Reply: no chat found between $uid1 and $uid2');
      return null;
    } catch (e) {
      debugPrint('Reply: _findChatId error: $e');
      return null;
    }
  }

  String _buildPayload(Map<String, dynamic> data) {
    // Encode all needed navigation data as JSON
    return jsonEncode({
      'type': data['type'] ?? '',
      'chatId': data['chatId'] ?? '',
      'groupId': data['groupId'] ?? '',
      'fromUserId': data['fromUserId'] ?? '',
      'postId': data['postId'] ?? '',
      'callId': data['callId'] ?? '',
    });
  }

  void _onNotificationTap(NotificationResponse response) {
    final payload = response.payload;
    if (payload == null || payload.isEmpty) return;

    try {
      final data = jsonDecode(payload) as Map<String, dynamic>;
      _handleNavigation(data);
    } catch (_) {}
  }

  void _handleNotificationTap(RemoteMessage message) {
    _handleNavigation(message.data);
  }

  void _handleNavigation(Map<String, dynamic> data) {
    final context = navigatorKey.currentContext;
    if (context == null) return;

    final type = data['type'] ?? '';
    final fromUserId = data['fromUserId'] ?? '';
    final groupId = data['groupId'] ?? '';
    final postId = data['postId'] ?? '';

    switch (type) {
      case 'message':
        if (fromUserId.isNotEmpty) {
          Navigator.pushNamedAndRemoveUntil(
            context,
            AppRoutes.chat,
            (route) => route.isFirst,
            arguments: fromUserId,
          );
        }
        break;

      case 'groupMessage':
        if (groupId.isNotEmpty) {
          Navigator.pushNamedAndRemoveUntil(
            context,
            AppRoutes.groupChat,
            (route) => route.isFirst,
            arguments: groupId,
          );
        }
        break;

      case 'like':
      case 'comment':
        if (postId.isNotEmpty) {
          Navigator.pushNamed(
            context,
            AppRoutes.postDetails,
            arguments: postId,
          );
        }
        break;

      case 'newPost':
        if (fromUserId.isNotEmpty) {
          Navigator.pushNamed(
            context,
            AppRoutes.otherUserProfile,
            arguments: fromUserId,
          );
        }
        break;

      case 'friendRequest':
        Navigator.pushNamed(context, AppRoutes.friendRequest);
        break;

      case 'friendRequestAccepted':
        if (fromUserId.isNotEmpty) {
          Navigator.pushNamed(
            context,
            AppRoutes.otherUserProfile,
            arguments: fromUserId,
          );
        }
        break;

      case 'incoming_call':
        // Call screen handled by stream — just bring to foreground
        break;
    }
  }

  void _handleCallAction(String action) {
    final callScreen = ActiveCallScreenState.activeInstance;
    if (callScreen == null) return;

    switch (action) {
      case 'mute':
        callScreen.toggleMute();
        break;
      case 'speaker':
        callScreen.toggleSpeaker();
        break;
      case 'end':
        callScreen.handleEnd();
        break;
    }
  }

  Future<void> dismissChatNotification({
    required String fromUserId,
    required String type,
  }) async {
    final notifId = '${fromUserId}_$type'.hashCode.abs() % 100000;
    await _localNotifications.cancel(notifId);
  }

  void setAppForeground(bool inForeground) {}

  /// Get and return FCM token
  Future<String?> getToken() async {
    return await _fcm.getToken();
  }

  /// Listen for token refreshes and update Firestore
  void onTokenRefresh(Function(String token) callback) {
    _fcm.onTokenRefresh.listen(callback);
  }
}
