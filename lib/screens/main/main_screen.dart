import '../../services/accounts_service.dart';
import '../../services/two_pane.dart';
import '../../widgets/common/network_banner.dart';
import '../friend/nearby_screen.dart';
import '../shared/scan_qr_screen.dart';
import '../../widgets/common/qr_sheet.dart';
import '../../services/call_links.dart';
import '../../services/deep_links.dart';
import '../../widgets/chat/mini_voice_player.dart';
import '../../services/live_location_service.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import '../../providers/auth_provider.dart' as ap;
import '../../services/session_service.dart';
import '../../widgets/common/restore_progress.dart';
import 'package:amigos/l10n/l10n.dart';
import '../../services/call_log.dart';
import 'fragments/calls_fragment.dart';
import '../../services/photo_migration.dart';
import '../../services/relationships.dart';
import '../../services/app_settings.dart';
import 'dart:async';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../config/app_colors.dart';
import '../../config/system_bars.dart';
import '../../config/app_routes.dart';
import '../../models/call_model.dart';
import '../../models/chat_model.dart';
import '../../models/group_model.dart';
import '../../models/user_model.dart';
import '../../services/backup_service.dart';
import '../../services/call_service.dart';
import '../../services/chat_repository.dart';
import '../shared/share_target_screen.dart';
import '../../services/firestore_service.dart';
import '../../services/local_db.dart';
import '../../services/notification_service.dart';
import '../../services/update_service.dart';
import '../../services/user_cache.dart';
import '../../services/username_service.dart';
import '../../widgets/common/animations.dart';
import '../../widgets/common/curved_nav_bar.dart';
import '../../services/call_session.dart';
import '../../widgets/call/call_host.dart';
import '../../widgets/common/update_banner.dart';
import '../call/incoming_call_screen.dart';
import 'fragments/chat_fragment.dart';
import 'fragments/home_fragment.dart';
import 'fragments/profile_fragment.dart';
import 'fragments/users_fragment.dart';

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  // Tab order: People, Profile, Chats (with groups), Home, Calls.
  static const int _peopleTab = 0;
  static const int _profileTab = 1;
  static const int _chatsTab = 2;
  static const int _homeTab = 3;
  static const int _callsTab = 4;
  static const int _tabCount = 5;

  String _title(int tab) => switch (tab) {
    _peopleTab => 'People'.tr,
    _profileTab => 'Profile'.tr,
    _chatsTab => 'Chats'.tr,
    _callsTab => 'Calls'.tr,
    _ => 'Story'.tr,
  };

  final FirestoreService _firestoreService = FirestoreService();
  final GlobalKey<ChatFragmentState> _chatFragmentKey =
      GlobalKey<ChatFragmentState>();

  final GlobalKey<CallsFragmentState> _callsKey =
      GlobalKey<CallsFragmentState>();

  int _currentIndex = _chatsTab;

  /// Pages are swiped between; each is built the first time it is reached
  /// and then kept alive, so launch only pays for the tab on screen.
  final PageController _pages = PageController(initialPage: _chatsTab);

  /// Where the bottom bar's hump sits (a fractional tab index).
  final ValueNotifier<double> _navPosition = ValueNotifier(
    _chatsTab.toDouble(),
  );

  /// Drives the hump when a far-away tab is tapped (the pages jump, the hump
  /// still glides).
  late final AnimationController _navGlide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
  );
  bool _jumping = false;

  late final AnimationController _tabFade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    value: 1,
  );

  StreamSubscription? _incomingCallSub;
  StreamSubscription<List<ChatModel>>? _chatsSub;
  StreamSubscription<List<GroupModel>>? _groupsSub;
  StreamSubscription<dynamic>? _sessionSub;

  /// Unread notifications, for the bell's badge. Listened to once here: the
  /// bell leaves the bar while chats are selected and comes back after, and
  /// a stream can't be listened to a second time ("Stream has already been
  /// listened to", which also broke the selection bar's icons).
  final ValueNotifier<int> _unreadNotifications = ValueNotifier(0);
  StreamSubscription<int>? _notificationSub;

  /// Re-announces "online" while the app is open; when it stops (app
  /// closed or killed) other people see this account go offline.
  Timer? _heartbeat;
  String? _currentIncomingCallId;

  final ValueNotifier<int> _chatUnread = ValueNotifier(0);
  final ValueNotifier<int> _groupUnread = ValueNotifier(0);

  /// Chats and groups together: the badge on the Chats tab.
  final ValueNotifier<int> _totalUnread = ValueNotifier(0);

  // ── Chat selection state (lifted from ChatFragment) ──────────────────────
  final Set<String> _selectedChatIds = {};
  bool get _isChatSelecting => _selectedChatIds.isNotEmpty;

  String get _uid => FirebaseAuth.instance.currentUser?.uid ?? '';

  void _onChatSelectionChanged(Set<String> selected) {
    setState(() {
      _selectedChatIds
        ..clear()
        ..addAll(selected);
    });
  }

  void _clearChatSelection() => _chatFragmentKey.currentState?.clearSelection();

  @override
  void initState() {
    super.initState();
    _notificationSub = _firestoreService
        .streamUnreadNotificationCount(_uid)
        .listen((n) => _unreadNotifications.value = n, onError: (_) {});
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(ShareIntake.check());
    });
    _pages.addListener(() {
      // While swiping, the hump follows the finger.
      if (!_jumping && _pages.hasClients) {
        _navPosition.value = _pages.page ?? _currentIndex.toDouble();
      }
    });
    // Friend list in memory → privacy filtering of profiles (photo "only
    // friends"); usually already started at sign-in.
    Relationships.start(_uid);
    // The home-screen widgets are gone: drop the lists and friends'
    // pictures they kept in the app's folder.
    unawaited(_removeOldWidgetFiles());
    // Photos set in 1.4.0 were unencrypted: move them over once.
    unawaited(PhotoMigration.run(_uid));
    AppSettings.instance.bindUser(_uid).then((_) {
      AppSettings.instance.syncFromProfile();
      _setOnline(true);
    });
    _listenForIncomingCalls();
    _startMessaging();
    _startHeartbeat();
    unawaited(LiveLocationService.instance.resume());
    _sessionSub = SessionService.watch(_uid, _onSignedInElsewhere);
    unawaited(_rememberAccount());

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // Invite / call / profile links that opened (or reach) the app.
      CallLinks.register();
      DeepLinks.onProfileLink = _openProfileLink;
      unawaited(DeepLinks.start());
      await NotificationService.instance.requestPermission();
      NotificationService.instance.handlePendingNavigation();
      if (mounted) unawaited(UpdateService.check(context));
      unawaited(BackupService.instance.autoBackupIfDue());
    });
  }

  // ── Messaging: unread badges + keeping the on-device store in sync ────────
  Future<void> _startMessaging() async {
    final uid = _uid;
    if (uid.isEmpty) return;

    final chats = _firestoreService
        .streamUserChats(uid)
        .asBroadcastStream(onCancel: (sub) => sub.cancel());
    final groups = _firestoreService
        .streamUserGroups(uid)
        .asBroadcastStream(onCancel: (sub) => sub.cancel());

    _chatsSub = chats.listen((list) {
      _chatUnread.value = list.fold(0, (sum, c) => sum + c.getUnreadCount(uid));
      _totalUnread.value = _chatUnread.value + _groupUnread.value;
    }, onError: (_) {});
    _groupsSub = groups.listen((list) {
      _groupUnread.value = list.fold(
        0,
        (sum, g) => sum + g.getUnreadCount(uid),
      );
      _totalUnread.value = _chatUnread.value + _groupUnread.value;
    }, onError: (_) {});

    var emptyDevice = false;
    try {
      await ChatRepository.instance.ensureReady();
      emptyDevice = await LocalDb.instance.messageCount() == 0;
    } catch (_) {}

    ChatRepository.instance.startAutoSync(
      chats: chats.map(
        (list) =>
            list.map((c) => (id: c.id, lastMessageTime: c.lastMessageTime)),
      ),
      groups: groups.map(
        (list) =>
            list.map((g) => (id: g.id, lastMessageTime: g.lastMessageTime)),
      ),
    );

    if (emptyDevice) unawaited(_offerRestore(uid));
  }

  /// Fresh install / new phone: point the user at their Google Drive backup.
  /// (We cannot look for one ourselves — it is in their Google account, and
  /// connecting it has to be their choice.)
  Future<void> _offerRestore(String uid) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('restore_offered_$uid') == true) return;
      await prefs.setBool('restore_offered_$uid', true);
      if (!mounted) return;

      final open = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Restore your chats?'.tr),
          content: const Text(
            'Chats are stored on your phone. If you backed them up to Google '
            'Drive before, you can bring them back now.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Not now'.tr),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('Restore'.tr),
            ),
          ],
        ),
      );
      if (open == true && mounted) {
        Navigator.pushNamed(context, AppRoutes.chatBackup);
      }
    } catch (_) {}
  }

  void _startHeartbeat() {
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(const Duration(seconds: 70), (_) {
      _firestoreService.setOnlineStatus(_uid, true);
    });
  }

  /// Keeps this account in "Accounts on this phone" (login screen), with
  /// its current name and photo.
  Future<void> _rememberAccount() async {
    try {
      // Listed at once from the phone's copy; refreshed from the server.
      final local = UserCache.instance.peek(_uid);
      await AccountsService.instance.rememberLocal(
        name: local?.name ?? '',
        username: local?.username ?? '',
        photo: local?.profilePic ?? '',
      );
      final me = await _firestoreService.getUser(_uid);
      if (me == null || me.username.isEmpty) return;
      await AccountsService.instance.remember(
        name: me.name,
        username: me.username,
        photo: me.profilePic,
      );
    } catch (_) {}
  }

  /// Another phone signed in to this account: this one is logged out.
  Future<void> _onSignedInElsewhere() async {
    if (!mounted) return;
    final auth = context.read<ap.AuthProvider>();
    final navigator = Navigator.of(context);
    _heartbeat?.cancel();
    await auth.logout(replaced: true);
    navigator.pushNamedAndRemoveUntil(AppRoutes.login, (route) => false);
    final ctx = NotificationService.navigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return;
    unawaited(
      showDialog<void>(
        context: ctx,
        builder: (dialog) => AlertDialog(
          title: Text('Logged out'.tr),
          content: Text(
            'Your account was used to log in on another phone. Amigos works '
                    'on one phone at a time.'
                .tr,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text('OK'.tr),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final uid = _uid;
    if (uid.isEmpty) return;
    if (state == AppLifecycleState.resumed) {
      ChatRepository.instance.retryFailedDownloads();
      // Something shared from another app ("Share → Amigos")?
      unawaited(ShareIntake.check());
      // Signed in on another phone while this one was in the background?
      unawaited(SessionService.checkNow());
      _firestoreService.setOnlineStatus(uid, true);
      _startHeartbeat();
      unawaited(
        ChatRepository.instance
            .reconcilePending()
            .then((_) => ChatRepository.instance.resendFailed())
            .catchError((_) {}),
      );
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _heartbeat?.cancel();
      _firestoreService.setOnlineStatus(uid, false);
    }
  }

  // ── Calls ──────────────────────────────────────────────────────────────────

  static Future<void> _removeOldWidgetFiles() async {
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}/widgets');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  void _listenForIncomingCalls() {
    if (_uid.isEmpty) return;

    _incomingCallSub = CallService().streamIncomingCall().listen((call) async {
      if (call == null || !mounted) return;
      if (_currentIncomingCallId == call.id) return;
      if (!call.isGroup &&
          AppSettings.instance.blocked.contains(call.callerId)) {
        return;
      }

      // Ignore stale "ringing" documents left behind by a crashed caller.
      if (DateTime.now().difference(call.createdAt) >
          const Duration(seconds: 75)) {
        return;
      }
      _currentIncomingCallId = call.id;
      unawaited(CallLog.incoming(call));

      final caller = await UserCache.instance.get(call.callerId);
      if (caller == null || !mounted) {
        _currentIncomingCallId = null;
        return;
      }

      String? groupName;
      String? groupImage;
      if (call.isGroup && call.groupId != null) {
        final group = await _firestoreService.getGroup(call.groupId!);
        groupName = group?.name;
        groupImage = group?.image;
      }
      if (!mounted) return;

      // Already on a call: it shrinks so the new one can be seen.
      CallSession.instance.minimize();
      await _presentIncoming(call, caller, groupName, groupImage);
    }, onError: (e) => debugPrint('incoming call stream error: $e'));
  }

  Future<void> _presentIncoming(
    CallModel call,
    UserModel caller,
    String? groupName,
    String? groupImage,
  ) async {
    await Navigator.push(
      context,
      PageRouteBuilder(
        fullscreenDialog: true,
        transitionDuration: const Duration(milliseconds: 320),
        pageBuilder: (_, _, _) => IncomingCallScreen(
          call: call,
          caller: caller,
          groupName: groupName,
          groupImage: groupImage,
        ),
        transitionsBuilder: (_, animation, _, child) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position:
                Tween<Offset>(
                  begin: const Offset(0, 0.06),
                  end: Offset.zero,
                ).animate(
                  CurvedAnimation(
                    parent: animation,
                    curve: Curves.easeOutCubic,
                  ),
                ),
            child: child,
          ),
        ),
      ),
    );
    _currentIncomingCallId = null;
  }

  Future<void> _setOnline(bool isOnline) async {
    final uid = _uid;
    if (uid.isNotEmpty) await _firestoreService.setOnlineStatus(uid, isOnline);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ChatRepository.instance.stopAutoSync();
    _incomingCallSub?.cancel();
    _chatsSub?.cancel();
    _groupsSub?.cancel();
    _sessionSub?.cancel();
    _heartbeat?.cancel();
    _chatUnread.dispose();
    _groupUnread.dispose();
    _totalUnread.dispose();
    _tabFade.dispose();
    _navGlide.dispose();
    _navPosition.dispose();
    _pages.dispose();
    _notificationSub?.cancel();
    _unreadNotifications.dispose();
    super.dispose();
  }

  void _selectTab(int index) {
    if (index == _currentIndex) return;
    if (_isChatSelecting) _clearChatSelection();
    FocusManager.instance.primaryFocus?.unfocus();
    if ((index - _currentIndex).abs() == 1) {
      // Neighbour: slide to it (the hump follows the page).
      _pages.animateToPage(
        index,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
      return;
    }
    // Further away: switch at once (no need to build the tabs in between)
    // and let the hump glide across on its own.
    final from = _navPosition.value;
    _jumping = true;
    _pages.jumpToPage(index);
    _tabFade.forward(from: 0.35);
    final glide = Tween<double>(
      begin: from,
      end: index.toDouble(),
    ).animate(CurvedAnimation(parent: _navGlide, curve: Curves.easeOutCubic));
    void tick() => _navPosition.value = glide.value;
    glide.addListener(tick);
    _navGlide.forward(from: 0).whenCompleteOrCancel(() {
      glide.removeListener(tick);
      _jumping = false;
    });
  }

  void _onPageChanged(int index) {
    if (index == _currentIndex) return;
    if (index == _callsTab) unawaited(CallLinks.markMissedSeen());
    if (_isChatSelecting) _clearChatSelection();
    setState(() => _currentIndex = index);
  }

  Widget _fragment(int index) {
    final Widget child = switch (index) {
      _peopleTab => const UsersFragment(),
      _profileTab => const ProfileFragment(),
      _chatsTab => LayoutBuilder(
        builder: (context, box) {
          final list = ChatFragment(
            key: _chatFragmentKey,
            onSelectionChanged: _onChatSelectionChanged,
          );
          // Tablet / unfolded / wide window: list and chat side by side.
          TwoPane.active = box.maxWidth >= TwoPane.minWidth;
          if (!TwoPane.active) return list;
          return Row(
            children: [
              SizedBox(width: 380, child: list),
              const VerticalDivider(width: 1),
              const Expanded(child: ChatPane()),
            ],
          );
        },
      ),
      _callsTab => CallsFragment(key: _callsKey),
      _ => const HomeFragment(),
    };
    return _KeepAlive(child: child);
  }

  /// Extra actions of the current tab, shown under the ⋮ button. Empty for
  /// tabs that only have Notifications and Settings.
  Future<void> _showMyQr() async {
    final me = await UserCache.instance.get(_uid);
    if (!mounted || me == null || me.username.isEmpty) return;
    await showQrSheet(
      context,
      title: me.name,
      subtitle: 'Scan to add me on Amigos'.tr,
      link: DeepLinks.profile(me.username),
    );
  }

  /// Opens the profile a scanned or tapped profile link points to.
  Future<void> _openProfileLink(String username) async {
    final uid = await UsernameService.uidOf(username);
    final nav = NotificationService.navigatorKey.currentState;
    if (uid == null || nav == null) {
      if (mounted) showAppSnack(context, 'User not found'.tr, error: true);
      return;
    }
    if (uid == _uid) {
      _selectTab(_profileTab);
      return;
    }
    await nav.pushNamed(AppRoutes.otherUserProfile, arguments: uid);
  }

  List<({IconData icon, String label, VoidCallback onTap})> _moreActions() {
    void go(String route) => Navigator.pushNamed(context, route);
    return switch (_currentIndex) {
      _chatsTab => [
        (
          icon: Icons.group_add_outlined,
          label: 'New group'.tr,
          onTap: () => go(AppRoutes.groupCreate),
        ),
        (
          icon: Icons.note_alt_outlined,
          label: 'Message yourself'.tr,
          onTap: () =>
              Navigator.pushNamed(context, AppRoutes.chat, arguments: _uid),
        ),
        (
          icon: Icons.manage_search_rounded,
          label: 'Search messages'.tr,
          onTap: () => go(AppRoutes.globalSearch),
        ),
        (
          icon: Icons.star_outline_rounded,
          label: 'Starred messages'.tr,
          onTap: () => go(AppRoutes.starredMessages),
        ),
        (
          icon: Icons.archive_outlined,
          label: 'Archived chats'.tr,
          onTap: () => go(AppRoutes.archived),
        ),
        (
          icon: Icons.lock_outline_rounded,
          label: 'Locked chats'.tr,
          onTap: () => openLockedChats(context),
        ),
      ],
      _profileTab => [
        (
          icon: Icons.add_box_outlined,
          label: 'Create story'.tr,
          onTap: () => go(AppRoutes.addPost),
        ),
        (icon: Icons.qr_code_rounded, label: 'My QR code'.tr, onTap: _showMyQr),
      ],
      _peopleTab => [
        (
          icon: Icons.qr_code_scanner_rounded,
          label: 'Scan QR code'.tr,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const ScanQrScreen()),
          ),
        ),
        (
          icon: Icons.near_me_outlined,
          label: 'People nearby'.tr,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const NearbyScreen()),
          ),
        ),
        (icon: Icons.qr_code_rounded, label: 'My QR code'.tr, onTap: _showMyQr),
      ],
      _callsTab => [
        (
          icon: Icons.add_link_rounded,
          label: 'Create call link'.tr,
          onTap: () => CallLinks.create(context),
        ),
        (
          icon: Icons.delete_outline_rounded,
          label: 'Clear call history'.tr,
          onTap: () => _callsKey.currentState?.confirmClear(),
        ),
      ],
      _homeTab => [
        (
          icon: Icons.add_a_photo_outlined,
          label: 'Create story'.tr,
          onTap: () => go(AppRoutes.addPost),
        ),
      ],
      _ => const [],
    };
  }

  // ── App bar ────────────────────────────────────────────────────────────────
  PreferredSizeWidget _buildAppBar() {
    if (_currentIndex == _chatsTab && _isChatSelecting) {
      return AppBar(
        // White on the brand colour (the theme's bar text is dark), like the
        // message selection bar in a chat.
        backgroundColor: AppColors.primaryDark,
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        actionsIconTheme: const IconThemeData(color: Colors.white),
        titleTextStyle: const TextStyle(
          color: Colors.white,
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
        // White status-bar icons; the gesture bar stays over the light tabs.
        systemOverlayStyle: SystemBars.light.copyWith(
          systemNavigationBarIconBrightness: AppColors.dark
              ? Brightness.light
              : Brightness.dark,
        ),
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          onPressed: _clearChatSelection,
        ),
        // Just the count: five action buttons leave no room for "selected"
        // on a phone (it showed as "1 …").
        title: Semantics(
          label: '${_selectedChatIds.length} ${'selected'.tr}',
          excludeSemantics: true,
          child: Text('${_selectedChatIds.length}'),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.push_pin_outlined),
            tooltip: 'Pin / unpin'.tr,
            onPressed: () => _chatFragmentKey.currentState?.pinSelected(
              Set.of(_selectedChatIds),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.favorite_border_rounded),
            tooltip: 'Favourite'.tr,
            onPressed: () => _chatFragmentKey.currentState?.favouriteSelected(
              Set.of(_selectedChatIds),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.notifications_off_outlined),
            tooltip: 'Mute / unmute'.tr,
            onPressed: () => _chatFragmentKey.currentState?.muteSelected(
              Set.of(_selectedChatIds),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.archive_outlined),
            tooltip: 'Archive'.tr,
            onPressed: () => _chatFragmentKey.currentState?.archiveSelected(
              Set.of(_selectedChatIds),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded),
            tooltip: 'Delete selected'.tr,
            onPressed: () => _chatFragmentKey.currentState?.deleteSelected(
              Set.of(_selectedChatIds),
            ),
          ),
        ],
      );
    }

    final more = _moreActions();
    return AppBar(
      automaticallyImplyLeading: false,
      titleSpacing: 20,
      title: AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.25),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.centerLeft,
          children: [...previous, ?current],
        ),
        child: Text(
          _title(_currentIndex),
          key: ValueKey(_currentIndex),
          style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w800),
        ),
      ),
      actions: [
        ValueListenableBuilder<int>(
          valueListenable: _unreadNotifications,
          builder: (context, count, _) {
            return _Badged(
              count: count,
              child: IconButton(
                icon: const Icon(Icons.notifications_none_rounded),
                tooltip: 'Notifications'.tr,
                onPressed: () =>
                    Navigator.pushNamed(context, AppRoutes.notification),
              ),
            );
          },
        ),
        IconButton(
          icon: const Icon(Icons.settings_outlined),
          tooltip: 'Settings'.tr,
          onPressed: () => Navigator.pushNamed(context, AppRoutes.settings),
        ),
        if (more.isNotEmpty)
          PopupMenuButton<int>(
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (i) => more[i].onTap(),
            itemBuilder: (_) => [
              for (var i = 0; i < more.length; i++)
                PopupMenuItem<int>(
                  value: i,
                  child: Row(
                    children: [
                      Icon(
                        more[i].icon,
                        size: 21,
                        color: AppColors.textSecondary,
                      ),
                      const SizedBox(width: 14),
                      Text(more[i].label),
                    ],
                  ),
                ),
            ],
          )
        else
          const SizedBox(width: 6),
      ],
    );
  }

  @override
  Widget build(BuildContext context) =>
      CallBarFrame(child: _buildScreen(context));

  Widget _buildScreen(BuildContext context) {
    return PopScope(
      // Back: leave selection mode → go to the Chats tab → then exit.
      canPop: !_isChatSelecting && _currentIndex == _chatsTab,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_isChatSelecting) {
          _clearChatSelection();
        } else {
          _selectTab(_chatsTab);
        }
      },
      child: Scaffold(
        // The pages scroll on underneath the bottom bar; each list leaves
        // room at its end (the bar's height arrives as bottom padding).
        extendBody: true,
        appBar: _buildAppBar(),
        body: Column(
          children: [
            const UpdateBanner(),
            const NetworkBanner(),
            const RestoreProgress(banner: true),
            // A voice message that keeps playing after leaving its chat.
            const MiniVoicePlayer(),
            Expanded(
              child: FadeTransition(
                opacity: CurvedAnimation(
                  parent: _tabFade,
                  curve: Curves.easeOut,
                ),
                child: PageView.builder(
                  controller: _pages,
                  itemCount: _tabCount,
                  // Swipe left / right between tabs (not while selecting chats).
                  physics: _isChatSelecting
                      ? const NeverScrollableScrollPhysics()
                      : const PageScrollPhysics(),
                  onPageChanged: _onPageChanged,
                  itemBuilder: (_, index) => _fragment(index),
                ),
              ),
            ),
          ],
        ),
        bottomNavigationBar: CurvedNavBar(
          position: _navPosition,
          onTap: _selectTab,
          items: [
            CurvedNavItem(
              icon: Icons.people_outline_rounded,
              selectedIcon: Icons.people_rounded,
              label: 'People'.tr,
            ),
            CurvedNavItem(
              icon: Icons.person_outline_rounded,
              selectedIcon: Icons.person_rounded,
              label: 'Profile'.tr,
            ),
            CurvedNavItem(
              icon: Icons.chat_bubble_outline_rounded,
              selectedIcon: Icons.chat_bubble_rounded,
              label: 'Chats'.tr,
              badge: _totalUnread,
            ),
            CurvedNavItem(
              icon: Icons.auto_stories_outlined,
              selectedIcon: Icons.auto_stories_rounded,
              label: 'Story'.tr,
            ),
            CurvedNavItem(
              icon: Icons.call_outlined,
              selectedIcon: Icons.call_rounded,
              label: 'Calls'.tr,
              badge: CallLinks.missed,
            ),
          ],
        ),
      ),
    );
  }
}

/// Keeps a tab's state (scroll position, listeners) while another is shown.
class _KeepAlive extends StatefulWidget {
  final Widget child;
  const _KeepAlive({required this.child});

  @override
  State<_KeepAlive> createState() => _KeepAliveState();
}

class _KeepAliveState extends State<_KeepAlive>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

class _Badged extends StatelessWidget {
  final int count;
  final Widget child;
  const _Badged({required this.count, required this.child});

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: [
        child,
        Positioned(
          right: 6,
          top: 8,
          // The badge covers most of the icon; taps must reach the button.
          child: IgnorePointer(
            child: PopSwitcher(
              child: count > 0
                  ? Container(
                      key: ValueKey(count),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1.5,
                      ),
                      constraints: const BoxConstraints(minWidth: 17),
                      decoration: BoxDecoration(
                        color: AppColors.accent,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                          color: AppColors.background,
                          width: 1.5,
                        ),
                      ),
                      child: Text(
                        count > 99 ? '99+' : '$count',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    )
                  : const SizedBox.shrink(key: ValueKey('none')),
            ),
          ),
        ),
      ],
    );
  }
}
