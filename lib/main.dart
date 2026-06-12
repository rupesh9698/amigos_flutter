import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart' hide AuthProvider;
import 'package:provider/provider.dart';
import 'firebase_options.dart';
import 'config/app_theme.dart';
import 'config/app_routes.dart';
import 'providers/auth_provider.dart';
import 'screens/auth/login_screen.dart';
import 'screens/auth/information_screen.dart';
import 'screens/main/main_screen.dart';
import 'screens/notification/notification_screen.dart';
import 'screens/post/add_post_screen.dart';
import 'screens/friend/friend_request_screen.dart';
import 'screens/profile/other_user_profile_screen.dart';
import 'screens/post/post_details_screen.dart';
import 'screens/post/post_liked_by_screen.dart';
import 'screens/chat/chat_screen.dart';
import 'services/notification_service.dart';
import 'services/firestore_service.dart';
import 'screens/group/group_create_screen.dart';
import 'screens/group/group_chat_screen.dart';
import 'screens/group/group_info_screen.dart';
import 'screens/group/group_edit_screen.dart';
import 'screens/group/group_members_add_screen.dart';
import 'package:permission_handler/permission_handler.dart';
import 'screens/auth/otp_screen.dart';
import 'package:sms_autofill/sms_autofill.dart';
import 'package:flutter/foundation.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'screens/story/add_story_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  // ── Enable offline persistence ─────────────────────────────────────────
  FirebaseFirestore.instance.settings = const Settings(
    persistenceEnabled: true,
    cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
  );

  // Enable Firebase Storage caching
  FirebaseStorage.instance.setMaxUploadRetryTime(const Duration(seconds: 30));
  FirebaseStorage.instance.setMaxDownloadRetryTime(const Duration(seconds: 30));

  if (kDebugMode) {
    await FirebaseAuth.instance.setSettings(
      appVerificationDisabledForTesting: true,
    );
  }

  await NotificationService.instance.initialize();

  await FirebaseAppCheck.instance.activate(
    androidProvider: AndroidProvider.playIntegrity,
  );

  await FirebaseAppCheck.instance.activate(
    androidProvider: AndroidProvider.debug,
  );

  runApp(const AmigosApp());
}

class AmigosApp extends StatelessWidget {
  const AmigosApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [ChangeNotifierProvider(create: (_) => AuthProvider())],
      child: MaterialApp(
        title: 'Amigos',
        debugShowCheckedModeBanner: false,
        navigatorKey: NotificationService.navigatorKey,
        theme: AppTheme.lightTheme,
        home: const AuthWrapper(),
        routes: {
          AppRoutes.login: (_) => const LoginScreen(),
          AppRoutes.otp: (_) => const OtpScreen(),
          AppRoutes.information: (_) => const InformationScreen(),
          AppRoutes.main: (_) => const MainScreen(),
          AppRoutes.notification: (_) => const NotificationScreen(),
          AppRoutes.addPost: (_) => const AddPostScreen(),
          AppRoutes.friendRequest: (_) => const FriendRequestScreen(),
          AppRoutes.otherUserProfile: (_) => const OtherUserProfileScreen(),
          AppRoutes.postDetails: (_) => const PostDetailsScreen(),
          AppRoutes.postLikedBy: (_) => const PostLikedByScreen(),
          AppRoutes.chat: (_) => const ChatScreen(),
          AppRoutes.groupCreate: (_) => const GroupCreateScreen(),
          AppRoutes.groupChat: (_) => const GroupChatScreen(),
          AppRoutes.groupInfo: (_) => const GroupInfoScreen(),
          AppRoutes.groupEdit: (_) => const GroupEditScreen(),
          AppRoutes.groupMembersAdd: (_) => const GroupMembersAddScreen(),
          AppRoutes.addStory: (_) => const AddStoryScreen(),
        },
      ),
    );
  }
}

class AuthWrapper extends StatefulWidget {
  const AuthWrapper({super.key});

  @override
  State<AuthWrapper> createState() => _AuthWrapperState();
}

class _AuthWrapperState extends State<AuthWrapper> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);

    _getAppSignature();

    // Request notification permission on first launch
    _requestNotificationPermission();
  }

  Future<void> _getAppSignature() async {
    final hash = await SmsAutoFill().getAppSignature;
    debugPrint('APP HASH: $hash');
  }

  Future<void> _requestNotificationPermission() async {
    await Permission.notification.request();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    debugPrint("AppLifecycleState changed to: $state");

    // ... existing online status code (e.g. updating Firestore online status) ...

    NotificationService.instance.setAppForeground(
      state == AppLifecycleState.resumed,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final authProvider = context.watch<AuthProvider>();

    if (authProvider.status == AuthStatus.initial) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (authProvider.status == AuthStatus.authenticated) {
      // Save FCM token every time user is confirmed authenticated
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _saveFcmToken();
      });

      return FutureBuilder<bool>(
        future: authProvider.checkProfileComplete(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          }
          if (snapshot.data == true) {
            return const MainScreen();
          } else {
            return const InformationScreen();
          }
        },
      );
    }

    return const LoginScreen();
  }

  Future<void> _saveFcmToken() async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return;

      final token = await NotificationService.instance.getToken();
      if (token == null) return;

      await FirestoreService().updateFcmToken(user.uid, token);
      debugPrint('FCM token saved: $token');

      // Listen for token refreshes
      NotificationService.instance.onTokenRefresh((newToken) {
        FirestoreService().updateFcmToken(user.uid, newToken);
      });
    } catch (e) {
      debugPrint('Failed to save FCM token: $e');
    }
  }
}
