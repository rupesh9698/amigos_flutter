import '../../config/chat_themes.dart';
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
import 'package:image_cropper/image_cropper.dart';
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
import '../../services/e2e/e2e_service.dart';
import '../../services/firestore_service.dart';
import '../../services/notification_service.dart';
import '../../services/permission_service.dart';
import '../../services/storage_service.dart';
import '../../services/user_cache.dart';
import '../../widgets/chat/chat_input_bar.dart';
import '../../widgets/chat/message_bubble.dart';
import '../../widgets/common/animations.dart';
import '../call/outgoing_call_screen.dart';
import '../shared/forward_message_screen.dart';
import 'starred_messages_screen.dart';
import 'media_viewer_screen.dart';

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

  /// A locked chat stays covered until the owner has authenticated here.
  bool _unlocked = false;

  bool get _needsUnlock => _settings.locked.contains(_convId) && !_unlocked;

  Future<void> _unlockChat() async {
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
  StreamSubscription<dynamic>? _convSub;
  StreamSubscription<UserModel?>? _peerSub;

  bool get _selecting => _selected.isNotEmpty;

  List<String> get _recipients => _isGroup
      ? (_group?.members.where((u) => u != _me).toList() ?? const [])
      : [widget.peerUid!];

  bool get _isMember => !_isGroup || _group == null || _group!.isMember(_me);

  /// 1:1: the other person must have published encryption keys (i.e. be
  /// on a version of the app with end-to-end encryption).
  bool get _peerReady => _isGroup || _peer == null || _peer!.e2e != null;

  bool get _blockedByMe =>
      !_isGroup && _settings.blocked.contains(widget.peerUid);

  bool get _canSend => _isMember && _peerReady && !_blockedByMe;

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

    await _reload();
    _changeSub = _repo.watch(_convId).listen((_) => _reload());

    final live = await _repo.attachLive(_convId, _isGroup);
    if (!mounted) {
      await live.cancel();
      return;
    }
    _liveSub = live;

    _convSub = FirebaseFirestore.instance
        .collection(_isGroup ? 'groups' : 'chats')
        .doc(_convId)
        .snapshots()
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
    final private = data['privateMode'] == true;
    if (private != _private) {
      setState(() => _private = private);
      private ? SecureScreen.enable() : SecureScreen.disable();
    }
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
      NotificationService.instance.clearConversationNotifications(_convId);
      _reload();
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
    _purgeTimer?.cancel();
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

    final away = pos.pixels > 420;
    if (away != _showJumpButton) {
      setState(() {
        _showJumpButton = away;
        if (!away) _newWhileAway = 0;
      });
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

  void _markRead() {
    if (!_resumed || !_loaded) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    _repo.markRead(
      _convId,
      _isGroup,
      currentUnread: _unread,
      alreadyPublished: _read[_me] ?? 0,
    );
  }

  static bool _isWaitingSchedule(MessageModel m) {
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

  String? _nameOf(String uid) {
    if (uid == _me) return 'You'.tr;
    if (!_isGroup) return _peer?.name;
    final known = _names[uid] ?? UserCache.instance.peek(uid)?.name;
    if (known != null) return known;
    _names[uid] = '…';
    UserCache.instance.get(uid).then((user) {
      if (!mounted) return;
      setState(() => _names[uid] = user?.name ?? 'Unknown'.tr);
    });
    return '…';
  }

  String get _title =>
      _isGroup ? (_group?.name ?? 'Group') : (_peer?.name ?? '');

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

  /// Long-press on Send: pick when the message goes out.
  Future<void> _scheduleText(String text) async {
    final now = DateTime.now();
    final day = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      helpText: 'Send on'.tr,
    );
    if (day == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(now.add(const Duration(minutes: 5))),
      helpText: 'Send at'.tr,
    );
    if (time == null || !mounted) return;
    final at = DateTime(day.year, day.month, day.day, time.hour, time.minute);
    if (!at.isAfter(DateTime.now().add(const Duration(minutes: 1)))) {
      showAppSnack(context, 'Choose a time in the future'.tr);
      return;
    }
    await _send(type: MessageType.text, text: text, sendAt: at);
    if (mounted) {
      showAppSnack(
        context,
        '${'Scheduled for'.tr} ${DateFormat('d MMM, h:mm a').format(at)}',
      );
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

  Future<void> _sendText(String text) async {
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

  Future<void> _vote(MessageModel poll, List<int> choices) async {
    final recipients = await _resolveRecipients();
    if (recipients != null) await _repo.vote(poll, choices, recipients);
  }

  /// A caption, Standard or HD, and (for a single photo / video) "View
  /// once", then Send. Null = cancelled.
  Future<({bool hd, bool viewOnce, String caption})?> _askSendOptions({
    required bool video,
    bool allowViewOnce = true,
    int count = 1,
  }) async {
    var viewOnce = false;
    var hd = false;
    final caption = TextEditingController();
    final result =
        await showModalBottomSheet<({bool hd, bool viewOnce, String caption})>(
          context: context,
          isScrollControlled: true,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, setSheet) {
              Widget choice(bool value) => ListTile(
                leading: Icon(
                  value ? Icons.hd_outlined : Icons.sd_outlined,
                  color: AppColors.primary,
                ),
                title: Text(value ? 'HD quality'.tr : 'Standard quality'.tr),
                subtitle: Text(
                  value
                      ? (video
                            ? 'Sent as recorded. Larger and slower to send.'.tr
                            : 'Sent in full quality. Larger and slower to send.'
                                  .tr)
                      : 'Smaller and faster to send. Recommended.'.tr,
                ),
                trailing: Icon(
                  hd == value
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  color: hd == value
                      ? AppColors.primary
                      : AppColors.textSecondary,
                ),
                onTap: () => setSheet(() => hd = value),
              );
              return Padding(
                // Stays above the keyboard while the caption is typed.
                padding: EdgeInsets.only(
                  bottom: MediaQuery.viewInsetsOf(ctx).bottom,
                ),
                child: SafeArea(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
                        child: TextField(
                          controller: caption,
                          minLines: 1,
                          maxLines: 4,
                          maxLength: 1024,
                          textCapitalization: TextCapitalization.sentences,
                          keyboardType: TextInputType.multiline,
                          decoration: InputDecoration(
                            hintText: 'Add a caption…'.tr,
                            prefixIcon: const Icon(Icons.short_text_rounded),
                            counterText: '',
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(22, 12, 22, 6),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            video ? 'Video quality'.tr : 'Photo quality'.tr,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                      ),
                      if (allowViewOnce)
                        SwitchListTile.adaptive(
                          secondary: const Icon(
                            Icons.looks_one_outlined,
                            color: AppColors.primary,
                          ),
                          title: Text('View once'.tr),
                          subtitle: Text(
                            'Can be opened one time, then it disappears.'.tr,
                          ),
                          value: viewOnce,
                          onChanged: (v) => setSheet(() => viewOnce = v),
                        ),
                      choice(false),
                      choice(true),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                        child: SizedBox(
                          width: double.infinity,
                          height: 50,
                          child: FilledButton.icon(
                            onPressed: () => Navigator.pop(ctx, (
                              hd: hd,
                              viewOnce: viewOnce,
                              caption: caption.text.trim(),
                            )),
                            icon: const Icon(Icons.send_rounded, size: 20),
                            label: Text(
                              count > 1 ? '${'Send'.tr} ($count)' : 'Send'.tr,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
    caption.dispose();
    return result;
  }

  Future<void> _pickAndSendImage(ImageSource source) async {
    try {
      final List<XFile> picked;
      if (source == ImageSource.gallery) {
        picked = await _picker.pickMultiImage(limit: 30);
      } else {
        final one = await _picker.pickImage(source: source);
        picked = one == null ? const [] : [one];
      }
      if (picked.isEmpty || !mounted) return;

      final album = picked.length > 1;
      final options = await _askSendOptions(
        video: false,
        allowViewOnce: !album,
        count: picked.length,
      );
      if (options == null || !mounted) return;

      if (album) {
        // Sent as separate photos that the chat shows as one grid.
        final id = DateTime.now().microsecondsSinceEpoch.toString();
        for (var i = 0; i < picked.length; i++) {
          await _send(
            type: MessageType.image,
            // The caption goes with the first photo of the album.
            text: i == 0 ? options.caption : '',
            localFile: File(picked[i].path),
            extra: {
              'al': id,
              'ai': i,
              'an': picked.length,
              if (options.hd) 'hd': true,
            },
          );
        }
        return;
      }

      var file = File(picked.first.path);
      if (!options.hd && !options.viewOnce) {
        // Standard: crop if wanted; compression happens while uploading.
        // (HD skips both: the picture goes exactly as it is.)
        final cropped = await ImageCropper().cropImage(
          sourcePath: file.path,
          uiSettings: [
            AndroidUiSettings(
              toolbarTitle: 'Edit photo'.tr,
              toolbarColor: AppColors.primary,
              toolbarWidgetColor: Colors.white,
              activeControlsWidgetColor: AppColors.primary,
              cropStyle: CropStyle.rectangle,
              lockAspectRatio: false,
            ),
            IOSUiSettings(title: 'Edit photo'.tr),
          ],
        );
        if (cropped == null || !mounted) return;
        file = File(cropped.path);
      }
      await _send(
        type: MessageType.image,
        text: options.caption,
        localFile: file,
        extra: {if (options.hd) 'hd': true, if (options.viewOnce) 'vo': true},
      );
    } catch (e) {
      if (mounted) {
        showAppSnack(context, 'Could not send the photo'.tr, error: true);
      }
    }
  }

  Future<void> _pickAndSendVideo(ImageSource source) async {
    try {
      final picked = await _picker.pickVideo(
        source: source,
        maxDuration: const Duration(minutes: 5),
      );
      if (picked == null || !mounted) return;
      final options = await _askSendOptions(video: true);
      if (options == null || !mounted) return;
      // The cover picture shows in the bubble while the video uploads.
      final thumbnail = await _storage.videoThumbnailBytes(picked.path);
      await _send(
        type: MessageType.video,
        text: options.caption,
        localFile: File(picked.path),
        localThumbnail: thumbnail,
        extra: {if (options.hd) 'hd': true, if (options.viewOnce) 'vo': true},
      );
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
                      AppColors.primary,
                      () => _pickAndSendImage(ImageSource.camera),
                    ),
                    option(
                      1,
                      Icons.videocam_rounded,
                      'Record'.tr,
                      AppColors.accent,
                      () => _pickAndSendVideo(ImageSource.camera),
                    ),
                    option(
                      2,
                      Icons.photo_library_rounded,
                      'Photo'.tr,
                      AppColors.success,
                      () => _pickAndSendImage(ImageSource.gallery),
                    ),
                    option(
                      3,
                      Icons.video_library_rounded,
                      'Video'.tr,
                      AppColors.warning,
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
                      const Color(0xFF5B8DEF),
                      _sendDocument,
                    ),
                    option(
                      5,
                      Icons.location_on_rounded,
                      'Location'.tr,
                      const Color(0xFFE5534B),
                      _sendLocation,
                    ),
                    option(
                      6,
                      Icons.person_rounded,
                      'Contact'.tr,
                      const Color(0xFF1B9AAA),
                      _sendContact,
                    ),
                    option(
                      7,
                      Icons.poll_rounded,
                      'Poll'.tr,
                      const Color(0xFF9B59D0),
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
                      const Color(0xFF00A884),
                      () => _sendGifOrSticker(stickers: false),
                    ),
                    option(
                      9,
                      Icons.emoji_emotions_rounded,
                      'Sticker'.tr,
                      const Color(0xFFF5A524),
                      () => _sendGifOrSticker(stickers: true),
                    ),
                    // Keep the two-option row aligned with the rows above.
                    const SizedBox(width: 58),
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
  ];

  static const Duration _editWindow = Duration(minutes: 15);

  bool _canEdit(MessageModel m) =>
      m.senderId == _me &&
      m.type == MessageType.text &&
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
        title: Text('Edit message'.tr),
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

  /// Who has received and read one of my messages.
  void _showInfo(MessageModel m) {
    _clearSelection();
    final others = _recipients;
    final time = DateFormat('d MMM, h:mm a');

    String state(String uid) {
      if ((_read[uid] ?? 0) >= m.clientTs) return 'Read'.tr;
      if ((_delivered[uid] ?? 0) >= m.clientTs) return 'Delivered'.tr;
      return 'Sent'.tr;
    }

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.6,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              ListTile(
                title: Text(
                  'Message info'.tr,
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
                ),
                subtitle: Text('Sent ${time.format(m.timestamp)}'),
              ),
              for (final uid in others)
                ListTile(
                  leading: AppAvatar(
                    imageUrl: UserCache.instance.peek(uid)?.profilePic,
                    name: _nameOf(uid) ?? '',
                    radius: 20,
                  ),
                  title: Text(_nameOf(uid) ?? ''),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        state(uid) == 'Sent'
                            ? Icons.done_rounded
                            : Icons.done_all_rounded,
                        size: 18,
                        color: state(uid) == 'Read'
                            ? AppColors.primary
                            : AppColors.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Text(state(uid)),
                    ],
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
                'Only for this chat, only on this phone.'.tr,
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
                color:
                    theme?.background ??
                    AppSettings.wallpaperColor(_settings.wallpaper),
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
      await _settings.setBlocked(peer, false);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Block ${_peer?.name ?? 'this person'}?'),
        content: const Text(
          'They will not be able to message or call you. They are not told '
          'that you blocked them.',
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
    if (ok == true) await _settings.setBlocked(peer, true);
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
  Widget build(BuildContext context) {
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
      child: Scaffold(
        backgroundColor:
            _theme?.background ??
            AppSettings.wallpaperColor(_settings.wallpaper),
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
                            style: TextStyle(color: AppColors.textSecondary),
                          ),
                        ),
                        TextButton(
                          onPressed: () =>
                              _settings.setBlocked(widget.peerUid!, false),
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
                    onDraftChanged: (text) => _settings.setDraft(_convId, text),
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
      return EmptyState(
        icon: Icons.lock_outline_rounded,
        title: _isGroup ? 'Start the conversation'.tr : 'Say hello 👋'.tr,
        message:
            'Messages are end-to-end encrypted: only the people in this '
            'chat can read them, and they are kept on your phone.',
      );
    }

    final others = _recipients;

    // Settings → font size applies to the conversation text.
    return MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(_settings.fontScale)),
      child: ListView.builder(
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
            onReactionTap: (emoji) =>
                _react(m, m.reactions[_me] == emoji ? null : emoji),
            album: album,
            onAlbumTap: _openAlbumPhoto,
            onOpenMedia: _openMedia,
            onOpenViewOnce: () => _openViewOnce(m),
          );

          return _Appear(
            key: ValueKey(m.id),
            animate: _animateIds.contains(m.id),
            fromRight: isSent,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (newDay) _DateChip(date: m.timestamp),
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
              ],
            ),
          );
        },
      ),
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
                      child: _subtitle(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        if (ready) ...[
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
            if (!_isGroup || (_group?.isAdmin(_me) ?? false))
              PopupMenuItem(
                value: 'private',
                child: _MenuRow(
                  _private ? Icons.shield_rounded : Icons.shield_outlined,
                  _private ? 'Turn off private mode'.tr : 'Private mode'.tr,
                ),
              ),
            if (!_isGroup)
              PopupMenuItem(
                value: 'verify',
                child: _MenuRow(
                  Icons.verified_user_outlined,
                  'Verify encryption'.tr,
                ),
              ),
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
              value: 'clear',
              child: _MenuRow(
                Icons.cleaning_services_outlined,
                'Clear chat'.tr,
              ),
            ),
            if (!_isGroup)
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
        group == null ? '' : '${group.members.length} members',
        key: const ValueKey('members'),
        style: style,
      );
    }
    final peer = _peer;
    if (peer == null) {
      return Text('', key: const ValueKey('none'), style: style);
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
      systemOverlayStyle: SystemUiOverlayStyle.light,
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
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (final emoji in _quickReactions)
                      PressableScale(
                        pressedScale: 0.8,
                        onTap: () {
                          _react(
                            single,
                            single.reactions[_me] == emoji ? null : emoji,
                          );
                          _clearSelection();
                        },
                        child: Container(
                          width: 44,
                          height: 44,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: single.reactions[_me] == emoji
                                ? Colors.white.withValues(alpha: 0.3)
                                : Colors.white.withValues(alpha: 0.12),
                            shape: BoxShape.circle,
                          ),
                          child: Text(
                            emoji,
                            style: const TextStyle(fontSize: 22),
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

class _DateChip extends StatelessWidget {
  final DateTime date;
  const _DateChip({required this.date});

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
            color: AppColors.surface.withValues(alpha: 0.9),
            borderRadius: BorderRadius.circular(12),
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

/// Plays a short entrance for messages that arrive while the chat is open.
/// Messages loaded from history render immediately (no animation cost).
class _Appear extends StatefulWidget {
  final Widget child;
  final bool animate;
  final bool fromRight;

  const _Appear({
    super.key,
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
