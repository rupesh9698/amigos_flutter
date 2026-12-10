import 'dart:async';
import 'package:flutter/services.dart';
import 'screens/chat/locked_chats_screen.dart';
import 'dart:io';

import 'services/app_lock.dart';
import 'services/local_db.dart';
import 'screens/splash/splash_screen.dart';
import 'screens/onboarding/onboarding_screen.dart';
import 'screens/chat/global_search_screen.dart';
import 'screens/chat/archived_chats_screen.dart';
import 'screens/settings/settings_screen.dart';
import 'services/app_settings.dart';
import 'services/call_session.dart';
import 'services/contact_names.dart';
import 'services/contacts_service.dart';
import 'services/relationships.dart';
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'config/app_routes.dart';
import 'config/app_colors.dart';
import 'l10n/l10n.dart';
import 'config/app_theme.dart';
import 'firebase_options.dart';
import 'providers/auth_provider.dart';
import 'screens/auth/information_screen.dart';
import 'screens/auth/login_screen.dart';
import 'screens/auth/otp_screen.dart';
import 'screens/chat/chat_screen.dart';
import 'screens/chat/starred_messages_screen.dart';
import 'screens/friend/friend_request_screen.dart';
import 'screens/group/group_chat_screen.dart';
import 'screens/group/group_create_screen.dart';
import 'screens/group/group_edit_screen.dart';
import 'screens/group/group_info_screen.dart';
import 'screens/group/group_members_add_screen.dart';
import 'screens/main/main_screen.dart';
import 'screens/notification/notification_screen.dart';
import 'screens/post/add_post_screen.dart';
import 'screens/post/story_details_screen.dart';
import 'screens/post/post_liked_by_screen.dart';
import 'screens/profile/other_user_profile_screen.dart';
import 'screens/settings/chat_backup_screen.dart';
import 'services/firestore_service.dart';
import 'services/notification_service.dart';
import 'services/telemetry.dart';
import 'services/two_pane.dart';
import 'widgets/call/call_host.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Draw behind the system bars on every Android version (the default from
  // Android 15); screens pad themselves for the status and navigation bars.
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));

  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  // Crash reports and anonymous usage counts (can be turned off).
  await Telemetry.init();

  // Offline persistence with a bounded cache. (Unlimited made the on-disk
  // cache grow forever and slowed every query on older phones; chat history
  // now lives in the app's own database anyway.)
  FirebaseFirestore.instance.settings = const Settings(
    persistenceEnabled: true,
    cacheSizeBytes: 100 * 1024 * 1024,
  );

  FirebaseStorage.instance.setMaxUploadRetryTime(const Duration(seconds: 30));
  FirebaseStorage.instance.setMaxDownloadRetryTime(const Duration(seconds: 30));

  // Keep decoded images from eating the RAM of low-end devices.
  PaintingBinding.instance.imageCache
    ..maximumSize = 200
    ..maximumSizeBytes = 80 * 1024 * 1024;

  try {
    await FirebaseAppCheck.instance.activate(
      providerAndroid: kDebugMode
          ? const AndroidDebugProvider()
          : const AndroidPlayIntegrityProvider(),
      providerApple: kDebugMode
          ? const AppleDebugProvider()
          : const AppleDeviceCheckProvider(),
    );
  } catch (e) {
    debugPrint('App Check activation failed: $e');
  }

  // Sets up channels and handlers only — permission is requested later, from
  // the UI, so the first frame is never blocked behind a system dialog.
  try {
    await NotificationService.instance.initialize();
  } catch (e) {
    debugPrint('Notification init failed: $e');
  }

  await AppSettings.instance.load();

  // Who my friends are, from the first moment someone is signed in (also
  // when a notification or a share opens the app straight on a screen).
  FirebaseAuth.instance.authStateChanges().listen((user) {
    if (user != null) {
      Relationships.start(user.uid);
      ContactsService.instance.start(user.uid);
    } else {
      ContactsService.instance.stop();
    }
  });

  TwoPane.routes = appRoutes;
  runApp(const AmigosApp());
}

/// Every named page of the app (also used by the tablet chat pane).
final Map<String, WidgetBuilder> appRoutes = {
  AppRoutes.login: (_) => const LoginScreen(),
  AppRoutes.otp: (_) => const OtpScreen(),
  AppRoutes.information: (_) => const InformationScreen(),
  AppRoutes.main: (_) => const MainScreen(),
  AppRoutes.notification: (_) => const NotificationScreen(),
  AppRoutes.addPost: (_) => const AddPostScreen(),
  AppRoutes.friendRequest: (_) => const FriendRequestScreen(),
  AppRoutes.otherUserProfile: (_) => const OtherUserProfileScreen(),
  AppRoutes.postDetails: (_) => const StoryDetailsScreen(),
  AppRoutes.postLikedBy: (_) => const PostLikedByScreen(),
  AppRoutes.chat: (_) => const ChatScreen(),
  AppRoutes.groupCreate: (_) => const GroupCreateScreen(),
  AppRoutes.groupChat: (_) => const GroupChatScreen(),
  AppRoutes.groupInfo: (_) => const GroupInfoScreen(),
  AppRoutes.groupEdit: (_) => const GroupEditScreen(),
  AppRoutes.groupMembersAdd: (_) => const GroupMembersAddScreen(),
  AppRoutes.starredMessages: (_) => const StarredMessagesScreen(),
  AppRoutes.chatBackup: (_) => const ChatBackupScreen(),
  AppRoutes.settings: (_) => const SettingsScreen(),
  AppRoutes.archived: (_) => const ArchivedChatsScreen(),
  AppRoutes.lockedChats: (_) => const LockedChatsScreen(),
  AppRoutes.globalSearch: (_) => const GlobalSearchScreen(),
};

class AmigosApp extends StatefulWidget {
  const AmigosApp({super.key});

  @override
  State<AmigosApp> createState() => _AmigosAppState();
}

class _AmigosAppState extends State<AmigosApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    AppColors.dark = _wantsDark;
    WidgetsBinding.instance.addObserver(this);
    AppSettings.instance.addListener(_applyLook);
    ContactNames.revision.addListener(_rebuildAll);
  }

  @override
  void dispose() {
    AppSettings.instance.removeListener(_applyLook);
    ContactNames.revision.removeListener(_rebuildAll);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool get _wantsDark => switch (AppSettings.instance.themeMode) {
    ThemeMode.dark => true,
    ThemeMode.light => false,
    ThemeMode.system =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness ==
          Brightness.dark,
  };

  String _lang = L10n.lang;

  @override
  void didChangePlatformBrightness() => _applyLook();

  @override
  void didChangeLocales(List<Locale>? locales) {
    L10n.use(AppSettings.instance.language);
    _applyLook();
  }

  /// Theme colours are read directly by the screens, so when the look changes
  /// every widget is asked to rebuild (state and navigation are kept).
  void _applyLook() {
    final dark = _wantsDark;
    if (!mounted || (dark == AppColors.dark && L10n.lang == _lang)) return;
    _lang = L10n.lang;
    setState(() => AppColors.dark = dark);
    _rebuildAll();
  }

  /// Also when someone's name in the contacts changed: names, too, are read
  /// as the screens draw.
  void _rebuildAll() {
    if (!mounted) return;
    void visit(Element element) {
      element.markNeedsBuild();
      element.visitChildren(visit);
    }

    (context as Element).visitChildren(visit);
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProvider<AppSettings>.value(value: AppSettings.instance),
      ],
      child: MaterialApp(
        title: 'Amigos',
        debugShowCheckedModeBanner: false,
        navigatorKey: NotificationService.navigatorKey,
        navigatorObservers: [Telemetry.observer, CallSession.instance.observer],
        theme: AppTheme.current,
        // App lock covers every screen, whichever route is on top.
        builder: (context, child) => AppLockGate(
          child: CallHost(child: child ?? const SizedBox.shrink()),
        ),
        home: const AuthWrapper(),
        routes: appRoutes,
      ),
    );
  }
}

class AuthWrapper extends StatefulWidget {
  const AuthWrapper({super.key});

  @override
  State<AuthWrapper> createState() => _AuthWrapperState();
}

class _AuthWrapperState extends State<AuthWrapper> {
  // The profile check is cached per user. Building a new Future on every
  // rebuild (as before) re-queried Firestore and flashed a spinner each time
  // the auth provider notified.
  String? _profileUid;
  Future<bool>? _profileFuture;
  String? _tokenSavedFor;

  // Let the animated splash play once before anything replaces it.
  bool _splashDone = false;

  @override
  void initState() {
    super.initState();
    Future.delayed(SplashScreen.minimum, () {
      if (mounted) setState(() => _splashDone = true);
    });
  }

  Future<bool> _profileFor(AuthProvider auth, String uid) {
    if (_profileUid != uid || _profileFuture == null) {
      _profileUid = uid;
      _profileFuture = () async {
        // This phone already holds the account's chats: it was set up here,
        // so no profile setup screen even when the network is down.
        try {
          if (File(await LocalDb.pathFor(uid)).existsSync()) return true;
          return await auth.checkProfileComplete();
        } catch (_) {
          return false;
        }
      }();
    }
    return _profileFuture!;
  }

  Future<void> _saveFcmToken(String uid) async {
    if (_tokenSavedFor == uid) return;
    _tokenSavedFor = uid;
    try {
      final token = await NotificationService.instance.getToken();
      if (token != null) await FirestoreService().updateFcmToken(uid, token);
      NotificationService.instance.onTokenRefresh((newToken) {
        FirestoreService().updateFcmToken(uid, newToken).catchError((_) {});
      });
    } catch (e) {
      _tokenSavedFor = null; // retry on the next rebuild
      debugPrint('Failed to save FCM token: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final settings = context.watch<AppSettings>();
    final user = auth.currentUser;

    Widget child;
    if (auth.status == AuthStatus.initial || !_splashDone) {
      child = const SplashScreen(key: ValueKey('splash'));
    } else if (user != null && !auth.holdRouting) {
      _saveFcmToken(user.uid);
      child = FutureBuilder<bool>(
        key: ValueKey('home_${user.uid}'),
        future: _profileFor(auth, user.uid),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const SplashScreen();
          }
          return snapshot.data == true
              ? const MainScreen()
              : const InformationScreen();
        },
      );
    } else {
      _profileUid = null;
      _profileFuture = null;
      _tokenSavedFor = null;
      // First launch: a short tour before the login screen.
      child = settings.onboardingDone
          ? const LoginScreen(key: ValueKey('login'))
          : const OnboardingScreen(key: ValueKey('onboarding'));
    }

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 380),
      child: child,
    );
  }
}
