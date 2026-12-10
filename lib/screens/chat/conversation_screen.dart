import '../../services/relationships.dart';
import '../../services/live_query.dart';
import '../shared/media_composer_screen.dart';
import '../../config/system_bars.dart';
import '../../config/chat_themes.dart';
import '../../widgets/call/call_host.dart';
import '../../widgets/call/start_call.dart';
import '../../widgets/common/network_banner.dart';
import '../../services/secure_screen.dart';
import '../../services/sticker_service.dart';
import '../../widgets/chat/gif_sticker_sheet.dart';
import 'chat_media_screen.dart';
import 'view_once_screen.dart';
import '../../widgets/chat/mini_voice_player.dart';
import '../../services/live_location_service.dart';
import '../location/location_picker_screen.dart';
import 'package:amigos/l10n/l10n.dart';
import '../../services/app_lock.dart';
import '../../services/call_log.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:file_picker/file_picker.dart';
import '../../widgets/chat/voice_recorder_sheet.dart';
import '../../services/link_preview.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/call_model.dart';
import '../../models/group_model.dart';
import '../../models/message_model.dart';
import '../../models/user_model.dart';
import '../../services/app_settings.dart';
import '../../services/call_service.dart';
import '../../services/chat_repository.dart';
import '../../services/chat_export.dart';
import '../../services/e2e/e2e_service.dart';
import '../../services/firestore_service.dart';
import '../../services/notification_service.dart';
import '../../services/permission_service.dart';
import '../../services/storage_service.dart';
import '../../services/user_cache.dart';
import '../../widgets/chat/chat_input_bar.dart';
import '../../widgets/chat/message_bubble.dart';
import '../../widgets/chat/emoji_picker_sheet.dart';
import 'locked_chats_screen.dart';
import '../settings/wallpaper_screen.dart';
import '../../widgets/chat/chat_wallpaper.dart';
import '../../widgets/common/animations.dart';
import '../call/outgoing_call_screen.dart';
import '../shared/forward_message_screen.dart';
import 'starred_messages_screen.dart';
import 'shared_album_screen.dart';
import 'voice_room_screen.dart';
import '../../services/reminder_service.dart';
import 'media_viewer_screen.dart';
import '../../services/admin_events.dart';
import '../../services/call_session.dart';
import '../../widgets/chat/call_bubble.dart';

/// One screen for both 1:1 and group conversations.
///
/// Everything shown here comes from the on-device database
/// ([ChatRepository]); Firestore is only listened to for new arrivals and for
/// the small "delivered / read / typing" markers on the conversation document.
class ConversationScreen extends StatefulWidget {
  final String? peerUid;
  final String? groupId;
  final String? scrollToMessageId;

  /// "Reply privately" from a group: the group message to quote.
  final MessageModel? privateReplyTo;

  /// "Call back" from a missed-call notification: 'voice' or 'video'.
  final String? startCall;

  /// Opened from "Reply with voice" on a notification: start recording.
  final bool recordVoice;

  const ConversationScreen({
    super.key,
    this.peerUid,
    this.groupId,
    this.scrollToMessageId,
    this.privateReplyTo,
    this.startCall,
    this.recordVoice = false,
  }) : assert(peerUid != null || groupId != null);

  @override
  State<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends State<ConversationScreen>
    with WidgetsBindingObserver {
  static const int _pageSize = 60;

  final ChatRepository _repo = ChatRepository.instance;
  final FirestoreService _firestore = FirestoreService();
  final StorageService _storage = StorageService();
  final ImagePicker _picker = ImagePicker();
  final ScrollController _scroll = ScrollController();
  final GlobalKey _jumpKey = GlobalKey();

  late final String _me;
  late final String _convId;
  late final bool _isGroup;

  // Messages (newest first)
  List<MessageModel> _messages = const [];
  final Set<String> _animateIds = {};
  int _window = _pageSize;
  bool _loaded = false;
  bool _hasMore = false;
  bool _reloading = false;
  bool _reloadQueued = false;

  // Conversation document state
  Map<String, int> _delivered = const {};

  /// Pinned message ids (newest first).
  List<String> _pinned = const [];

  /// Private mode: screenshots and screen recording blocked for everyone in
  /// this chat while it is on.
  bool _private = false;
  Map<String, int> _read = const {};
  int _unread = 0;

  /// How many messages were unread when the chat was opened (the first
  /// look at the conversation), and the oldest of them: a "N unread
  /// messages" bar sits above it, like WhatsApp.
  ///
  /// Read once from the server before this screen marks anything read
  /// (marking read sets my count to 0 locally at once, so a later look
  /// would always see 0). Until it is known, nothing is marked read.
  int? _unreadAtOpen;
  String? _unreadFromId;
  bool _unreadShown = false;

  /// The bar's place is final (all unread messages found on the phone, or
  /// the whole history is loaded).
  bool _unreadFixed = false;
  final GlobalKey _unreadKey = GlobalKey();

  /// The rows on screen, for the date shown at the top while scrolling.
  final Set<_DayProbeState> _probes = {};
  final GlobalKey _listArea = GlobalKey();
  DateTime? _floatingDay;
  bool _floatingVisible = false;
  Timer? _floatingHide;
  bool _peerTyping = false;
  GroupModel? _group;
  UserModel? _peer;
  final Map<String, String> _names = {};

  // UI state
  final Set<String> _selected = {};
  MessageModel? _replyTo;
  String? _replyName;
  String? _highlightId;
  bool _showJumpButton = false;
  int _newWhileAway = 0;
  bool _resumed = true;

  final AppSettings _settings = AppSettings.instance;

  /// Disappearing-messages timer of this chat, in seconds (0 = off).
  int _ttl = 0;
  Timer? _purgeTimer;
  bool _membersPrimed = false;

  /// A locked chat stays covered until the owner has authenticated here
  /// (or already did, to open the Locked chats list it was opened from).
  bool _unlocked = LockedChatsScreen.isOpen;

  bool get _needsUnlock => _settings.locked.contains(_convId) && !_unlocked;

  Future<void> _unlockChat() async {
    if (!await AppLock.requireScreenLock(context)) return;
    if (!mounted) return;
    final ok = await AppLock.authenticate('Open this locked chat'.tr);
    if (ok && mounted) setState(() => _unlocked = true);
  }

  // Search
  bool _searching = false;
  final TextEditingController _searchController = TextEditingController();
  List<MessageModel> _searchResults = const [];
  Timer? _searchDebounce;

  StreamSubscription<void>? _changeSub;
  StreamSubscription<void>? _liveSub;

  /// The live listener was stopped because the user left / was removed.
  bool _liveStopped = false;
  StreamSubscription<dynamic>? _convSub;
  StreamSubscription<UserModel?>? _peerSub;

  bool get _selecting => _selected.isNotEmpty;

  /// "Message yourself": notes that stay on this phone.
  bool get _isSelf => !_isGroup && widget.peerUid == _me;

  List<String> get _recipients => _isGroup
      ? (_group?.members.where((u) => u != _me).toList() ?? const [])
      : [widget.peerUid!];

  bool get _isMember => !_isGroup || _group == null || _group!.isMember(_me);

  /// 1:1: the other person must have published encryption keys (i.e. be
  /// on a version of the app with end-to-end encryption).
  bool get _peerReady => _isGroup || _peer == null || _peer!.e2e != null;

  bool get _blockedByMe =>
      !_isGroup && _settings.blocked.contains(widget.peerUid);

  /// 1:1 with someone who is no longer a friend: the history stays, but
  /// messages, reactions and calls are off (both ways).
  bool get _notFriends =>
      !_isGroup &&
      !_isSelf &&
      Relationships.loaded &&
      widget.peerUid != null &&
      !Relationships.friends.contains(widget.peerUid);

  bool get _canSend => _isMember && _peerReady && !_blockedByMe && !_notFriends;

  String get _myUsername => UserCache.instance.peek(_me)?.username ?? '';

  /// Group members that can be @-mentioned.
  List<UserModel> get _mentionable => !_isGroup
      ? const []
      : [
          // "@everyone": reaches every member, even if they muted the group.
          UserModel(
            uid: '*',
            name: 'Everyone'.tr,
            username: 'everyone',
            createdAt: DateTime(2000),
          ),
          for (final uid in _group?.members ?? const <String>[])
            if (uid != _me && UserCache.instance.peek(uid) != null)
              UserCache.instance.peek(uid)!,
        ];

  @override
  void initState() {
    super.initState();
    _me = FirebaseAuth.instance.currentUser!.uid;
    _isGroup = widget.groupId != null;
    _convId = _isGroup
        ? widget.groupId!
        : ChatRepository.chatIdFor(_me, widget.peerUid!);
    if (!_isGroup) _peer = UserCache.instance.peek(widget.peerUid!);

    WidgetsBinding.instance.addObserver(this);
    _scroll.addListener(_onScroll);
    NotificationService.instance.currentOpenChatId = _convId;
    NotificationService.instance.clearConversationNotifications(_convId);
    _settings.addListener(_onSettingsChanged);
    // Removed as a friend (or added back): the input bar follows.
    Relationships.revision.addListener(_onSettingsChanged);
    CallLog.changes.addListener(_loadCalls);
    AdminEvents.changes.addListener(_onSettingsChanged);
    CallSession.instance.addListener(_onCallSession);
    if (_needsUnlock) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _unlockChat());
    }
    // Disappearing messages vanish while the chat is open, too.
    _purgeTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _repo.purgeExpired(),
    );
    _start();
  }

  Future<void> _start() async {
    try {
      await _repo.ensureReady();
    } catch (_) {
      return;
    }
    if (!mounted) return;

    unawaited(_captureUnread());
    unawaited(ReminderService.instance.load());
    unawaited(_loadCalls());
    await _reload();
    _changeSub = _repo.watch(_convId).listen((_) {
      _reload();
      _loadCalls();
    });

    final live = await _repo.attachLive(_convId, _isGroup);
    if (!mounted) {
      await live.cancel();
      return;
    }
    _liveSub = live;

    _convSub = FirebaseFirestore.instance
        .collection(_isGroup ? 'groups' : 'chats')
        .doc(_convId)
        .live()
        .listen(_onConversationDoc, onError: (_) {});

    if (!_isGroup) {
      _peerSub = _firestore.streamUser(widget.peerUid!).listen((user) {
        if (!mounted || user == null) return;
        UserCache.instance.put(user);
        // Live profile → always-fresh public keys for this chat.
        E2eService.instance.prime(user.uid, user.e2e);
        final old = _peer;
        if (old == null ||
            old.online != user.online ||
            old.name != user.name ||
            old.profilePic != user.profilePic ||
            (old.e2e?['id']) != (user.e2e?['id']) ||
            old.lastSeen != user.lastSeen) {
          setState(() => _peer = user);
        }
      }, onError: (_) {});
    }

    final quote = widget.privateReplyTo;
    if (quote != null) {
      _replyTo = quote;
      _replyName = 'Group'.tr;
    }
    final callBack = widget.startCall;
    if (callBack != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _startCall(callBack == 'video' ? CallType.video : CallType.voice);
        }
      });
    }
    final target = widget.scrollToMessageId;
    if (target != null) unawaited(_jumpTo(target));
    if (widget.recordVoice) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _recordVoice();
      });
    }
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  void _onConversationDoc(DocumentSnapshot<Map<String, dynamic>> snap) {
    if (!mounted) return;
    final data = snap.data();
    if (data == null) return;

    final delivered = ChatRepository.intMap(data['delivered']);
    final read = ChatRepository.intMap(data['read']);
    unawaited(_repo.noteReceipts(_convId, data));
    final unreadRaw = data['unreadCount'];
    final unread = unreadRaw is Map && unreadRaw[_me] is num
        ? (unreadRaw[_me] as num).toInt()
        : 0;
    final typingRaw = data['typing'];
    final typing =
        !_isGroup && typingRaw is Map && typingRaw[widget.peerUid] == true;

    GroupModel? group;
    if (_isGroup) {
      try {
        group = GroupModel.fromMap(data, snap.id);
      } catch (_) {
        group = _group;
      }
    }

    setState(() {
      _delivered = delivered;
      _read = read;
      _unread = unread;
      _peerTyping = typing;
      _ttl = (data['ttl'] as num?)?.toInt() ?? 0;
      _pinned = List<String>.from(data['pinned'] ?? const []);
      if (_isGroup) _group = group;
    });
    if (group != null) AdminEvents.note(group, _me);
    // Out of the group: nothing new can be read, so stop listening; added
    // back: listen again.
    if (group != null && !group.isMember(_me) && _liveSub != null) {
      _liveSub!.cancel();
      _liveSub = null;
      _liveStopped = true;
    } else if (group != null && group.isMember(_me) && _liveStopped) {
      _liveStopped = false;
      _repo.attachLive(_convId, true).then((live) {
        if (!mounted || _liveSub != null) {
          live.cancel();
          return;
        }
        _liveSub = live;
      });
    }
    final private = data['privateMode'] == true;
    if (private != _private) {
      setState(() => _private = private);
      private ? SecureScreen.enable() : SecureScreen.disable();
    }
    _placeUnreadBar();
    if (unread > 0) _markRead();

    // Group: have every member's profile ready for names and @mentions.
    if (group != null && !_membersPrimed) {
      _membersPrimed = true;
      Future.wait(group.members.map(UserCache.instance.get)).then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (_resumed) {
      NotificationService.instance.currentOpenChatId = _convId;
      _clearNotifications();
      _reload();
      // A call that came while the app was away was noted by its push.
      _loadCalls();
      _markRead();
    } else {
      // Notifications should come through again while we're in the background.
      NotificationService.instance.currentOpenChatId = null;
      if (!_isGroup) _repo.setTyping(_convId, false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (NotificationService.instance.currentOpenChatId == _convId) {
      NotificationService.instance.currentOpenChatId = null;
    }
    _settings.removeListener(_onSettingsChanged);
    Relationships.revision.removeListener(_onSettingsChanged);
    CallLog.changes.removeListener(_loadCalls);
    AdminEvents.changes.removeListener(_onSettingsChanged);
    CallSession.instance.removeListener(_onCallSession);
    _purgeTimer?.cancel();
    _floatingHide?.cancel();
    _searchDebounce?.cancel();
    _changeSub?.cancel();
    _liveSub?.cancel();
    _convSub?.cancel();
    _peerSub?.cancel();
    if (_private) SecureScreen.disable();
    _scroll.dispose();
    _searchController.dispose();
    super.dispose();
  }

  // ── Calls among the messages ───────────────────────────────────────────────

  /// This chat's voice and video calls, oldest first.
  List<CallLogEntry> _calls = const [];

  /// The call going on now ('' for none).
  String _ongoingCall = '';

  Future<void> _loadCalls() async {
    if (_isSelf) return;
    final calls = await CallLog.ofChat(
      peer: widget.peerUid,
      groupId: widget.groupId,
    );
    if (!mounted || (calls.isEmpty && _calls.isEmpty)) return;
    final cleared = _isGroup
        ? AppSettings.instance.clearedGroups[_convId] ?? 0
        : 0;
    setState(() {
      _calls = [
        for (final c in calls)
          if (c.time.millisecondsSinceEpoch > cleared) c,
      ];
      _ongoingCall = CallSession.instance.screen?.call.id ?? '';
    });
  }

  /// A call fills the screen, over this chat.
  bool _covered = CallSession.instance.showing;

  /// Every second of a call is a change: only its start and end matter, and
  /// whether it covers this chat.
  void _onCallSession() {
    final covered = CallSession.instance.showing;
    if (_covered && !covered) {
      // What came meanwhile is seen now.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_resumed) return;
        if (ModalRoute.of(context)?.isCurrent ?? true) _clearNotifications();
        _reload();
        _markRead();
      });
    }
    _covered = covered;
    final id = CallSession.instance.screen?.call.id ?? '';
    if (!mounted || id == _ongoingCall) return;
    setState(() => _ongoingCall = id);
  }

  Future<void> _callAgain(CallLogEntry c) async {
    if (_ongoingCall == c.id) {
      CallSession.instance.expand();
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          c.isVideo ? 'Start a video call?'.tr : 'Start a voice call?'.tr,
        ),
        content: Text(_title),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Call'.tr),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _startCall(c.isVideo ? CallType.video : CallType.voice);
  }

  Future<void> _removeCall(CallLogEntry c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove this call from the chat?'.tr),
        content: Text('It stays in your Calls tab.'.tr),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Remove'.tr,
              style: const TextStyle(color: AppColors.error),
            ),
          ),
        ],
      ),
    );
    if (ok == true) await CallLog.hideInChat(c.id);
  }

  // ── Loading from the device ────────────────────────────────────────────────

  List<MessageModel>? _indexedFor;
  Map<String, int> _indexCache = const {};

  /// Position of each message on screen, by id.
  Map<String, int> get _indexById {
    if (!identical(_indexedFor, _messages)) {
      _indexedFor = _messages;
      _indexCache = {
        for (var i = 0; i < _messages.length; i++) _messages[i].id: i,
      };
    }
    return _indexCache;
  }

  Future<void> _reload() async {
    if (_reloading) {
      _reloadQueued = true;
      return;
    }
    _reloading = true;
    try {
      final list = await _repo.page(_convId, limit: _window);
      if (!mounted) return;

      final known = {for (final m in _messages) m.id};
      final arrivals = _loaded
          ? list.where((m) => !known.contains(m.id)).toList()
          : const <MessageModel>[];
      final incoming = arrivals.where((m) => m.senderId != _me).length;
      final ids = {for (final m in list) m.id};

      setState(() {
        _messages = list;
        _hasMore = list.length >= _window;
        _loaded = true;
        _animateIds.addAll(arrivals.map((m) => m.id));
        _selected.removeWhere((id) => !ids.contains(id));
        if (_showJumpButton) _newWhileAway += incoming;
      });

      _placeUnreadBar();
      if (incoming > 0 || arrivals.isEmpty) _markRead();
      if (arrivals.any((m) => m.senderId == _me)) _scrollToBottom();
    } finally {
      _reloading = false;
      if (_reloadQueued) {
        _reloadQueued = false;
        unawaited(_reload());
      }
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;

    // Reversed list: far end = older messages.
    if (_hasMore && !_reloading && pos.pixels > pos.maxScrollExtent - 700) {
      _window += _pageSize;
      _reload();
    }

    _updateFloatingDay();

    final away = pos.pixels > 420;
    if (away != _showJumpButton) {
      setState(() {
        _showJumpButton = away;
        if (!away) _newWhileAway = 0;
      });
    }
  }

  /// Finds the oldest message that was unread on opening (once both the
  /// count and the messages are here) and scrolls up to it when it is not
  /// already on screen.
  ///
  /// Messages that were unread may still be syncing to the phone when the
  /// chat opens: until all of them are here, the bar moves up as they come.
  void _placeUnreadBar() {
    final n = _unreadAtOpen ?? 0;
    if (_unreadFixed || n <= 0 || !_loaded || _messages.isEmpty) return;
    String? id;
    var seen = 0;
    for (final m in _messages) {
      if (m.senderId == _me) continue;
      id = m.id;
      if (++seen >= n) break;
    }
    if (id == null) return;
    _unreadFixed = seen >= n || !_hasMore;
    if (id != _unreadFromId) setState(() => _unreadFromId = id);
    if (_unreadFixed && seen > 6 && !_unreadShown) {
      _unreadShown = true;
      unawaited(_scrollToUnread());
    }
  }

  /// My unread count on the conversation document, as it was on opening.
  Future<void> _captureUnread() async {
    final ref = FirebaseFirestore.instance
        .collection(_isGroup ? 'groups' : 'chats')
        .doc(_convId);
    int mine(DocumentSnapshot<Map<String, dynamic>> s) {
      final raw = s.data()?['unreadCount'];
      return raw is Map && raw[_me] is num ? (raw[_me] as num).toInt() : 0;
    }

    var n = 0;
    try {
      n = mine(await ref.get().timeout(const Duration(seconds: 4)));
    } catch (_) {
      try {
        n = mine(await ref.get(const GetOptions(source: Source.cache)));
      } catch (_) {}
    }
    if (!mounted) return;
    _unreadAtOpen = n;
    _placeUnreadBar();
    _markRead();
  }

  Future<void> _scrollToUnread() async {
    // Lazily built list: walk up from the newest until the bar is laid out.
    for (var i = 0; i < 60; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_scroll.hasClients) return;
      final ctx = _unreadKey.currentContext;
      if (ctx != null) {
        await Scrollable.ensureVisible(
          // ignore: use_build_context_synchronously
          ctx,
          alignment: 0.15,
          duration: const Duration(milliseconds: 1),
        );
        return;
      }
      final pos = _scroll.position;
      if (pos.pixels >= pos.maxScrollExtent) return;
      _scroll.jumpTo(
        math.min(pos.maxScrollExtent, pos.pixels + pos.viewportDimension * 0.9),
      );
    }
  }

  /// The day of the message at the top of the list, shown in a pill while
  /// scrolling (hidden again shortly after it stops).
  void _updateFloatingDay() {
    final area = _listArea.currentContext?.findRenderObject();
    if (area is! RenderBox || !area.attached) return;
    final top = area.localToGlobal(Offset.zero).dy + 4;
    DateTime? day;
    for (final probe in _probes) {
      final box = probe.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final y = box.localToGlobal(Offset.zero).dy;
      if (y <= top && y + box.size.height > top) {
        day = probe.widget.date;
        break;
      }
    }
    if (day == null) return;
    _floatingHide?.cancel();
    _floatingHide = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _floatingVisible = false);
    });
    if (!_floatingVisible || !_sameDay(day, _floatingDay ?? day)) {
      setState(() {
        _floatingDay = day;
        _floatingVisible = true;
      });
    } else {
      _floatingDay = day;
    }
  }

  void _scrollToBottom() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      0,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  /// Nothing to be told about what is on screen (a call may cover it).
  void _clearNotifications() {
    if (CallSession.instance.showing) return;
    NotificationService.instance.clearConversationNotifications(_convId);
  }

  void _markRead() {
    if (!_resumed || !_loaded || _unreadAtOpen == null) return;
    if (CallSession.instance.showing) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    _repo.markRead(
      _convId,
      _isGroup,
      currentUnread: _unread,
      alreadyPublished: _read[_me] ?? 0,
    );
  }

  bool _isWaitingSchedule(MessageModel m) {
    if (m.senderId != _me) return false;
    final at = m.extra['sched'];
    return at is int && at > DateTime.now().millisecondsSinceEpoch;
  }

  bool get _canPin =>
      _canSend && (!_isGroup || (_group?.canEditInfo(_me) ?? false));

  /// Pins live on the chat / group document as message ids only: the text
  /// itself stays end-to-end encrypted on each phone.
  Future<void> _togglePin(MessageModel m) async {
    _clearSelection();
    final next = _pinned.contains(m.id)
        ? (_pinned.toList()..remove(m.id))
        : [m.id, ..._pinned].take(3).toList();
    try {
      await FirebaseFirestore.instance
          .collection(_isGroup ? 'groups' : 'chats')
          .doc(_convId)
          .set({'pinned': next}, SetOptions(merge: true));
    } catch (_) {
      if (mounted) showAppSnack(context, 'Could not pin'.tr, error: true);
    }
  }

  /// Bar under the top bar: the newest pinned message. With one pin, a
  /// tap jumps to it; with several, a list of all pins opens.
  Widget _pinnedBar() {
    if (_pinned.isEmpty) return const SizedBox.shrink();
    return FutureBuilder<MessageModel?>(
      future: _repo.getMessage(_pinned.first),
      builder: (context, snap) {
        final m = snap.data;
        if (m == null || m.isDeleted) return const SizedBox.shrink();
        final many = _pinned.length > 1;
        return Material(
          color: AppColors.surface,
          child: InkWell(
            onTap: many ? _showPins : () => _jumpTo(m.id),
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: AppColors.divider)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.push_pin_rounded,
                    size: 18,
                    color: AppColors.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (many)
                          Text(
                            '${_pinned.length} ${'pinned messages'.tr}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: AppColors.primary,
                            ),
                          ),
                        Text(
                          m.preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: AppColors.textPrimary),
                        ),
                      ],
                    ),
                  ),
                  if (many)
                    Icon(
                      Icons.format_list_bulleted_rounded,
                      size: 20,
                      color: AppColors.textSecondary,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Every pinned message; tap one to scroll to it, or unpin it.
  Future<void> _showPins() async {
    final pins = <MessageModel>[];
    for (final id in _pinned) {
      final m = await _repo.getMessage(id);
      if (m != null && !m.isDeleted) pins.add(m);
    }
    if (!mounted || pins.isEmpty) return;
    final chosen = await showModalBottomSheet<MessageModel>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Pinned messages'.tr,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            for (final m in pins)
              ListTile(
                leading: CircleAvatar(
                  backgroundColor: AppColors.primary.withValues(alpha: 0.12),
                  child: const Icon(
                    Icons.push_pin_rounded,
                    color: AppColors.primary,
                    size: 20,
                  ),
                ),
                title: Text(
                  m.preview,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${m.senderId == _me ? 'You'.tr : (_nameOf(m.senderId) ?? '')}'
                  ' · ${DateFormat('d MMM, h:mm a').format(m.timestamp)}',
                ),
                trailing: _canPin
                    ? IconButton(
                        tooltip: 'Unpin'.tr,
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () {
                          Navigator.pop(sheet);
                          _togglePin(m);
                        },
                      )
                    : null,
                onTap: () => Navigator.pop(sheet, m),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (chosen != null && mounted) await _jumpTo(chosen.id);
  }

  /// Messages of album [id] in list order (newest first).
  List<MessageModel> _albumMembers(String id) =>
      _messages.where((x) => x.extra['al'] == id && !x.isDeleted).toList();

  void _openAlbumPhoto(MessageModel m) => _openMedia(m);

  /// Photos and videos of this chat, swipeable from [m].
  void _openMedia(MessageModel m) {
    final items = MediaViewerScreen.mediaOf(_messages);
    final index = items.indexWhere((x) => x.id == m.id);
    if (index < 0) return;
    Navigator.of(context).push(
      PageRouteBuilder(
        opaque: true,
        barrierColor: Colors.black,
        pageBuilder: (_, _, _) => MediaViewerScreen(
          items: items,
          initialIndex: index,
          senderOf: (x) =>
              x.senderId == _me ? 'You'.tr : (_nameOf(x.senderId) ?? ''),
          onReply: _canSend ? _startReply : null,
          // Private mode: nothing leaves the chat.
          allowSharing: !_private,
          onShowInChat: (x) => _jumpTo(x.id),
          onDelete: (x) => _confirmDelete([x]),
        ),
        transitionsBuilder: (_, a, _, child) =>
            FadeTransition(opacity: a, child: child),
      ),
    );
  }

  Future<void> _openViewOnce(MessageModel m) async {
    final recipients = await _resolveRecipients();
    if (!mounted || recipients == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ViewOnceScreen(message: m, recipients: recipients),
      ),
    );
  }

  Future<void> _openSharedMedia() async {
    final id = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => ChatMediaScreen(convId: _convId, title: _title),
      ),
    );
    if (id != null && mounted) unawaited(_jumpTo(id));
  }

  Future<void> _jumpTo(String messageId) async {
    var index = _messages.indexWhere((m) => m.id == messageId);
    if (index < 0) {
      final target = await _repo.getMessage(messageId);
      if (!mounted) return;
      if (target == null || target.convId != _convId) {
        showAppSnack(context, 'That message is no longer on this device'.tr);
        return;
      }
      final upTo = await _repo.since(
        _convId,
        target.timestamp.millisecondsSinceEpoch,
      );
      _window = math.max(_window, upTo.length + 20);
      await _reload();
      if (!mounted) return;
      index = _messages.indexWhere((m) => m.id == messageId);
      if (index < 0) return;
    }

    setState(() => _highlightId = messageId);

    // Lazily built list: start from the newest message (the quote may be
    // below the current view) and walk up until it has been laid out.
    if (_scroll.hasClients && _jumpKey.currentContext == null) {
      _scroll.jumpTo(0);
    }
    for (var i = 0; i < 80; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_scroll.hasClients) return;
      final ctx = _jumpKey.currentContext;
      if (ctx != null) {
        await Scrollable.ensureVisible(
          // Looked up after the await, on a State we just checked is mounted.
          // ignore: use_build_context_synchronously
          ctx,
          alignment: 0.5,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOut,
        );
        break;
      }
      final pos = _scroll.position;
      if (pos.pixels >= pos.maxScrollExtent) break;
      _scroll.jumpTo(
        math.min(pos.maxScrollExtent, pos.pixels + pos.viewportDimension * 0.9),
      );
    }

    Future.delayed(const Duration(milliseconds: 1800), () {
      if (mounted && _highlightId == messageId) {
        setState(() => _highlightId = null);
      }
    });
  }

  // ── Names ──────────────────────────────────────────────────────────────────

  /// Joined / left / removed, as the user may see them (someone who left
  /// sees only what happened until then). Nothing from before the user
  /// deleted the group from their chat list.
  List<GroupEvent> get _events {
    if (!_isGroup) return const [];
    final cleared = AppSettings.instance.clearedGroups[_convId] ?? 0;
    return [
      for (final e in [
        ...?_group?.eventsFor(_me),
        ...AdminEvents.of(_me, _convId),
      ])
        if (e.at > cleared) e,
    ];
  }

  /// What else happened in the chat, oldest first: calls, and in a group
  /// who joined, left and so on.
  List<_ChatEvent> get _chatEvents {
    final events = _events;
    if (events.isEmpty && _calls.isEmpty) return const [];
    final exit = _isGroup ? _group?.exitOf(_me) : null;
    return [
      for (final e in events) _ChatEvent(e.at, event: e),
      for (final c in _calls)
        if (exit == null || c.time.millisecondsSinceEpoch <= exit.at)
          _ChatEvent(c.time.millisecondsSinceEpoch, call: c),
    ]..sort((a, b) => a.at.compareTo(b.at));
  }

  /// Of [all], those after [after] (exclusive) and up to [upTo] (inclusive),
  /// in ms.
  static List<_ChatEvent> _eventsBetween(
    List<_ChatEvent> all,
    int? after,
    int? upTo,
  ) => [
    for (final e in all)
      if ((after == null || e.at > after) && (upTo == null || e.at <= upTo)) e,
  ];

  Widget _eventRow(_ChatEvent e) {
    final call = e.call;
    if (call == null) return _EventBanner(text: _eventText(e.event!));
    return IgnorePointer(
      ignoring: _selecting,
      child: CallBubble(
        call: call,
        ongoing: call.id == _ongoingCall,
        callerName: call.isGroup && !call.outgoing && call.peer != null
            ? _nameOf(call.peer!)
            : null,
        sentGradient: _theme?.gradient,
        receivedColor: _theme?.received,
        onTap: _canSend || call.id == _ongoingCall
            ? () => _callAgain(call)
            : null,
        onLongPress: () => _removeCall(call),
      ),
    );
  }

  String _eventText(GroupEvent e) {
    String name(String uid) =>
        uid == _me ? 'You'.tr : (_nameOf(uid) ?? 'Someone'.tr);
    final who = name(e.uid);
    final by = e.by.isEmpty ? '' : name(e.by);
    switch (e.type) {
      case 'left':
        return e.uid == _me ? 'You left'.tr : '$who ${'left'.tr}';
      case 'removed':
        if (by.isEmpty) {
          return e.uid == _me
              ? 'You were removed'.tr
              : '$who ${'was removed'.tr}';
        }
        if (e.uid == _me) return '$by ${'removed you'.tr}';
        return '$by ${'removed'.tr} $who';
      case 'created':
        final title = _group?.name ?? '';
        final what = title.isEmpty
            ? 'created this group'.tr
            : '${'created group'.tr} "$title"';
        return e.uid == _me ? '${'You'.tr} $what' : '$who $what';
      case 'admin':
        return "You're now an admin".tr;
      case 'unadmin':
        return "You're no longer an admin".tr;
      case 'joined':
        return e.uid == _me
            ? "You joined using this group's invite link".tr
            : "$who ${"joined using this group's invite link".tr}";
      default: // added
        if (by.isEmpty) return '$who ${'was added'.tr}';
        if (e.uid == _me) return '$by ${'added you'.tr}';
        return '$by ${'added'.tr} $who';
    }
  }

  /// Banners for [events], with a day chip wherever the day changes from
  /// [dayBefore].
  List<Widget> _eventRows(List<_ChatEvent> events, DateTime? dayBefore) {
    final out = <Widget>[];
    var day = dayBefore;
    for (final e in events) {
      if (day == null || !_sameDay(day, e.time)) {
        out.add(_DateChip(date: e.time));
        day = e.time;
      }
      out.add(_eventRow(e));
    }
    return out;
  }

  String? _nameOf(String uid) {
    if (uid == _me) return 'You'.tr;
    if (!_isGroup) return _peer?.name;
    final known = UserCache.instance.peek(uid)?.name ?? _names[uid];
    if (known != null) return known;
    _names[uid] = '…';
    UserCache.instance.get(uid).then((user) {
      if (!mounted) return;
      setState(() => _names[uid] = user?.name ?? 'Unknown'.tr);
    });
    return '…';
  }

  String get _title => _isGroup
      ? (_group?.name ?? 'Group')
      : _isSelf
      ? '${_peer?.name ?? ''} (${'You'.tr})'
      : (_peer?.name ?? '');

  // ── Sending ────────────────────────────────────────────────────────────────

  Future<List<String>?> _resolveRecipients() async {
    if (!_isGroup) return _recipients;
    var group = _group;
    group ??= await _firestore.getGroup(_convId);
    if (group == null) return null;
    return group.members.where((u) => u != _me).toList();
  }

  Future<void> _send({
    required MessageType type,
    String text = '',
    String? mediaUrl,
    String? thumbnailUrl,
    String? mediaKey,
    File? localFile,
    Uint8List? localThumbnail,
    Map<String, dynamic> extra = const {},
    DateTime? sendAt,
  }) async {
    final recipients = await _resolveRecipients();
    if (!mounted) return;
    if (recipients == null) {
      showAppSnack(context, 'This group no longer exists'.tr, error: true);
      return;
    }
    final reply = _replyTo;
    if (reply != null) {
      setState(() {
        _replyTo = null;
        _replyName = null;
      });
    }
    await _repo.send(
      convId: _convId,
      isGroup: _isGroup,
      recipients: recipients,
      type: type,
      text: text,
      mediaUrl: mediaUrl,
      thumbnailUrl: thumbnailUrl,
      mediaKey: mediaKey,
      localFile: localFile,
      localThumbnail: localThumbnail,
      replyTo: reply,
      extra: extra,
      ttlSeconds: _ttl,
      sendAt: sendAt,
    );
  }

  // ── Message reminders ──────────────────────────────────────────────────────

  /// "Remind me": a notification on this phone at the chosen time that
  /// opens this chat at the message (or cancels the one already set).
  Future<void> _remindMe(MessageModel m) async {
    _clearSelection();
    final reminders = ReminderService.instance;
    await reminders.load();
    if (!mounted) return;
    final existing = reminders.of(m.id);
    final now = DateTime.now();
    final tonight = DateTime(now.year, now.month, now.day, 20);
    final tomorrow = DateTime(now.year, now.month, now.day + 1, 9);
    final choice = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Remind me'.tr,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            if (existing != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${'Reminder set for'.tr} '
                  '${DateFormat('d MMM, h:mm a').format(existing)}',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ),
            const SizedBox(height: 8),
            for (final (label, at) in [
              ('In 1 hour'.tr, now.add(const Duration(hours: 1))),
              ('In 3 hours'.tr, now.add(const Duration(hours: 3))),
              if (tonight.isAfter(now.add(const Duration(minutes: 30))))
                ('Tonight, 8 PM'.tr, tonight),
              ('Tomorrow, 9 AM'.tr, tomorrow),
            ])
              ListTile(
                leading: const Icon(Icons.alarm_rounded),
                title: Text(label),
                subtitle: Text(DateFormat('EEE d MMM, h:mm a').format(at)),
                onTap: () => Navigator.pop(sheet, at),
              ),
            ListTile(
              leading: const Icon(Icons.edit_calendar_rounded),
              title: Text('Pick a date and time'.tr),
              onTap: () => Navigator.pop(sheet, 'pick'),
            ),
            if (existing != null)
              ListTile(
                leading: Icon(Icons.alarm_off_rounded, color: AppColors.error),
                title: Text(
                  'Cancel reminder'.tr,
                  style: TextStyle(color: AppColors.error),
                ),
                onTap: () => Navigator.pop(sheet, 'cancel'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'cancel') {
      await reminders.cancel(m.id);
      if (mounted) showAppSnack(context, 'Reminder cancelled'.tr);
      return;
    }
    DateTime? at = choice is DateTime ? choice : null;
    if (choice == 'pick') {
      final day = await showDatePicker(
        context: context,
        initialDate: now,
        firstDate: now,
        lastDate: now.add(const Duration(days: 365)),
        helpText: 'Remind me on'.tr,
      );
      if (day == null || !mounted) return;
      final time = await showTimePicker(
        context: context,
        initialTime: TimeOfDay.fromDateTime(now.add(const Duration(hours: 1))),
        helpText: 'Remind me at'.tr,
      );
      if (time == null || !mounted) return;
      at = DateTime(day.year, day.month, day.day, time.hour, time.minute);
    }
    if (at == null || !at.isAfter(DateTime.now())) {
      if (mounted) showAppSnack(context, 'Choose a time in the future'.tr);
      return;
    }
    try {
      await reminders.set(
        m,
        at,
        chatName: _title,
        peerUid: _isGroup ? null : widget.peerUid,
      );
      if (mounted) {
        showAppSnack(
          context,
          '${'I will remind you'.tr} ${DateFormat('EEE d MMM, h:mm a').format(at)}',
        );
      }
    } catch (e) {
      debugPrint('reminder failed: $e');
      if (mounted) {
        showAppSnack(context, 'Could not set the reminder'.tr, error: true);
      }
    }
  }

  /// Long-press on Send: pick when the message goes out.
  Future<void> _scheduleText(String text) async {
    final at = await _pickSendTime();
    if (at == null || !mounted) return;
    // Same as sending now (link card, @-mentions), just later.
    await _sendText(text, sendAt: at);
    if (mounted) {
      showAppSnack(
        context,
        '${'Scheduled for'.tr} ${DateFormat('d MMM, h:mm a').format(at)}',
      );
    }
  }

  /// Picks a day and time in the future (null if cancelled or in the past).
  Future<DateTime?> _pickSendTime({DateTime? initial}) async {
    final now = DateTime.now();
    final start = initial ?? now.add(const Duration(minutes: 5));
    final day = await showDatePicker(
      context: context,
      initialDate: start,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      helpText: 'Send on'.tr,
    );
    if (day == null || !mounted) return null;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(start),
      helpText: 'Send at'.tr,
    );
    if (time == null || !mounted) return null;
    final at = DateTime(day.year, day.month, day.day, time.hour, time.minute);
    if (!at.isAfter(DateTime.now().add(const Duration(minutes: 1)))) {
      showAppSnack(context, 'Choose a time in the future'.tr);
      return null;
    }
    return at;
  }

  /// This chat's messages waiting to be sent: send now, change the time or
  /// cancel them.
  Future<void> _showScheduled() async {
    final list = await _repo.scheduled(_convId);
    if (!mounted) return;
    if (list.isEmpty) {
      showAppSnack(
        context,
        'No scheduled messages. Long-press Send to schedule one.'.tr,
      );
      return;
    }
    final when = DateFormat('d MMM, h:mm a');
    final picked = await showModalBottomSheet<(MessageModel, String)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheet).height * 0.7,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              ListTile(
                title: Text(
                  'Scheduled messages'.tr,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 18,
                  ),
                ),
              ),
              for (final m in list)
                ListTile(
                  leading: const Icon(
                    Icons.schedule_send_rounded,
                    color: AppColors.primary,
                  ),
                  title: Text(
                    m.content.isEmpty ? m.replyLabel : m.content,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    when.format(
                      DateTime.fromMillisecondsSinceEpoch(
                        m.extra['sched'] as int,
                      ),
                    ),
                  ),
                  trailing: PopupMenuButton<String>(
                    onSelected: (a) => Navigator.pop(sheet, (m, a)),
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'now', child: Text('Send now'.tr)),
                      PopupMenuItem(
                        value: 'time',
                        child: Text('Change time'.tr),
                      ),
                      PopupMenuItem(value: 'cancel', child: Text('Cancel'.tr)),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final (m, action) = picked;
    try {
      switch (action) {
        case 'now':
          await _repo.reschedule(m, DateTime.now());
          if (mounted) showAppSnack(context, 'Sending now'.tr);
        case 'time':
          final at = await _pickSendTime(
            initial: DateTime.fromMillisecondsSinceEpoch(
              m.extra['sched'] as int,
            ),
          );
          if (at == null) return;
          await _repo.reschedule(m, at);
          if (mounted) {
            showAppSnack(
              context,
              '${'Scheduled for'.tr} ${DateFormat('d MMM, h:mm a').format(at)}',
            );
          }
        case 'cancel':
          await _repo.cancelScheduled(m);
          if (mounted) showAppSnack(context, 'Scheduled message cancelled'.tr);
      }
    } catch (_) {
      if (mounted) showAppSnack(context, 'Could not change it'.tr, error: true);
    }
  }

  /// Who [text] @-mentions in this group (uids; "*" for @everyone). Sent as
  /// plain metadata so a muted member is still notified when mentioned.
  List<String> _mentionsIn(String text) {
    if (!_isGroup) return const [];
    final names = RegExp(
      r'@([a-zA-Z0-9._]{3,20})',
    ).allMatches(text).map((m) => m.group(1)!.toLowerCase()).toSet();
    if (names.isEmpty) return const [];
    if (names.contains('everyone')) return const ['*'];
    return [
      for (final uid in _group?.members ?? const <String>[])
        if (names.contains(UserCache.instance.peek(uid)?.username)) uid,
    ];
  }

  Future<void> _sendText(String text, {DateTime? sendAt}) async {
    if (text.trim().isEmpty) return;
    // A link gets a small title card, looked up here (on the sender's phone)
    // and sent inside the encrypted message.
    final preview = LinkPreview.firstUrl(text) == null
        ? null
        : await LinkPreview.fetch(text);
    final mentions = _mentionsIn(text);
    await _send(
      type: MessageType.text,
      text: text,
      extra: {'lp': ?preview, if (mentions.isNotEmpty) 'mn': mentions},
      sendAt: sendAt,
    );
  }

  // ── Voice message ──────────────────────────────────────────────────────────
  Future<void> _recordVoice() async {
    FocusScope.of(context).unfocus();
    final recording = await showVoiceRecorder(context);
    if (recording == null || !mounted) return;
    // In the chat at once; the bubble shows the upload.
    await _send(
      type: MessageType.audio,
      localFile: recording.file,
      extra: {'d': recording.durationMs, 'w': recording.waveform},
    );
  }

  // ── Document ───────────────────────────────────────────────────────────────
  /// Like WhatsApp. Large files are encrypted and uploaded in pieces.
  static const int _maxFileBytes = 2 * 1024 * 1024 * 1024;

  Future<void> _sendDocument() async {
    try {
      final picked = await FilePicker.pickFiles(type: FileType.any);
      if (picked.isEmpty || !mounted) return;
      final chosen = picked.first;
      final path = chosen.path;
      if (path == null) return;
      final size = await File(path).length();
      if (!mounted) return;
      if (size > _maxFileBytes) {
        showAppSnack(context, 'Files can be up to 2 GB'.tr, error: true);
        return;
      }
      await _send(
        type: MessageType.file,
        text: chosen.name,
        localFile: File(path),
        extra: {'name': chosen.name, 'size': size},
      );
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Could not send the file'.tr, error: true);
      }
    }
  }

  // ── Location ───────────────────────────────────────────────────────────────
  Future<void> _sendLocation() async {
    try {
      if (!await LocationPickerScreen.ensurePermission(context)) return;
      if (!mounted) return;
      final pick = await Navigator.push<LocationPick>(
        context,
        MaterialPageRoute(
          builder: (_) => LocationPickerScreen(chatName: _title),
        ),
      );
      if (pick == null || !mounted) return;

      final length = pick.liveFor;
      if (length == null) {
        await _send(
          type: MessageType.location,
          text: 'Location'.tr,
          extra: {'lat': pick.lat, 'lng': pick.lng},
        );
        return;
      }
      // Live: positions keep flowing, encrypted with a key that travels in
      // this (end-to-end encrypted) message.
      final extra = await LiveLocationService.instance.start(
        convId: _convId,
        length: length,
        first: pick.position!,
      );
      await _send(
        type: MessageType.location,
        text: 'Live location'.tr,
        extra: extra,
      );
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Could not get your location'.tr, error: true);
      }
    }
  }

  // ── Contact ────────────────────────────────────────────────────────────────
  Future<void> _sendContact() async {
    try {
      // The phone's own contact picker: only the chosen contact is shared
      // with the app, no access to the whole address book is needed.
      final contact = await FlutterContacts.native.showPicker(
        properties: {ContactProperty.name, ContactProperty.phone},
      );
      if (contact == null || !mounted) return;
      final phones = [
        for (final p in contact.phones)
          if (p.number.trim().isNotEmpty) p.number.trim(),
      ];
      final name = (contact.displayName ?? '').trim();
      if (phones.isEmpty) {
        showAppSnack(context, 'That contact has no phone number'.tr);
        return;
      }
      await _send(
        type: MessageType.contact,
        text: name.isEmpty ? phones.first : name,
        extra: {'name': name.isEmpty ? phones.first : name, 'phones': phones},
      );
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Could not open your contacts'.tr, error: true);
      }
    }
  }

  // ── Poll ───────────────────────────────────────────────────────────────────
  Future<void> _createPoll() async {
    final poll = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _PollComposer(),
    );
    if (poll == null) return;
    await _send(type: MessageType.poll, text: poll['q'] as String, extra: poll);
  }

  // ── Shared albums (groups) ─────────────────────────────────────────────────
  Future<void> _createSharedAlbum() async {
    final controller = TextEditingController();
    final title = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('New shared album'.tr),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Everyone in the group can add photos to it.'.tr,
              style: TextStyle(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: controller,
              autofocus: true,
              maxLength: 60,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                hintText: 'Album name, like "Goa trip"'.tr,
              ),
              onSubmitted: (v) => Navigator.pop(dialog, v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog, controller.text),
            child: Text('Create'.tr),
          ),
        ],
      ),
    );
    controller.dispose();
    final name = title?.trim() ?? '';
    if (name.isEmpty) return;
    await _send(
      type: MessageType.text,
      // What older apps show.
      text: '📸 ${'Shared album'.tr}: $name',
      extra: {'kind': 'galbum', 't': name},
    );
  }

  /// Picks photos and sends each into [album] (they show in the chat too).
  Future<void> _addToAlbum(MessageModel album) async {
    final List<XFile> picked;
    try {
      picked = await _picker.pickMultiImage(limit: 30);
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Could not open your photos'.tr, error: true);
      }
      return;
    }
    if (picked.isEmpty || !mounted) return;
    final name = (album.extra['t'] ?? '').toString();
    for (var i = 0; i < picked.length; i++) {
      await _send(
        type: MessageType.image,
        localFile: File(picked[i].path),
        text: i == 0 ? '📸 ${'Added to'.tr} “$name”' : '',
        extra: {'gal': album.id},
      );
    }
    if (mounted) {
      showAppSnack(
        context,
        '${picked.length} ${picked.length == 1 ? 'photo'.tr : 'photos'.tr} '
        '${'added to'.tr} “$name”',
      );
    }
  }

  void _openAlbum(MessageModel album) {
    _clearSelection();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SharedAlbumScreen(
          convId: _convId,
          album: album,
          onAdd: _canSend ? () => _addToAlbum(album) : null,
          onShowInChat: (id) => _jumpTo(id),
        ),
      ),
    );
  }

  Future<void> _showAlbums() async {
    final albums = await _repo.albumsOf(_convId);
    if (!mounted) return;
    final picked = await showModalBottomSheet<MessageModel>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Shared albums'.tr,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            if (albums.isEmpty)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Text(
                  'No albums yet. Create one from the attach menu (+).'.tr,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final a in albums)
                    ListTile(
                      leading: const Icon(Icons.photo_album_rounded),
                      title: Text((a.extra['t'] ?? 'Album').toString()),
                      subtitle: Text(
                        '${_nameOf(a.senderId) ?? ''} · '
                        '${DateFormat('d MMM yyyy').format(a.timestamp)}',
                      ),
                      onTap: () => Navigator.pop(sheet, a),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked != null && mounted) _openAlbum(picked);
  }

  // ── Checklist ──────────────────────────────────────────────────────────────
  Future<void> _createChecklist() async {
    final list = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _ChecklistComposer(),
    );
    if (list == null) return;
    await _send(type: MessageType.poll, text: list['q'] as String, extra: list);
  }

  Future<void> _onChecklist(MessageModel m, Map<String, dynamic> action) async {
    final recipients = await _resolveRecipients();
    if (recipients == null) return;
    if (action['c'] == 'check') {
      await _repo.checkItem(
        m,
        action['k'] as String,
        action['v'] == true,
        recipients,
      );
      return;
    }
    if (!mounted) return;
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Add item'.tr),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 200,
          textCapitalization: TextCapitalization.sentences,
          onSubmitted: (v) => Navigator.pop(dialog, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog, controller.text),
            child: Text('Add'.tr),
          ),
        ],
      ),
    );
    controller.dispose();
    if (text == null || text.trim().isEmpty) return;
    await _repo.addChecklistItem(m, text, recipients);
  }

  Future<void> _vote(MessageModel poll, List<int> choices) async {
    final recipients = await _resolveRecipients();
    if (recipients != null) await _repo.vote(poll, choices, recipients);
  }

  /// Preview, edit, caption, quality and "view once" on one screen, then
  /// sent: photos of one pick go as an album, videos one by one.
  Future<void> _composeAndSend(List<ComposerItem> items) async {
    if (items.isEmpty || !mounted) return;
    final result = await composeMedia(
      context,
      items: items,
      sendTo: _isGroup ? _group?.name : _peer?.name,
    );
    if (result == null || !mounted) return;
    final photos = result.items.where((i) => !i.isVideo).toList();
    final videos = result.items.where((i) => i.isVideo).toList();
    var captionUsed = false;
    String takeCaption() {
      if (captionUsed) return '';
      captionUsed = true;
      return result.caption;
    }

    try {
      if (photos.length > 1) {
        // Separate photos that the chat shows as one grid.
        final id = DateTime.now().microsecondsSinceEpoch.toString();
        for (var i = 0; i < photos.length; i++) {
          await _send(
            type: MessageType.image,
            // The caption goes with the first photo of the album.
            text: i == 0 ? takeCaption() : '',
            localFile: photos[i].file,
            extra: {
              'al': id,
              'ai': i,
              'an': photos.length,
              if (result.hd) 'hd': true,
            },
          );
        }
      } else if (photos.length == 1) {
        await _send(
          type: MessageType.image,
          text: takeCaption(),
          localFile: photos.first.file,
          extra: {if (result.hd) 'hd': true, if (result.viewOnce) 'vo': true},
        );
      }
      for (final v in videos) {
        // The cover picture shows in the bubble while the video uploads.
        final thumbnail = await _storage.videoThumbnailBytes(v.file.path);
        await _send(
          type: MessageType.video,
          text: takeCaption(),
          localFile: v.file,
          localThumbnail: thumbnail,
          extra: {if (result.hd) 'hd': true, if (result.viewOnce) 'vo': true},
        );
      }
    } catch (e) {
      if (mounted) {
        showAppSnack(context, 'Could not send. Try again.'.tr, error: true);
      }
    }
  }

  Future<void> _pickAndSendImage(ImageSource source) async {
    try {
      final List<XFile> picked;
      if (source == ImageSource.gallery) {
        // Photos and videos together, like the system gallery.
        picked = await _picker.pickMultipleMedia(limit: 30);
      } else {
        final one = await _picker.pickImage(source: source);
        picked = one == null ? const [] : [one];
      }
      if (picked.isEmpty || !mounted) return;
      await _composeAndSend([
        for (final p in picked)
          ComposerItem(File(p.path), isVideo: _isVideoPath(p)),
      ]);
    } catch (e) {
      if (mounted) {
        showAppSnack(context, 'Could not send the photo'.tr, error: true);
      }
    }
  }

  static bool _isVideoPath(XFile f) {
    final mime = f.mimeType ?? '';
    if (mime.startsWith('video/')) return true;
    final p = f.path.toLowerCase();
    return p.endsWith('.mp4') ||
        p.endsWith('.mov') ||
        p.endsWith('.3gp') ||
        p.endsWith('.webm') ||
        p.endsWith('.mkv');
  }

  Future<void> _pickAndSendVideo(ImageSource source) async {
    try {
      final picked = await _picker.pickVideo(
        source: source,
        maxDuration: const Duration(minutes: 5),
      );
      if (picked == null || !mounted) return;
      await _composeAndSend([ComposerItem(File(picked.path), isVideo: true)]);
    } catch (e) {
      if (mounted) {
        showAppSnack(context, 'Could not send the video'.tr, error: true);
      }
    }
  }

  Future<void> _handleKeyboardMedia(KeyboardInsertedContent data) async {
    final bytes = data.data;
    if (bytes == null) return;
    try {
      final tempDir = await getTemporaryDirectory();
      final isGif = data.mimeType.contains('gif');
      final file = File(
        '${tempDir.path}/kb_${DateTime.now().millisecondsSinceEpoch}.${isGif ? 'gif' : 'png'}',
      );
      await file.writeAsBytes(bytes);
      await _send(
        type: isGif ? MessageType.gif : MessageType.image,
        localFile: file,
      );
    } catch (_) {
      if (mounted) showAppSnack(context, 'Could not send that'.tr, error: true);
    }
  }

  Future<void> _handleMediaUrl(String url) async {
    final lower = url.toLowerCase();
    final isGif =
        lower.endsWith('.gif') ||
        lower.contains('tenor.com') ||
        lower.contains('klipy.com') ||
        lower.contains('giphy.com');
    await _send(
      type: isGif ? MessageType.gif : MessageType.image,
      mediaUrl: url,
    );
  }

  void _showAttachSheet() {
    FocusScope.of(context).unfocus();
    showModalBottomSheet(
      context: context,
      builder: (sheetContext) {
        Widget option(
          int i,
          IconData icon,
          String label,
          Color color,
          VoidCallback onTap,
        ) {
          return FadeSlideIn(
            index: i,
            from: const Offset(0, 0.35),
            child: PressableScale(
              onTap: () {
                Navigator.pop(sheetContext);
                onTap();
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 58,
                    height: 58,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.14),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(icon, color: color, size: 27),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.divider,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Share'.tr,
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 22),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    option(
                      0,
                      Icons.photo_camera_rounded,
                      'Camera'.tr,
                      const Color(0xFF5B5BD6),
                      () => _pickAndSendImage(ImageSource.camera),
                    ),
                    option(
                      1,
                      Icons.videocam_rounded,
                      'Record'.tr,
                      const Color(0xFFE5484D),
                      () => _pickAndSendVideo(ImageSource.camera),
                    ),
                    option(
                      2,
                      Icons.photo_library_rounded,
                      'Photo'.tr,
                      const Color(0xFF30A46C),
                      () => _pickAndSendImage(ImageSource.gallery),
                    ),
                    option(
                      3,
                      Icons.video_library_rounded,
                      'Video'.tr,
                      const Color(0xFFF76B15),
                      () => _pickAndSendVideo(ImageSource.gallery),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    option(
                      4,
                      Icons.insert_drive_file_rounded,
                      'Document'.tr,
                      const Color(0xFF0090FF),
                      _sendDocument,
                    ),
                    option(
                      5,
                      Icons.location_on_rounded,
                      'Location'.tr,
                      const Color(0xFF12A594),
                      _sendLocation,
                    ),
                    option(
                      6,
                      Icons.person_rounded,
                      'Contact'.tr,
                      const Color(0xFF8E4EC6),
                      _sendContact,
                    ),
                    option(
                      7,
                      Icons.poll_rounded,
                      'Poll'.tr,
                      const Color(0xFFAD7F58),
                      _createPoll,
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    option(
                      8,
                      Icons.gif_box_rounded,
                      'GIF'.tr,
                      const Color(0xFFD6409F),
                      () => _sendGifOrSticker(stickers: false),
                    ),
                    option(
                      9,
                      Icons.emoji_emotions_rounded,
                      'Sticker'.tr,
                      const Color(0xFFD4A20B),
                      () => _sendGifOrSticker(stickers: true),
                    ),
                    option(
                      10,
                      Icons.checklist_rounded,
                      'Checklist'.tr,
                      const Color(0xFF3E63DD),
                      _createChecklist,
                    ),
                    if (_isGroup)
                      option(
                        11,
                        Icons.photo_album_rounded,
                        'Album'.tr,
                        const Color(0xFFE54666),
                        _createSharedAlbum,
                      )
                    else
                      // Keep the row aligned with the rows above.
                      const SizedBox(width: 58),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _sendGifOrSticker({required bool stickers}) async {
    final picked = await showGifStickerSheet(
      context,
      startWithStickers: stickers,
    );
    if (picked == null || !mounted) return;
    await _send(
      type: picked.isGif ? MessageType.gif : MessageType.sticker,
      localFile: picked.file,
    );
  }

  // ── Selection actions ──────────────────────────────────────────────────────

  List<MessageModel> get _selectedMessages =>
      _messages.where((m) => _selected.contains(m.id)).toList();

  void _toggleSelect(MessageModel m) {
    HapticFeedback.selectionClick();
    setState(() {
      if (!_selected.remove(m.id)) _selected.add(m.id);
    });
  }

  void _clearSelection() => setState(_selected.clear);

  void _startReply(MessageModel m) {
    if (m.isDeleted) return;
    HapticFeedback.lightImpact();
    setState(() {
      _replyTo = m;
      _replyName = _nameOf(m.senderId) ?? 'Unknown'.tr;
      _selected.clear();
    });
  }

  Future<void> _deleteSelected() async {
    final messages = _selectedMessages;
    if (messages.isEmpty) return;
    await _confirmDelete(messages);
  }

  /// Asks how to delete [messages] and does it; true if they were deleted.
  Future<bool> _confirmDelete(List<MessageModel> messages) async {
    if (messages.isEmpty) return false;
    // Scheduled and not sent yet: cancelling is all there is to do.
    final waiting = messages.where(_isWaitingSchedule).toList();
    if (waiting.length == messages.length) {
      for (final m in waiting) {
        await _repo.cancelScheduled(m);
      }
      _clearSelection();
      if (mounted) showAppSnack(context, 'Scheduled message cancelled'.tr);
      return true;
    }
    final allMine = messages.every((m) => m.senderId == _me && !m.isDeleted);
    final count = messages.length;

    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                child: Text(
                  'Delete $count message${count > 1 ? 's' : ''}?',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (allMine)
                ListTile(
                  leading: const Icon(
                    Icons.delete_forever_rounded,
                    color: AppColors.error,
                  ),
                  title: Text('Delete for everyone'.tr),
                  subtitle: Text('Removes it from their phone too'.tr),
                  onTap: () => Navigator.pop(ctx, 'everyone'),
                ),
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded),
                title: Text('Delete for me'.tr),
                subtitle: Text('Only removed from this phone'.tr),
                onTap: () => Navigator.pop(ctx, 'me'),
              ),
              ListTile(
                leading: const Icon(Icons.close_rounded),
                title: Text('Cancel'.tr),
                onTap: () => Navigator.pop(ctx),
              ),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return false;

    _clearSelection();
    if (choice == 'everyone') {
      final recipients = await _resolveRecipients() ?? const <String>[];
      await _repo.deleteForEveryone(messages, recipients);
    } else {
      await _repo.deleteForMe(messages);
    }
    return true;
  }

  Future<void> _clearChat() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Clear this chat?'.tr),
        content: const Text(
          'All messages in this chat will be removed from this phone. '
          'The other person keeps their copy.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Clear'.tr, style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (ok == true) await _repo.clearConversation(_convId);
  }

  Future<void> _showSecurityCode() async {
    final code = await E2eService.instance.securityCode(_me, widget.peerUid!);
    if (!mounted) return;
    final name = _peer?.name ?? 'this person';
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Verify encryption'.tr),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              code == null
                  ? '$name has not set up encryption yet.'
                  : 'Messages and calls with $name are end-to-end encrypted. '
                        'Compare this code with the one on their phone. If '
                        'they match, nobody can be reading in between.',
              style: const TextStyle(fontSize: 14, height: 1.45),
            ),
            if (code != null) ...[
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.surfaceTint,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: SelectableText(
                  code,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 17,
                    height: 1.6,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Done'.tr),
          ),
        ],
      ),
    );
  }

  static const List<String> _quickReactions = [
    '👍',
    '❤️',
    '😂',
    '😮',
    '😢',
    '🙏',
    '🔥',
    '🎉',
  ];

  /// "+" after the quick reactions: react with any emoji.
  Future<void> _reactWithAny(MessageModel m) async {
    _clearSelection();
    final emoji = await showEmojiPickerSheet(context);
    if (emoji == null || !mounted) return;
    await _react(m, m.reactions[_me] == emoji ? null : emoji);
  }

  /// Who reacted with what (tap the reactions under a message). Tapping
  /// my own row takes my reaction back.
  void _showReactions(MessageModel m) {
    final entries = m.reactions.entries.toList()
      ..sort((a, b) => a.key == _me ? -1 : (b.key == _me ? 1 : 0));
    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.6,
          ),
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
                child: Text(
                  '${'Reactions'.tr} · ${entries.length}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              for (final e in entries)
                ListTile(
                  title: Text(e.key == _me ? 'You'.tr : (_nameOf(e.key) ?? '')),
                  subtitle: e.key == _me && _canSend
                      ? Text('Tap to remove'.tr)
                      : null,
                  trailing: Text(e.value, style: const TextStyle(fontSize: 24)),
                  onTap: e.key == _me && _canSend
                      ? () {
                          Navigator.pop(ctx);
                          _react(m, null);
                        }
                      : null,
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  static const Duration _editWindow = Duration(minutes: 15);

  bool _canEdit(MessageModel m) =>
      m.senderId == _me &&
      (m.type == MessageType.text ||
          // A photo or video's caption.
          ((m.type == MessageType.image || m.type == MessageType.video) &&
              m.content.trim().isNotEmpty &&
              m.extra['vo'] != true)) &&
      m.extra['story'] == null &&
      // Not sent yet: the edit would reach the others before the message.
      !_isWaitingSchedule(m) &&
      !m.isDeleted &&
      m.status != MessageStatus.sending &&
      m.status != MessageStatus.failed &&
      DateTime.now().difference(m.timestamp) < _editWindow;

  Future<void> _react(MessageModel m, String? emoji) async {
    final recipients = await _resolveRecipients();
    if (recipients == null) return;
    HapticFeedback.lightImpact();
    await _repo.react(m, emoji, recipients);
  }

  Future<void> _editMessage(MessageModel m) async {
    _clearSelection();
    final controller = TextEditingController(text: m.content);
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          m.type == MessageType.text ? 'Edit message'.tr : 'Edit caption'.tr,
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 6,
          minLines: 1,
          textCapitalization: TextCapitalization.sentences,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: Text('Save'.tr),
          ),
        ],
      ),
    );
    if (text == null || text.isEmpty || text == m.content) return;
    if (!_canEdit(m)) {
      if (mounted) {
        showAppSnack(context, 'Messages can be edited for 15 minutes'.tr);
      }
      return;
    }
    final recipients = await _resolveRecipients();
    if (recipients != null) await _repo.editMessage(m, text, recipients);
  }

  /// Who has received and read one of my messages, and when.
  Future<void> _showInfo(MessageModel m) async {
    _clearSelection();
    final others = _recipients;
    final times = {
      for (final uid in others) uid: await _repo.receiptTimes(m, uid),
    };
    if (!mounted) return;
    final when = DateFormat('d MMM, h:mm a');
    bool hasRead(String uid) => (_read[uid] ?? 0) >= m.clientTs;
    bool hasGot(String uid) =>
        hasRead(uid) || (_delivered[uid] ?? 0) >= m.clientTs;
    final readBy = others.where(hasRead).toList();
    final deliveredTo = others.where((u) => hasGot(u) && !hasRead(u)).toList();
    final waiting = others.where((u) => !hasGot(u)).toList();

    Widget person(String uid, DateTime? at, IconData icon, Color color) =>
        ListTile(
          dense: true,
          leading: AppAvatar(
            imageUrl: UserCache.instance.peek(uid)?.profilePic,
            name: _nameOf(uid) ?? '',
            radius: 18,
          ),
          title: Text(_nameOf(uid) ?? ''),
          subtitle: at == null ? null : Text(when.format(at)),
          trailing: Icon(icon, size: 18, color: color),
        );

    Widget heading(String text, IconData icon, Color color) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Text(
            text,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.7,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              ListTile(
                title: Text(
                  'Message info'.tr,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 18,
                  ),
                ),
                subtitle: Text(
                  '${'Sent'.tr} ${when.format(m.timestamp)}'
                  '${m.isEdited ? ' · ${'edited'.tr}' : ''}',
                ),
              ),
              if (readBy.isNotEmpty) ...[
                heading(
                  'Read by'.tr,
                  Icons.done_all_rounded,
                  AppColors.primary,
                ),
                for (final uid in readBy)
                  person(
                    uid,
                    times[uid]?.read,
                    Icons.done_all_rounded,
                    AppColors.primary,
                  ),
              ],
              if (deliveredTo.isNotEmpty) ...[
                heading(
                  'Delivered to'.tr,
                  Icons.done_all_rounded,
                  AppColors.textSecondary,
                ),
                for (final uid in deliveredTo)
                  person(
                    uid,
                    times[uid]?.delivered,
                    Icons.done_all_rounded,
                    AppColors.textSecondary,
                  ),
              ],
              if (waiting.isNotEmpty) ...[
                heading(
                  'Not delivered yet'.tr,
                  Icons.done_rounded,
                  AppColors.textSecondary,
                ),
                for (final uid in waiting)
                  person(
                    uid,
                    null,
                    Icons.done_rounded,
                    AppColors.textSecondary,
                  ),
              ],
              if (_isGroup)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: Text(
                    'People who turned off read receipts show as delivered.'.tr,
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static String _ttlLabel(int seconds) {
    if (seconds >= 86400) {
      final days = seconds ~/ 86400;
      return switch (days) {
        1 => '24 hours'.tr,
        7 => '7 days'.tr,
        90 => '90 days'.tr,
        _ => '$days ${'days'.tr}',
      };
    }
    return '${seconds ~/ 3600} ${'hours'.tr}';
  }

  ChatTheme? get _theme => ChatTheme.of(_settings.chatThemes[_convId]);

  /// The colour standing for this chat's wallpaper in the theme sheet.
  Color get _wallpaperSwatch {
    final wp = _settings.wallpaperFor(_convId);
    if (wp == null || wp.isPhoto) {
      return AppColors.dark ? const Color(0xFF272A36) : const Color(0xFFE1E1EC);
    }
    return AppSettings.wallpaperColor(wp.color!);
  }

  void _pickTheme() {
    final current = _settings.chatThemes[_convId];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: double.infinity),
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Chat theme'.tr,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _settings.wallpaperFor(_convId) == null
                    ? 'Only for this chat, only on this phone.'.tr
                    : 'Your wallpaper stays; only the bubble colours change.'
                          .tr,
                style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
              ),
              const SizedBox(height: 16),
              GridView.count(
                crossAxisCount: 4,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 0.66,
                children: [
                  for (var i = -1; i < ChatTheme.all.length; i++)
                    _themeTile(sheet, i, (current ?? -1) == i),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// One choice in the theme sheet: the wallpaper with a received bubble
  /// (left) and a sent one (right).
  Widget _themeTile(BuildContext sheet, int i, bool selected) {
    final theme = i < 0 ? null : ChatTheme.all[i];
    Widget pill(Color? color, Gradient? gradient, double width) => Container(
      width: width,
      height: 14,
      decoration: BoxDecoration(
        color: color,
        gradient: gradient,
        borderRadius: BorderRadius.circular(7),
      ),
    );
    return GestureDetector(
      onTap: () {
        _settings.setChatTheme(_convId, i < 0 ? null : i);
        Navigator.pop(sheet);
      },
      child: Column(
        children: [
          Expanded(
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: _settings.wallpaperFor(_convId) == null
                    ? theme?.background ?? AppSettings.wallpaperColor(0)
                    : _wallpaperSwatch,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: selected ? AppColors.primary : AppColors.divider,
                  width: selected ? 2.5 : 1,
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: pill(
                      theme?.received ?? AppColors.chatBubbleReceived,
                      null,
                      30,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: pill(
                      null,
                      theme?.gradient ?? AppColors.brandGradient,
                      34,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            theme == null ? 'Default'.tr : theme.name.tr,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12),
          ),
        ],
      ),
    );
  }

  Future<void> _togglePrivate() async {
    final on = !_private;
    if (on) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          icon: const Icon(Icons.shield_rounded, color: AppColors.primary),
          title: Text('Turn on private mode?'.tr),
          content: Text(
            'Nobody in this chat can take screenshots or record the screen '
                    'while it is open. It is turned on for everyone in the chat.'
                .tr,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text('Cancel'.tr),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: Text('Turn on'.tr),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await FirebaseFirestore.instance
          .collection(_isGroup ? 'groups' : 'chats')
          .doc(_convId)
          .set({'privateMode': on}, SetOptions(merge: true));
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Something went wrong.'.tr, error: true);
      }
    }
  }

  Widget _privateBar() => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    color: AppColors.primary.withValues(alpha: 0.10),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Icon(Icons.shield_rounded, size: 16, color: AppColors.primary),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            'Private mode · screenshots are blocked'.tr,
            style: const TextStyle(
              fontSize: 12.5,
              color: AppColors.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );

  /// Shown while disappearing messages are on (tap to change the timer).
  Widget _disappearingBar() => InkWell(
    onTap: _pickDisappearing,
    child: Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      color: AppColors.primary.withValues(alpha: 0.10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.timer_outlined, size: 16, color: AppColors.primary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              '${'Disappearing messages'.tr} (${_ttlLabel(_ttl)})',
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Future<void> _pickDisappearing() async {
    const options = [0, 86400, 7 * 86400, 90 * 86400];
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                'Disappearing messages'.tr,
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
              ),
              subtitle: Text(
                'New messages in this chat remove themselves from everyone\'s '
                        'phone after the time you choose.'
                    .tr,
              ),
            ),
            for (final seconds in options)
              ListTile(
                leading: Icon(
                  seconds == _ttl
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  color: seconds == _ttl ? AppColors.primary : null,
                ),
                title: Text(seconds == 0 ? 'Off'.tr : _ttlLabel(seconds)),
                onTap: () => Navigator.pop(ctx, seconds),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || picked == _ttl) return;
    try {
      await _repo.setDisappearing(_convId, _isGroup, picked);
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Could not change the timer'.tr, error: true);
      }
    }
  }

  Future<void> _toggleChatLock() async {
    final locked = _settings.locked.contains(_convId);
    if (!await AppLock.isAvailable()) {
      if (mounted) {
        showAppSnack(
          context,
          'Set up a screen lock (PIN, fingerprint or face) on this phone first'
              .tr,
        );
      }
      return;
    }
    final ok = await AppLock.authenticate(
      locked ? 'Unlock this chat'.tr : 'Lock this chat'.tr,
    );
    if (!ok) return;
    _unlocked = true; // we are already inside
    await _settings.setLocked(_convId, !locked);
    if (mounted) {
      showAppSnack(
        context,
        locked
            ? 'Chat unlocked'.tr
            : 'Chat locked. Find it under "Locked chats" in the Chats tab.'.tr,
      );
    }
  }

  Future<void> _toggleBlock() async {
    final peer = widget.peerUid!;
    if (_blockedByMe) {
      await FirestoreService().unblock(peer);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Block ${_peer?.name ?? 'this person'}?'),
        content: Text(
          'They will be removed from your friends. Neither of you can send messages, calls or friend requests, and they will not see your photo, online status or stories. Your chat stays. They are not told that you blocked them.'
              .tr,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Block'.tr, style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (ok == true) await FirestoreService().block(me: _me, other: peer);
  }

  // ── Search ─────────────────────────────────────────────────────────────────

  void _onSearchChanged(String query) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 220), () async {
      final q = query.trim();
      final results = q.isEmpty
          ? const <MessageModel>[]
          : await _repo.search(_convId, q);
      if (mounted && _searching) setState(() => _searchResults = results);
    });
  }

  void _closeSearch() {
    setState(() {
      _searching = false;
      _searchResults = const [];
      _searchController.clear();
    });
  }

  // ── Calls ──────────────────────────────────────────────────────────────────

  Future<void> _startCall(CallType type) async {
    if (CallService.starting) return;
    final granted = type == CallType.video
        ? await PermissionService.requestCameraAndMicPermission(context)
        : await PermissionService.requestMicrophonePermission(context);
    if (!granted || !mounted) return;

    if (_isGroup) {
      final group = _group;
      if (group == null) return;
      final call = await startCallWithLoader(
        context,
        () => CallService().initiateGroupCall(groupId: group.id, type: type),
      );
      if (call == null) return;
      unawaited(CallLog.outgoing(call));
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => OutgoingCallScreen(
            call: call,
            groupName: group.name,
            groupImage: group.image,
          ),
        ),
      );
      return;
    }
    final peer =
        _peer ??
        UserCache.instance.peek(widget.peerUid!) ??
        await UserCache.instance
            .get(widget.peerUid!)
            .timeout(const Duration(seconds: 8), onTimeout: () => null);
    if (!mounted) return;
    if (peer == null) {
      showAppSnack(context, 'Could not start the call'.tr, error: true);
      return;
    }
    final call = await startCallWithLoader(
      context,
      () => CallService().initiateCall(receiverId: peer.uid, type: type),
    );
    if (call == null) return;
    unawaited(CallLog.outgoing(call));
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => OutgoingCallScreen(call: call, receiver: peer),
      ),
    );
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) =>
      // Above the chat's own header: the call going on, with anyone.
      CallBarFrame(child: _buildScreen(context));

  Widget _buildScreen(BuildContext context) {
    if (_needsUnlock) {
      return Scaffold(
        appBar: AppBar(title: Text('Locked chat'.tr)),
        body: EmptyState(
          icon: Icons.lock_rounded,
          title: 'This chat is locked'.tr,
          message: 'Use your fingerprint, face or PIN to open it.'.tr,
          action: ElevatedButton.icon(
            onPressed: _unlockChat,
            icon: const Icon(Icons.fingerprint_rounded),
            label: Text('Unlock'.tr),
            style: ElevatedButton.styleFrom(minimumSize: const Size(180, 50)),
          ),
        ),
      );
    }
    return PopScope(
      canPop: !_selecting && !_searching,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selecting) {
          _clearSelection();
        } else if (_searching) {
          _closeSearch();
        }
      },
      // The wallpaper sits behind the whole screen at full size, so the
      // keyboard never squashes it. With a wallpaper, a chat theme only
      // changes the bubble colours.
      child: Stack(
        children: [
          Positioned.fill(
            child: WallpaperBackground(
              wallpaper: _settings.wallpaperFor(_convId),
              fallback: _theme?.background ?? AppSettings.wallpaperColor(0),
            ),
          ),
          Scaffold(
            backgroundColor: Colors.transparent,
            appBar: _selecting
                ? _selectionBar()
                : _searching
                ? _searchBar()
                : _normalBar(),
            body: Stack(
              children: [
                Column(
                  children: [
                    _pinnedBar(),
                    if (_isGroup && _group != null && _isMember)
                      VoiceRoomBanner(groupId: _convId, groupName: _title),
                    if (_private) _privateBar(),
                    if (_ttl > 0) _disappearingBar(),
                    NetworkBanner(convId: _convId),
                    // Voice note from another chat still playing.
                    MiniVoicePlayer(hideForConvId: _convId),
                    Expanded(
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: _searching
                                ? _buildSearchResults()
                                : _buildList(),
                          ),
                          Positioned(
                            right: 14,
                            bottom: 14,
                            child: _JumpToBottomButton(
                              visible: _showJumpButton && !_searching,
                              count: _newWhileAway,
                              onTap: _scrollToBottom,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_blockedByMe)
                      Container(
                        width: double.infinity,
                        color: AppColors.surface,
                        padding: EdgeInsets.fromLTRB(
                          20,
                          8,
                          20,
                          8 + MediaQuery.paddingOf(context).bottom,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                'You blocked this person.'.tr,
                                style: TextStyle(
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () =>
                                  FirestoreService().unblock(widget.peerUid!),
                              child: Text('Unblock'.tr),
                            ),
                          ],
                        ),
                      )
                    else if (_isGroup &&
                        _canSend &&
                        _group != null &&
                        !_group!.canSend(_me))
                      _buildNotice('Only admins can send messages'.tr)
                    else if (_notFriends && !_blockedByMe)
                      _buildNotice(
                        "You're no longer friends with {name}. You can read your chat, but you can't send messages, react or call."
                            .tr
                            .replaceAll(
                              '{name}',
                              _peer?.name ?? 'this person'.tr,
                            ),
                      )
                    else if (!_canSend)
                      _buildNotice(
                        !_isMember
                            ? "You can't send messages here because you're no longer in this group."
                            : '${_peer?.name ?? 'This person'} needs to update Amigos '
                                  'before you can exchange end-to-end encrypted messages.',
                      )
                    else if (!_searching)
                      ChatInputBar(
                        onSendText: _sendText,
                        onScheduleText: _scheduleText,
                        onImageTap: _showAttachSheet,
                        isEnabled: true,
                        onKeyboardMediaInserted: _handleKeyboardMedia,
                        onMediaUrlDetected: _handleMediaUrl,
                        onMicTap: _recordVoice,
                        onTypingChanged: _isGroup
                            ? null
                            : (typing) => _repo.setTyping(_convId, typing),
                        initialText: _settings.draftFor(_convId),
                        onDraftChanged: (text) =>
                            _settings.setDraft(_convId, text),
                        enterToSend: _settings.enterToSend,
                        mentionCandidates: _mentionable,
                        replyMessage: _replyTo,
                        replyToName: _replyName,
                        onCancelReply: () => setState(() {
                          _replyTo = null;
                          _replyName = null;
                        }),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNotice(String text) {
    return Container(
      width: double.infinity,
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(
        20,
        14,
        20,
        14 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
      ),
    );
  }

  Widget _buildList() {
    if (!_loaded) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_messages.isEmpty) {
      if (_isSelf) {
        return EmptyState(
          icon: Icons.note_alt_outlined,
          title: 'Message yourself'.tr,
          message:
              'Notes, links, photos and files for yourself. They stay on '
              'this phone and in your chat backup.',
        );
      }
      final events = _chatEvents;
      if (events.isNotEmpty) {
        // With calls it reads like any chat, from the bottom.
        final fromBottom = _calls.isNotEmpty;
        final rows = _eventRows(events, null);
        return ListView(
          reverse: fromBottom,
          padding: const EdgeInsets.symmetric(vertical: 10),
          children: fromBottom ? rows.reversed.toList() : rows,
        );
      }
      return EmptyState(
        icon: Icons.lock_outline_rounded,
        title: _isGroup ? 'Start the conversation'.tr : 'Say hello 👋'.tr,
        message:
            'Messages are end-to-end encrypted: only the people in this '
            'chat can read them, and they are kept on your phone.',
      );
    }

    final others = _recipients;
    final chatEvents = _chatEvents;

    final list = MediaQuery(
      // Text size follows the phone's own setting.
      data: MediaQuery.of(context),
      child: ListView.builder(
        key: _listArea,
        controller: _scroll,
        reverse: true,
        padding: const EdgeInsets.symmetric(vertical: 10),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemCount: _messages.length + (_hasMore ? 1 : 0),
        // Rows follow their message when one is added or removed, instead
        // of being rebuilt by position (that made photos reload and the
        // whole chat flicker on every send).
        findChildIndexCallback: (key) =>
            key is ValueKey<String> ? _indexById[key.value] : null,
        itemBuilder: (context, index) {
          if (index >= _messages.length) {
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            );
          }

          final m = _messages[index];
          final older = index + 1 < _messages.length
              ? _messages[index + 1]
              : null;
          final newer = index > 0 ? _messages[index - 1] : null;
          final isSent = m.senderId == _me;
          final newDay =
              older == null || !_sameDay(older.timestamp, m.timestamp);
          final firstOfRun = newDay || older.senderId != m.senderId;
          final lastOfRun =
              newer == null ||
              newer.senderId != m.senderId ||
              !_sameDay(newer.timestamp, m.timestamp);
          // Photos sent together: the newest shows the whole grid, the
          // rest are folded into it.
          final albumId = m.extra['al'];
          List<MessageModel>? album;
          if (albumId is String && !m.isDeleted) {
            final members = _albumMembers(albumId);
            if (members.length > 1) {
              if (members.first.id != m.id) return const SizedBox.shrink();
              album = members.reversed.toList();
            }
          }
          final selected = _selected.contains(m.id);
          final highlighted = _highlightId == m.id;
          // Member changes since the previous message (none before the
          // oldest one loaded while older ones are still to come), and,
          // under the newest message, the ones after it.
          final ts = m.timestamp.millisecondsSinceEpoch;
          final before = older == null && _hasMore
              ? const <_ChatEvent>[]
              : _eventsBetween(
                  chatEvents,
                  older?.timestamp.millisecondsSinceEpoch,
                  ts,
                );
          final earlierDay = [
            for (final e in before)
              if (!_sameDay(e.time, m.timestamp)) e,
          ];
          final sameDay = [
            for (final e in before)
              if (_sameDay(e.time, m.timestamp)) e,
          ];
          final after = index == 0
              ? _eventsBetween(chatEvents, ts, null)
              : const <_ChatEvent>[];

          final bubble = MessageBubble(
            message: m,
            isSent: isSent,
            sentGradient: _theme?.gradient,
            receivedColor: _theme?.received,
            bubbleContext: context,
            showSenderName: _isGroup && !isSent && firstOfRun && !m.isDeleted,
            senderName: _isGroup && !isSent ? _nameOf(m.senderId) : null,
            isLastInGroup: lastOfRun,
            status: isSent
                ? ChatRepository.receiptFor(
                    m,
                    others: others,
                    delivered: _delivered,
                    read: _read,
                  )
                : MessageStatus.sent,
            onReplyTap: m.replyToId == null
                ? null
                : () => _jumpTo(m.replyToId!),
            onRetry: () async {
              final recipients = await _resolveRecipients();
              if (recipients != null) await _repo.retry(m, recipients);
            },
            myUid: _me,
            myUsername: _myUsername,
            onVote: _canSend ? (choices) => _vote(m, choices) : null,
            onChecklist: _canSend ? (action) => _onChecklist(m, action) : null,
            onOpenAlbum: () => _openAlbum(m),
            onReactionTap: (_) => _showReactions(m),
            album: album,
            onAlbumTap: _openAlbumPhoto,
            onOpenMedia: _openMedia,
            onOpenViewOnce: () => _openViewOnce(m),
          );

          return _DayProbe(
            key: ValueKey(m.id),
            date: m.timestamp,
            registry: _probes,
            child: _Appear(
              animate: _animateIds.contains(m.id),
              fromRight: isSent,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ..._eventRows(earlierDay, older?.timestamp),
                  if (newDay) _DateChip(date: m.timestamp),
                  for (final e in sameDay) _eventRow(e),
                  if (m.id == _unreadFromId)
                    _UnreadBar(key: _unreadKey, count: _unreadAtOpen ?? 0),
                  GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onLongPress: () => _toggleSelect(m),
                    onTap: _selecting ? () => _toggleSelect(m) : null,
                    child: AnimatedContainer(
                      key: highlighted ? _jumpKey : null,
                      duration: const Duration(milliseconds: 220),
                      color: selected
                          ? AppColors.primary.withValues(alpha: 0.16)
                          : highlighted
                          ? AppColors.primary.withValues(alpha: 0.22)
                          : Colors.transparent,
                      child: IgnorePointer(
                        ignoring: _selecting,
                        child: _SwipeToReply(
                          enabled: !_selecting && !m.isDeleted && _canSend,
                          onReply: () => _startReply(m),
                          child: bubble,
                        ),
                      ),
                    ),
                  ),
                  ..._eventRows(after, m.timestamp),
                ],
              ),
            ),
          );
        },
      ),
    );

    return Stack(
      children: [
        list,
        // The day of what is on screen while scrolling, like WhatsApp.
        Positioned(
          top: 6,
          left: 0,
          right: 0,
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: _floatingVisible && _floatingDay != null ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: _floatingDay == null
                  ? const SizedBox.shrink()
                  : _DateChip(date: _floatingDay!, floating: true),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSearchResults() {
    if (_searchController.text.trim().isEmpty) {
      return EmptyState(
        icon: Icons.search_rounded,
        title: 'Search this chat'.tr,
        message: 'Find any message stored on this phone.'.tr,
      );
    }
    if (_searchResults.isEmpty) {
      return EmptyState(
        icon: Icons.search_off_rounded,
        title: 'Nothing found'.tr,
        message: 'Try a different word.'.tr,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: _searchResults.length,
      separatorBuilder: (_, _) => const Divider(indent: 16, endIndent: 16),
      itemBuilder: (context, i) {
        final m = _searchResults[i];
        return ListTile(
          tileColor: AppColors.surface,
          title: Text(
            _nameOf(m.senderId) ?? '',
            style: const TextStyle(fontSize: 13, color: AppColors.primary),
          ),
          subtitle: Text(
            m.content,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 15, color: AppColors.textPrimary),
          ),
          trailing: Text(
            DateFormat('d MMM').format(m.timestamp),
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
          onTap: () {
            _closeSearch();
            _jumpTo(m.id);
          },
        );
      },
    );
  }

  // ── App bars ───────────────────────────────────────────────────────────────

  PreferredSizeWidget _normalBar() {
    final ready = _isGroup ? _group != null : true;

    return AppBar(
      titleSpacing: 0,
      leadingWidth: 44,
      title: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          if (_isGroup) {
            if (_group != null) {
              Navigator.pushNamed(
                context,
                AppRoutes.groupInfo,
                arguments: _convId,
              );
            }
          } else {
            Navigator.pushNamed(
              context,
              AppRoutes.otherUserProfile,
              arguments: widget.peerUid,
            );
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              AppAvatar(
                imageUrl: _isGroup ? _group?.image : _peer?.profilePic,
                name: _title,
                radius: 19,
                fallbackIcon: _isGroup ? Icons.groups_rounded : null,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _title.isEmpty ? ' ' : _title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.onAppBar,
                      ),
                    ),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      layoutBuilder: (current, previous) => Stack(
                        alignment: Alignment.centerLeft,
                        children: [...previous, ?current],
                      ),
                      child: ValueListenableBuilder<bool>(
                        valueListenable: NetworkBanner.offline,
                        builder: (_, _, _) => _subtitle(),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        if (ready && !_isSelf) ...[
          IconButton(
            icon: const Icon(Icons.videocam_rounded),
            tooltip: 'Video call'.tr,
            onPressed: _canSend ? () => _startCall(CallType.video) : null,
          ),
          IconButton(
            icon: const Icon(Icons.call_rounded),
            tooltip: 'Voice call'.tr,
            onPressed: _canSend ? () => _startCall(CallType.voice) : null,
          ),
        ],
        PopupMenuButton<String>(
          icon: const Icon(Icons.more_vert_rounded),
          onSelected: (value) {
            switch (value) {
              case 'search':
                setState(() => _searching = true);
              case 'media':
                _openSharedMedia();
              case 'albums':
                _showAlbums();
              case 'voiceroom':
                openVoiceRoom(context, groupId: _convId, groupName: _title);
              case 'scheduled':
                _showScheduled();
              case 'export':
                exportChat(context, convId: _convId, title: _title);
              case 'starred':
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const StarredMessagesScreen(),
                  ),
                );
              case 'clear':
                _clearChat();
              case 'verify':
                _showSecurityCode();
              case 'mute':
                final muted = _settings.muted.contains(_convId);
                _settings.setMuted(_convId, !muted);
                showAppSnack(
                  context,
                  muted ? 'Notifications on'.tr : 'Notifications muted'.tr,
                );
              case 'timer':
                _pickDisappearing();
              case 'private':
                _togglePrivate();
              case 'theme':
                _pickTheme();
              case 'wallpaper':
                openWallpaperScreen(context, convId: _convId);
              case 'lock':
                _toggleChatLock();
              case 'block':
                _toggleBlock();
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(
              value: 'search',
              child: _MenuRow(Icons.search_rounded, 'Search'.tr),
            ),
            PopupMenuItem(
              value: 'media',
              child: _MenuRow(
                Icons.perm_media_outlined,
                'Media, links and docs'.tr,
              ),
            ),
            if (_isGroup && _canSend)
              PopupMenuItem(
                value: 'voiceroom',
                child: _MenuRow(Icons.graphic_eq_rounded, 'Voice room'.tr),
              ),
            if (_isGroup)
              PopupMenuItem(
                value: 'albums',
                child: _MenuRow(Icons.photo_album_outlined, 'Shared albums'.tr),
              ),
            if (!_isSelf)
              PopupMenuItem(
                value: 'scheduled',
                child: _MenuRow(
                  Icons.schedule_send_outlined,
                  'Scheduled messages'.tr,
                ),
              ),
            PopupMenuItem(
              value: 'starred',
              child: _MenuRow(
                Icons.star_outline_rounded,
                'Starred messages'.tr,
              ),
            ),
            PopupMenuItem(
              value: 'theme',
              child: _MenuRow(Icons.palette_outlined, 'Chat theme'.tr),
            ),
            PopupMenuItem(
              value: 'wallpaper',
              child: _MenuRow(Icons.wallpaper_rounded, 'Wallpaper'.tr),
            ),
            if (!_isSelf && (!_isGroup || (_group?.isAdmin(_me) ?? false)))
              PopupMenuItem(
                value: 'private',
                child: _MenuRow(
                  _private ? Icons.shield_rounded : Icons.shield_outlined,
                  _private ? 'Turn off private mode'.tr : 'Private mode'.tr,
                ),
              ),
            if (!_isGroup && !_isSelf)
              PopupMenuItem(
                value: 'verify',
                child: _MenuRow(
                  Icons.verified_user_outlined,
                  'Verify encryption'.tr,
                ),
              ),
            if (!_isSelf)
              PopupMenuItem(
                value: 'mute',
                child: _MenuRow(
                  _settings.muted.contains(_convId)
                      ? Icons.notifications_active_outlined
                      : Icons.notifications_off_outlined,
                  _settings.muted.contains(_convId)
                      ? 'Unmute notifications'.tr
                      : 'Mute notifications'.tr,
                ),
              ),
            PopupMenuItem(
              value: 'lock',
              child: _MenuRow(
                _settings.locked.contains(_convId)
                    ? Icons.lock_open_rounded
                    : Icons.lock_outline_rounded,
                _settings.locked.contains(_convId)
                    ? 'Unlock chat'.tr
                    : 'Lock chat'.tr,
              ),
            ),
            if (!_isSelf)
              PopupMenuItem(
                value: 'timer',
                child: _MenuRow(
                  Icons.timer_outlined,
                  _ttl > 0
                      ? 'Disappearing: ${_ttlLabel(_ttl)}'
                      : 'Disappearing messages'.tr,
                ),
              ),
            PopupMenuItem(
              value: 'export',
              child: _MenuRow(Icons.ios_share_rounded, 'Export chat'.tr),
            ),
            PopupMenuItem(
              value: 'clear',
              child: _MenuRow(
                Icons.cleaning_services_outlined,
                'Clear chat'.tr,
              ),
            ),
            if (!_isGroup && !_isSelf)
              PopupMenuItem(
                value: 'block',
                child: _MenuRow(
                  Icons.block_rounded,
                  _blockedByMe ? 'Unblock'.tr : 'Block'.tr,
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _subtitle() {
    final style = TextStyle(fontSize: 12.5, color: AppColors.textSecondary);
    if (_isGroup) {
      final group = _group;
      return Text(
        group == null
            ? ''
            : group.members.length == 1
            ? '1 member'
            : '${group.members.length} members',
        key: const ValueKey('members'),
        style: style,
      );
    }
    if (_isSelf) {
      return Text(
        'Notes only you can see'.tr,
        key: const ValueKey('self'),
        style: style,
      );
    }
    final peer = _peer;
    if (peer == null) {
      return Text('', key: const ValueKey('none'), style: style);
    }
    // No network here: whatever presence we last heard is stale.
    if (NetworkBanner.offline.value) {
      return Text(
        'Waiting for network…'.tr,
        key: const ValueKey('no-network'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    if (_peerTyping && peer.online) {
      return Row(
        key: ValueKey('typing'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'typing'.tr,
            style: TextStyle(
              fontSize: 12.5,
              color: AppColors.online,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(width: 5),
          TypingDots(color: AppColors.online, size: 4),
        ],
      );
    }
    if (peer.online) {
      return Text(
        'online'.tr,
        key: ValueKey('online'),
        style: TextStyle(fontSize: 12.5, color: AppColors.online),
      );
    }
    final seen = peer.lastSeen;
    return Text(
      seen == null ? 'offline' : 'last seen ${_formatLastSeen(seen)}',
      key: const ValueKey('seen'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }

  PreferredSizeWidget _searchBar() {
    return AppBar(
      leading: IconButton(
        icon: const Icon(Icons.arrow_back_rounded),
        onPressed: _closeSearch,
      ),
      titleSpacing: 0,
      title: TextField(
        controller: _searchController,
        autofocus: true,
        onChanged: _onSearchChanged,
        textInputAction: TextInputAction.search,
        cursorColor: AppColors.primary,
        style: TextStyle(color: AppColors.onAppBar, fontSize: 16.5),
        decoration: InputDecoration(
          hintText: 'Search messages…'.tr,
          hintStyle: TextStyle(color: AppColors.textSecondary),
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
        ),
      ),
      actions: [
        if (_searchController.text.isNotEmpty)
          IconButton(
            icon: const Icon(Icons.close_rounded),
            onPressed: () {
              _searchController.clear();
              _onSearchChanged('');
              setState(() {});
            },
          ),
      ],
    );
  }

  PreferredSizeWidget _selectionBar() {
    final selected = _selectedMessages;
    final single = selected.length == 1 ? selected.first : null;
    final anyDeleted = selected.any((m) => m.isDeleted);
    final starred = single?.isStarred ?? false;

    return AppBar(
      backgroundColor: AppColors.primaryDark,
      foregroundColor: Colors.white,
      iconTheme: const IconThemeData(color: Colors.white),
      actionsIconTheme: const IconThemeData(color: Colors.white),
      titleTextStyle: const TextStyle(
        color: Colors.white,
        fontSize: 20,
        fontWeight: FontWeight.w700,
      ),
      systemOverlayStyle: SystemBars.light,
      leading: IconButton(
        icon: const Icon(Icons.close_rounded),
        onPressed: _clearSelection,
      ),
      title: PopSwitcher(
        child: Text('${_selected.length}', key: ValueKey(_selected.length)),
      ),
      // One message selected: quick reactions under the bar.
      bottom: single == null || anyDeleted || !_canSend
          ? null
          : PreferredSize(
              preferredSize: const Size.fromHeight(52),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: Row(
                  children: [
                    for (final emoji in [..._quickReactions, '+'])
                      Expanded(
                        child: Center(
                          child: PressableScale(
                            pressedScale: 0.8,
                            onTap: () {
                              if (emoji == '+') {
                                _reactWithAny(single);
                                return;
                              }
                              _react(
                                single,
                                single.reactions[_me] == emoji ? null : emoji,
                              );
                              _clearSelection();
                            },
                            child: Container(
                              width: 40,
                              height: 40,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color:
                                    single.reactions[_me] == emoji ||
                                        (emoji == '+' &&
                                            single.reactions[_me] != null &&
                                            !_quickReactions.contains(
                                              single.reactions[_me],
                                            ))
                                    ? Colors.white.withValues(alpha: 0.3)
                                    : Colors.white.withValues(alpha: 0.12),
                                shape: BoxShape.circle,
                              ),
                              child: emoji == '+'
                                  ? const Icon(
                                      Icons.add_rounded,
                                      color: Colors.white,
                                      size: 24,
                                    )
                                  : Text(
                                      emoji,
                                      style: const TextStyle(fontSize: 20),
                                    ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
      actions: [
        if (single != null && !anyDeleted && _canSend)
          IconButton(
            icon: const Icon(Icons.reply_rounded),
            tooltip: 'Reply'.tr,
            onPressed: () => _startReply(single),
          ),
        if (single != null && !anyDeleted && !_private)
          IconButton(
            icon: Icon(
              starred ? Icons.star_rounded : Icons.star_outline_rounded,
              color: starred ? Colors.amber : Colors.white,
            ),
            tooltip: starred ? 'Unstar'.tr : 'Star'.tr,
            onPressed: () {
              _repo.setStarred(single, !starred);
              _clearSelection();
            },
          ),
        if (single != null && single.type == MessageType.text && !anyDeleted)
          IconButton(
            icon: const Icon(Icons.copy_rounded),
            tooltip: 'Copy'.tr,
            onPressed: () {
              Clipboard.setData(ClipboardData(text: single.content));
              _clearSelection();
              showAppSnack(context, 'Copied'.tr);
            },
          ),
        if (single != null && _canEdit(single))
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Edit'.tr,
            onPressed: () => _editMessage(single),
          ),
        if (single != null && !anyDeleted)
          IconButton(
            icon: Icon(
              ReminderService.instance.of(single.id) != null
                  ? Icons.alarm_on_rounded
                  : Icons.alarm_add_rounded,
            ),
            tooltip: 'Remind me'.tr,
            onPressed: () => _remindMe(single),
          ),
        if (single != null && single.senderId == _me && !anyDeleted)
          IconButton(
            icon: const Icon(Icons.info_outline_rounded),
            tooltip: 'Message info'.tr,
            onPressed: () => _showInfo(single),
          ),
        if (single != null && !anyDeleted && _canPin)
          IconButton(
            icon: Icon(
              _pinned.contains(single.id)
                  ? Icons.push_pin_rounded
                  : Icons.push_pin_outlined,
            ),
            tooltip: _pinned.contains(single.id) ? 'Unpin'.tr : 'Pin'.tr,
            onPressed: () => _togglePin(single),
          ),
        if (single != null &&
            single.type == MessageType.sticker &&
            _repo.localFilePath(single) != null)
          IconButton(
            icon: const Icon(Icons.add_reaction_outlined),
            tooltip: 'Add to my stickers'.tr,
            onPressed: () async {
              await StickerService.instance.save(
                File(_repo.localFilePath(single)!),
              );
              _clearSelection();
              if (mounted) showAppSnack(context, 'Added to your stickers'.tr);
            },
          ),
        if (_isGroup && single != null && single.senderId != _me && !anyDeleted)
          IconButton(
            icon: const Icon(Icons.person_outline_rounded),
            tooltip: 'Reply privately'.tr,
            onPressed: () {
              _clearSelection();
              Navigator.pushNamed(
                context,
                AppRoutes.chat,
                arguments: {'otherUid': single.senderId, 'replyTo': single},
              );
            },
          ),
        if (!anyDeleted && !_private)
          IconButton(
            icon: const Icon(Icons.shortcut_rounded),
            tooltip: 'Forward'.tr,
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ForwardMessageScreen(messages: selected),
                ),
              );
              _clearSelection();
            },
          ),
        IconButton(
          icon: const Icon(Icons.delete_outline_rounded),
          tooltip: 'Delete'.tr,
          onPressed: _deleteSelected,
        ),
      ],
    );
  }

  // ── Formatting helpers ─────────────────────────────────────────────────────

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static String _formatLastSeen(DateTime seen) {
    final now = DateTime.now();
    final time = DateFormat('h:mm a').format(seen);
    if (_sameDay(seen, now)) return 'today at $time';
    if (_sameDay(seen, now.subtract(const Duration(days: 1)))) {
      return 'yesterday at $time';
    }
    return DateFormat('d MMM').format(seen);
  }
}

// ── Small pieces ──────────────────────────────────────────────────────────────

class _MenuRow extends StatelessWidget {
  final IconData icon;
  final String label;
  const _MenuRow(this.icon, this.label);

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, color: AppColors.textSecondary, size: 21),
        const SizedBox(width: 12),
        Text(label),
      ],
    );
  }
}

/// "Asha left", "You removed Ravi": a member-list change in a group.
/// Something in a chat that is no message: a change in the group, or a call.
class _ChatEvent {
  /// When, in ms since epoch.
  final int at;
  final GroupEvent? event;
  final CallLogEntry? call;
  const _ChatEvent(this.at, {this.event, this.call});

  DateTime get time => DateTime.fromMillisecondsSinceEpoch(at);
}

class _EventBanner extends StatelessWidget {
  final String text;
  const _EventBanner({required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 4),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: AppColors.surface.withValues(alpha: 0.9),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
          ),
        ),
      ),
    );
  }
}

class _DateChip extends StatelessWidget {
  final DateTime date;

  /// The pill over the top of the list while scrolling (a little shadow).
  final bool floating;
  const _DateChip({required this.date, this.floating = false});

  String get _label {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(date.year, date.month, date.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return 'Today'.tr;
    if (diff == 1) return 'Yesterday'.tr;
    if (diff < 7) return DateFormat('EEEE').format(date);
    return DateFormat(
      date.year == now.year ? 'd MMMM' : 'd MMMM yyyy',
    ).format(date);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: AppColors.surface.withValues(alpha: floating ? 0.97 : 0.9),
            borderRadius: BorderRadius.circular(12),
            boxShadow: floating
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.12),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Text(
            _label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// "3 unread messages": above the oldest message that was unread when the
/// chat was opened.
class _UnreadBar extends StatelessWidget {
  final int count;
  const _UnreadBar({super.key, required this.count});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.symmetric(vertical: 6),
      color: AppColors.surface.withValues(alpha: 0.75),
      alignment: Alignment.center,
      child: Text(
        count == 1
            ? '1 unread message'.tr
            : '{n} unread messages'.tr.replaceAll('{n}', '$count'),
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: AppColors.primary,
        ),
      ),
    );
  }
}

/// Lets the chat know which rows are on screen (for the floating date).
class _DayProbe extends StatefulWidget {
  final DateTime date;
  final Set<_DayProbeState> registry;
  final Widget child;

  const _DayProbe({
    super.key,
    required this.date,
    required this.registry,
    required this.child,
  });

  @override
  State<_DayProbe> createState() => _DayProbeState();
}

class _DayProbeState extends State<_DayProbe> {
  @override
  void initState() {
    super.initState();
    widget.registry.add(this);
  }

  @override
  void dispose() {
    widget.registry.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Plays a short entrance for messages that arrive while the chat is open.
/// Messages loaded from history render immediately (no animation cost).
class _Appear extends StatefulWidget {
  final Widget child;
  final bool animate;
  final bool fromRight;

  const _Appear({
    required this.child,
    required this.animate,
    required this.fromRight,
  });

  @override
  State<_Appear> createState() => _AppearState();
}

class _AppearState extends State<_Appear> with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void initState() {
    super.initState();
    if (widget.animate) {
      _controller = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 260),
      )..forward();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) return widget.child;
    final curve = CurvedAnimation(
      parent: controller,
      curve: Curves.easeOutBack,
    );
    return FadeTransition(
      opacity: controller,
      child: ScaleTransition(
        scale: Tween<double>(begin: 0.82, end: 1).animate(curve),
        alignment: widget.fromRight
            ? Alignment.bottomRight
            : Alignment.bottomLeft,
        child: widget.child,
      ),
    );
  }
}

/// Drag a bubble to the right to reply to it.
class _SwipeToReply extends StatefulWidget {
  final Widget child;
  final bool enabled;
  final VoidCallback onReply;

  const _SwipeToReply({
    required this.child,
    required this.enabled,
    required this.onReply,
  });

  @override
  State<_SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<_SwipeToReply> {
  static const double _trigger = 56;
  static const double _max = 76;

  double _dx = 0;
  bool _dragging = false;
  bool _armed = false;

  void _update(DragUpdateDetails d) {
    final next = (_dx + d.delta.dx).clamp(0.0, _max);
    final armed = next >= _trigger;
    if (armed && !_armed) HapticFeedback.selectionClick();
    setState(() {
      _dx = next;
      _armed = armed;
      _dragging = true;
    });
  }

  void _end([DragEndDetails? _]) {
    final fire = _armed;
    setState(() {
      _dx = 0;
      _armed = false;
      _dragging = false;
    });
    if (fire) widget.onReply();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final progress = (_dx / _trigger).clamp(0.0, 1.0);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: _end,
      onHorizontalDragCancel: _end,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          if (_dx > 0)
            Padding(
              padding: const EdgeInsets.only(left: 14),
              child: Opacity(
                opacity: progress,
                child: Transform.scale(
                  scale: 0.6 + 0.4 * progress,
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: _armed ? AppColors.primary : AppColors.surface,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.reply_rounded,
                      size: 18,
                      color: _armed ? Colors.white : AppColors.primary,
                    ),
                  ),
                ),
              ),
            ),
          AnimatedContainer(
            duration: _dragging
                ? Duration.zero
                : const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            transform: Matrix4.translationValues(_dx, 0, 0),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

class _JumpToBottomButton extends StatelessWidget {
  final bool visible;
  final int count;
  final VoidCallback onTap;

  const _JumpToBottomButton({
    required this.visible,
    required this.count,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedScale(
        scale: visible ? 1 : 0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutBack,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Material(
              color: AppColors.surface,
              elevation: 3,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onTap,
                child: const Padding(
                  padding: EdgeInsets.all(9),
                  child: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    color: AppColors.primary,
                    size: 26,
                  ),
                ),
              ),
            ),
            if (count > 0)
              Positioned(
                top: -6,
                right: -2,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    count > 99 ? '99+' : '$count',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Bottom sheet for writing a poll: a question and 2–8 options.
class _PollComposer extends StatefulWidget {
  const _PollComposer();

  @override
  State<_PollComposer> createState() => _PollComposerState();
}

class _PollComposerState extends State<_PollComposer> {
  static const int _maxOptions = 8;

  final TextEditingController _question = TextEditingController();
  final List<TextEditingController> _options = [
    TextEditingController(),
    TextEditingController(),
  ];
  bool _multi = false;

  @override
  void dispose() {
    _question.dispose();
    for (final c in _options) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> get _filled => [
    for (final c in _options)
      if (c.text.trim().isNotEmpty) c.text.trim(),
  ];

  bool get _valid => _question.text.trim().isNotEmpty && _filled.length >= 2;

  void _onOptionChanged() {
    // Typing in the last box adds the next one.
    if (_options.last.text.trim().isNotEmpty && _options.length < _maxOptions) {
      _options.add(TextEditingController());
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Create a poll'.tr,
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _question,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              maxLength: 140,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Ask a question'.tr,
                counterText: '',
              ),
            ),
            const SizedBox(height: 14),
            for (var i = 0; i < _options.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextField(
                  controller: _options[i],
                  textCapitalization: TextCapitalization.sentences,
                  maxLength: 60,
                  onChanged: (_) => _onOptionChanged(),
                  decoration: InputDecoration(
                    hintText: 'Option ${i + 1}',
                    counterText: '',
                    isDense: true,
                    prefixIcon: const Icon(
                      Icons.radio_button_off_rounded,
                      size: 18,
                    ),
                  ),
                ),
              ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              value: _multi,
              onChanged: (v) => setState(() => _multi = v),
              title: Text('Allow several answers'.tr),
            ),
            const SizedBox(height: 6),
            ElevatedButton(
              onPressed: _valid
                  ? () => Navigator.pop(context, {
                      'q': _question.text.trim(),
                      'o': _filled,
                      'm': _multi,
                    })
                  : null,
              child: Text('Send poll'.tr),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Checklist": a title and items that anyone in the chat can tick off.
class _ChecklistComposer extends StatefulWidget {
  const _ChecklistComposer();

  @override
  State<_ChecklistComposer> createState() => _ChecklistComposerState();
}

class _ChecklistComposerState extends State<_ChecklistComposer> {
  static const int _maxItems = 30;

  final TextEditingController _title = TextEditingController();
  final List<TextEditingController> _items = [TextEditingController()];

  @override
  void dispose() {
    _title.dispose();
    for (final c in _items) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> get _filled => [
    for (final c in _items)
      if (c.text.trim().isNotEmpty) c.text.trim(),
  ];

  bool get _valid => _title.text.trim().isNotEmpty && _filled.isNotEmpty;

  void _onItemChanged() {
    // Typing in the last box adds the next one.
    if (_items.last.text.trim().isNotEmpty && _items.length < _maxItems) {
      _items.add(TextEditingController());
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'New checklist'.tr,
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            Text(
              'Everyone in this chat can tick items and add more.'.tr,
              style: TextStyle(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _title,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              maxLength: 100,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Title, like "Shopping"'.tr,
                counterText: '',
              ),
            ),
            const SizedBox(height: 14),
            for (var i = 0; i < _items.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextField(
                  controller: _items[i],
                  textCapitalization: TextCapitalization.sentences,
                  maxLength: 200,
                  onChanged: (_) => _onItemChanged(),
                  decoration: InputDecoration(
                    hintText: '${'Item'.tr} ${i + 1}',
                    counterText: '',
                    isDense: true,
                    prefixIcon: const Icon(
                      Icons.radio_button_unchecked_rounded,
                      size: 18,
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 6),
            ElevatedButton(
              onPressed: _valid
                  ? () {
                      final now = DateTime.now().microsecondsSinceEpoch;
                      final items = [
                        for (var i = 0; i < _filled.length; i++)
                          {'k': '${now.toRadixString(36)}$i', 't': _filled[i]},
                      ];
                      Navigator.pop(context, {
                        'q': _title.text.trim(),
                        'cl': true,
                        'it': items,
                        'done': <String, String>{},
                        // What older apps show (as poll options).
                        'o': _filled,
                        'm': true,
                      });
                    }
                  : null,
              child: Text('Send checklist'.tr),
            ),
          ],
        ),
      ),
    );
  }
}
