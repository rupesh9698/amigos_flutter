import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../services/firestore_service.dart';
import 'fragments/chat_fragment.dart';
import 'fragments/group_chat_fragment.dart';
import 'fragments/home_fragment.dart';
import 'fragments/profile_fragment.dart';
import 'fragments/users_fragment.dart';
import 'dart:async';
import '../call/incoming_call_screen.dart';
import '../../services/call_service.dart';

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> with WidgetsBindingObserver {
  int _currentIndex = 2;
  final FirestoreService _firestoreService = FirestoreService();
  late final List<Widget> _fragments;
  StreamSubscription? _incomingCallSub;
  String? _currentIncomingCallId;

  // ── Chat selection state (lifted from ChatFragment) ──────────────────────
  final Set<String> _selectedChatIds = {};
  bool get _isChatSelecting => _selectedChatIds.isNotEmpty;

  void _onChatSelectionChanged(Set<String> selected) {
    setState(() {
      _selectedChatIds.clear();
      _selectedChatIds.addAll(selected);
    });
  }

  void _clearChatSelection() {
    // Calls fragment's clearSelection which fires onSelectionChanged callback
    // which then clears _selectedChatIds in MainScreen via setState
    _chatFragmentKey.currentState?.clearSelection();
  }

  final List<String> _titles = const [
    'Chats',
    'Groups',
    'Home',
    'Profile',
    'Users',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _setOnline(true);
    _fragments = [
      ChatFragment(
        key: _chatFragmentKey,
        onSelectionChanged: _onChatSelectionChanged,
      ),
      const GroupChatFragment(),
      const HomeFragment(),
      const ProfileFragment(),
      const UsersFragment(),
    ];

    _listenForIncomingCalls();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    if (state == AppLifecycleState.resumed) {
      _firestoreService.setOnlineStatus(uid, true);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _firestoreService.setOnlineStatus(uid, false);
    }
  }

  void _listenForIncomingCalls() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    _incomingCallSub = CallService().streamIncomingCall().listen(
      (call) async {
        debugPrint(
          '=== INCOMING CALL STREAM FIRED: ${call?.id} status: ${call?.status}',
        );
        if (call == null || !mounted) return;

        // Prevent showing same call twice
        if (_currentIncomingCallId == call.id) return;
        _currentIncomingCallId = call.id;

        final caller = await FirestoreService().getUser(call.callerId);
        if (caller == null || !mounted) return;

        String? groupName;
        String? groupImage;

        if (call.isGroup && call.groupId != null) {
          final group = await FirestoreService().getGroup(call.groupId!);
          groupName = group?.name;
          groupImage = group?.image;
        }

        if (!mounted) return;

        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => IncomingCallScreen(
              call: call,
              caller: caller,
              groupName: groupName,
              groupImage: groupImage,
            ),
            fullscreenDialog: true,
          ),
        ).then((_) {
          // Reset when incoming call screen is dismissed
          _currentIncomingCallId = null;
        });
      },
      onError: (e) {
        debugPrint('=== INCOMING CALL STREAM ERROR: $e');
      },
    );
  }

  Future<void> _setOnline(bool isOnline) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      await _firestoreService.setOnlineStatus(uid, isOnline);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _incomingCallSub?.cancel();
    super.dispose();
  }

  // ── Build the correct AppBar based on state ───────────────────────────────
  PreferredSizeWidget _buildAppBar() {
    // Chat selection mode AppBar
    if (_currentIndex == 0 && _isChatSelecting) {
      return AppBar(
        backgroundColor: AppColors.primaryDark,
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: _clearChatSelection,
        ),
        title: Text('${_selectedChatIds.length} selected'),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete selected',
            onPressed: () {
              // Trigger delete via a GlobalKey on ChatFragment
              _chatFragmentKey.currentState?.deleteSelected(_selectedChatIds);
            },
          ),
        ],
      );
    }

    // Default AppBar
    return AppBar(
      automaticallyImplyLeading: false,
      title: Text(_titles[_currentIndex]),
      actions: [
        StreamBuilder<int>(
          stream: _firestoreService.streamUnreadNotificationCount(
            FirebaseAuth.instance.currentUser?.uid ?? '',
          ),
          builder: (context, snap) {
            final count = snap.data ?? 0;
            return SizedBox(
              width: 48,
              height: 48,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  IconButton(
                    icon: const Icon(Icons.notifications_outlined),
                    onPressed: () =>
                        Navigator.pushNamed(context, AppRoutes.notification),
                  ),
                  if (count > 0)
                    Positioned(
                      right: 4,
                      top: 4,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: const BoxDecoration(
                          color: Colors.red,
                          shape: BoxShape.circle,
                        ),
                        constraints: const BoxConstraints(
                          minWidth: 16,
                          minHeight: 16,
                        ),
                        child: Text(
                          count > 99 ? '99+' : '$count',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  final GlobalKey<ChatFragmentState> _chatFragmentKey =
      GlobalKey<ChatFragmentState>();

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        appBar: _buildAppBar(),
        body: IndexedStack(index: _currentIndex, children: _fragments),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _currentIndex,
          onDestinationSelected: (index) {
            // Clear chat selection when leaving Chats tab
            if (_isChatSelecting) _clearChatSelection();
            setState(() => _currentIndex = index);
          },
          backgroundColor: Colors.white,
          indicatorColor: AppColors.primary.withValues(alpha: 0.15),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.chat_bubble_outline),
              selectedIcon: Icon(Icons.chat_bubble, color: AppColors.primary),
              label: 'Chats',
            ),
            NavigationDestination(
              icon: Icon(Icons.group_outlined),
              selectedIcon: Icon(Icons.group, color: AppColors.primary),
              label: 'Groups',
            ),
            NavigationDestination(
              icon: Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home, color: AppColors.primary),
              label: 'Home',
            ),
            NavigationDestination(
              icon: Icon(Icons.person_outline),
              selectedIcon: Icon(Icons.person, color: AppColors.primary),
              label: 'Profile',
            ),
            NavigationDestination(
              icon: Icon(Icons.people_outline),
              selectedIcon: Icon(Icons.people, color: AppColors.primary),
              label: 'Users',
            ),
          ],
        ),
      ),
    );
  }
}
