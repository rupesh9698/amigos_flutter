import '../../../services/two_pane.dart';
import '../../post/user_stories_screen.dart';
import '../../../services/story_service.dart';
import '../../../models/post_model.dart';
import 'package:intl/intl.dart';
import 'dart:async';

import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../config/app_colors.dart';
import '../../../config/app_routes.dart';
import '../../../models/chat_model.dart';
import '../../../models/group_model.dart';
import '../../../models/message_model.dart';
import '../../../models/user_model.dart';
import '../../../services/admin_events.dart';
import '../../../services/app_lock.dart';
import '../../../services/invite.dart';
import '../../../widgets/common/phone_number.dart';
import '../../../services/app_settings.dart';
import '../../chat/chat_folder_screen.dart';
import '../../../services/chat_repository.dart';
import '../../../services/firestore_service.dart';
import '../../../services/user_cache.dart';
import '../../../services/notification_service.dart';
import '../../../widgets/chat/conversation_tile.dart';
import '../../../widgets/chat/image_preview_dialog.dart';
import '../../../widgets/common/animations.dart';
import '../../../widgets/common/pull_down_rows.dart';

/// One list for everything you talk in: 1:1 chats and groups together,
/// newest first, pinned on top (like WhatsApp).
class ChatFragment extends StatefulWidget {
  final Function(Set<String> selected) onSelectionChanged;

  /// Show only archived conversations (the Archived screen).
  final bool archivedOnly;

  /// Show only locked conversations (opened after fingerprint / face / PIN).
  final bool lockedOnly;

  const ChatFragment({
    super.key,
    required this.onSelectionChanged,
    this.archivedOnly = false,
    this.lockedOnly = false,
  });

  @override
  ChatFragmentState createState() => ChatFragmentState();
}

/// A row of the list: a chat or a group.
class _Conv {
  final ChatModel? chat;
  final GroupModel? group;
  const _Conv.chat(ChatModel this.chat) : group = null;
  const _Conv.group(GroupModel this.group) : chat = null;

  bool get isGroup => group != null;
  String get id => chat?.id ?? group!.id;
  DateTime get time =>
      (isGroup
          // A group you left sits where you left it.
          ? (group!.exitOf(_myUid)?.time ?? group!.lastMessageTime)
          : chat!.lastMessageTime) ??
      DateTime.fromMillisecondsSinceEpoch(0);

  static String get _myUid => FirebaseAuth.instance.currentUser?.uid ?? '';
}

enum _Filter { all, unread, favourites, groups }

class ChatFragmentState extends State<ChatFragment> {
  _Filter _filter = _Filter.all;

  /// The user's own folder shown instead of [_filter] (null: none).
  String? _folder;

  /// Messages matching the search, from every chat on this phone.
  List<MessageModel> _messageHits = const [];
  Timer? _searchDebounce;

  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  StreamSubscription<List<ChatModel>>? _chatsSub;
  StreamSubscription<List<GroupModel>>? _groupsSub;
  StreamSubscription<List<GroupModel>>? _pastGroupsSub;

  /// Live stories of the people in the chat list, by person.
  StreamSubscription<List<PostModel>>? _storiesSub;
  Map<String, List<PostModel>> _stories = const {};
  Set<String> _storyPeople = const {};
  List<ChatModel>? _chats;

  /// Groups in the list: the ones you are in, then the ones you left or
  /// were removed from (read-only), minus those deleted from this phone.
  List<GroupModel>? _groups;
  List<GroupModel>? _memberGroups;
  List<GroupModel> _pastGroups = const [];
  Object? _error;

  /// Profiles of the people in the chat list, for searching by name.
  final Map<String, UserModel> _people = {};

  final TextEditingController _search = TextEditingController();
  String _query = '';

  final Set<String> _selectedIds = {};
  bool get _isSelecting => _selectedIds.isNotEmpty;
  bool get _special => widget.archivedOnly || widget.lockedOnly;

  @override
  void initState() {
    super.initState();
    StoryService.instance.loadSeen();
    StoryService.instance.seenIds.addListener(_onSeenChanged);
    _chatsSub = _firestoreService.streamUserChats(_currentUid).listen((list) {
      if (!mounted) return;
      setState(() => _chats = list);
      _loadPeople(list);
      _watchStories(list);
    }, onError: _onError);
    _groupsSub = _firestoreService.streamUserGroups(_currentUid).listen((list) {
      _memberGroups = list;
      for (final g in list) {
        AdminEvents.note(g, _currentUid);
      }
      _mergeGroups();
    }, onError: _onError);
    _pastGroupsSub = _firestoreService.streamPastGroups(_currentUid).listen((
      list,
    ) {
      final before = {for (final g in _pastGroups) g.id};
      for (final g in list) {
        // Just removed: what it had shown in the notification shade goes.
        if (!before.contains(g.id)) {
          NotificationService.instance
              .clearConversationNotifications(g.id)
              .ignore();
        }
      }
      _pastGroups = list;
      _mergeGroups();
    }, onError: (Object e) => debugPrint('past groups: $e'));
    AppSettings.instance.addListener(_mergeGroups);
  }

  void _mergeGroups() {
    final members = _memberGroups;
    if (members == null || !mounted) return;
    final ids = {for (final g in members) g.id};
    final cleared = AppSettings.instance.clearedGroups;
    // Deleted from the list: hidden until something newer happens in it.
    bool shown(GroupModel g) {
      final at = cleared[g.id];
      return at == null || g.lastActivityFor(_currentUid) > at;
    }

    final merged = [
      for (final g in members)
        if (shown(g)) g,
      for (final g in _pastGroups)
        if (!ids.contains(g.id) && shown(g)) g,
    ];
    final now = _groups;
    if (now != null &&
        identical(members, _lastMembers) &&
        identical(_pastGroups, _lastPast) &&
        now.length == merged.length &&
        [
          for (var i = 0; i < now.length; i++) now[i].id == merged[i].id,
        ].every((same) => same)) {
      return;
    }
    _lastMembers = members;
    _lastPast = _pastGroups;
    setState(() => _groups = merged);
  }

  List<GroupModel>? _lastMembers;
  List<GroupModel>? _lastPast;

  /// Follows the stories of everyone this user chats with one-to-one.
  void _watchStories(List<ChatModel> chats) {
    if (_special) return;
    final people = {for (final c in chats) c.otherUserId(_currentUid)};
    if (people.length == _storyPeople.length &&
        people.containsAll(_storyPeople)) {
      return;
    }
    _storyPeople = people;
    _storiesSub?.cancel();
    _storiesSub = StoryService.instance.feed(people.toList()).listen((list) {
      final byUser = <String, List<PostModel>>{};
      for (final story in list) {
        if (story.isLive) byUser.putIfAbsent(story.userId, () => []).add(story);
      }
      if (mounted) setState(() => _stories = byUser);
    }, onError: (Object e) => debugPrint('chat story rings: $e'));
  }

  StoryRing _ringFor(String uid, Set<String> seen) {
    final live = _stories[uid]?.where((s) => s.isLive).toList();
    if (live == null || live.isEmpty) return StoryRing.none;
    return live.every((s) => seen.contains(s.id))
        ? StoryRing.seen
        : StoryRing.unseen;
  }

  void _openStories(String uid) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => UserStoriesScreen(uid: uid)),
    );
  }

  void _onSeenChanged() {
    if (mounted) setState(() {});
  }

  void _onError(Object e) {
    debugPrint('chat list failed: $e');
    if (mounted) setState(() => _error = e);
  }

  Future<void> _loadPeople(List<ChatModel> chats) async {
    var changed = false;
    for (final chat in chats) {
      final uid = chat.otherUserId(_currentUid);
      if (_people.containsKey(uid)) continue;
      final user =
          UserCache.instance.peek(uid) ?? await UserCache.instance.get(uid);
      if (user != null) {
        _people[uid] = user;
        changed = true;
      }
    }
    if (changed && mounted && _query.isNotEmpty) setState(() {});
  }

  @override
  void dispose() {
    _chatsSub?.cancel();
    _groupsSub?.cancel();
    _pastGroupsSub?.cancel();
    AppSettings.instance.removeListener(_mergeGroups);
    _storiesSub?.cancel();
    StoryService.instance.seenIds.removeListener(_onSeenChanged);
    _search.dispose();
    _searchDebounce?.cancel();
    super.dispose();
  }

  void _toggleSelect(String id) {
    HapticFeedback.selectionClick();
    setState(() {
      if (!_selectedIds.remove(id)) _selectedIds.add(id);
    });
    widget.onSelectionChanged(Set.from(_selectedIds));
  }

  // Called by MainScreen when X is pressed
  void clearSelection() {
    setState(_selectedIds.clear);
    widget.onSelectionChanged({});
  }

  // ── Actions on the selected rows (called from MainScreen's app bar) ───────

  Future<void> pinSelected(Set<String> ids) async {
    final settings = AppSettings.instance;
    // All pinned already → unpin them; otherwise pin the ones that are not.
    final allPinned = ids.every(settings.pinned.contains);
    for (final id in ids) {
      if (allPinned || !settings.pinned.contains(id)) {
        final ok = await settings.togglePinned(id);
        if (!ok && mounted) {
          showAppSnack(
            context,
            'You can pin up to ${AppSettings.maxPinned} chats',
          );
          break;
        }
      }
    }
    if (mounted) clearSelection();
  }

  Future<void> muteSelected(Set<String> ids) async {
    final settings = AppSettings.instance;
    final allMuted = ids.every(settings.muted.contains);
    for (final id in ids) {
      await settings.setMuted(id, !allMuted);
    }
    if (mounted) {
      clearSelection();
      showAppSnack(context, allMuted ? 'Notifications on'.tr : 'Muted'.tr);
    }
  }

  /// Adds the selected rows to favourites, or removes them if they all are.
  Future<void> favouriteSelected(Set<String> ids) async {
    final settings = AppSettings.instance;
    final all = ids.every(settings.favourites.contains);
    for (final id in ids) {
      await settings.setFavourite(id, !all);
    }
    if (mounted) {
      clearSelection();
      showAppSnack(
        context,
        all ? 'Removed from favourites'.tr : 'Added to favourites'.tr,
      );
    }
  }

  Future<void> archiveSelected(Set<String> ids) async {
    for (final id in ids) {
      await AppSettings.instance.setArchived(id, true);
    }
    if (mounted) {
      clearSelection();
      showAppSnack(context, 'Archived'.tr);
    }
  }

  // Called by MainScreen's delete button: chats and groups, from this
  // phone only.
  Future<void> deleteSelected(Set<String> ids) async {
    final chatIds = ids
        .where((id) => _chats?.any((c) => c.id == id) ?? false)
        .toSet();
    final groups = [
      for (final g in _groups ?? const <GroupModel>[])
        if (ids.contains(g.id)) g,
    ];
    final count = chatIds.length + groups.length;
    if (count == 0) return;
    final inGroups = groups.any((g) => g.isMember(_currentUid));
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          count == 1
              ? (groups.isEmpty
                    ? 'Delete this chat?'.tr
                    : 'Delete this group?'.tr)
              : 'Delete $count chats?',
        ),
        content: Text(
          inGroups
              ? "The messages are deleted from this phone. You stay in the group: "
                        "a new message brings it back to your chats."
                    .tr
              : groups.isNotEmpty && chatIds.isEmpty
              ? 'The messages are deleted from this phone. The group goes on '
                        'for its members.'
                    .tr
              : 'The messages are removed from this phone. '
                        'The other person keeps their copy.'
                    .tr,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete'.tr, style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    for (final chatId in chatIds) {
      try {
        await _firestoreService.deleteChatForUser(
          chatId: chatId,
          userId: _currentUid,
        );
        await AppSettings.instance.setArchived(chatId, false);
        await AppSettings.instance.setDraft(chatId, '');
      } catch (_) {}
    }
    for (final g in groups) {
      try {
        await _firestoreService.deleteGroupForMe(g, _currentUid);
        await AppSettings.instance.setArchived(g.id, false);
        await AppSettings.instance.setDraft(g.id, '');
      } catch (_) {}
    }
    if (mounted) clearSelection();
  }

  MessageStatus? _lastStatus(ChatModel chat, String otherUid) {
    if (chat.lastMessageSenderId != _currentUid ||
        chat.lastMessage.isEmpty ||
        chat.isSelf) {
      return null;
    }
    final ts = chat.lastMessageClientTs;
    if (ts > 0 && (chat.read[otherUid] ?? 0) >= ts) return MessageStatus.read;
    if (ts > 0 && (chat.delivered[otherUid] ?? 0) >= ts) {
      return MessageStatus.delivered;
    }
    return MessageStatus.sent;
  }

  void _previewImage(String url) {
    Navigator.of(context).push(
      PageRouteBuilder(
        opaque: true,
        barrierColor: Colors.black,
        pageBuilder: (_, _, _) =>
            ImagePreviewDialog(imageUrl: url, isGif: false, protected: true),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  /// Search: a person by username or display name, a group by its name.
  bool _matches(_Conv c, String q) {
    if (c.isGroup) return c.group!.name.toLowerCase().contains(q);
    final uid = c.chat!.otherUserId(_currentUid);
    final user = _people[uid] ?? UserCache.instance.peek(uid);
    return user != null && user.matches(q);
  }

  int _unread(_Conv c) => c.isGroup
      ? c.group!.getUnreadCount(_currentUid)
      : c.chat!.getUnreadCount(_currentUid);

  /// Searches message text on this phone (names are matched in [_visible]).
  void _onSearch(String value) {
    setState(() => _query = value);
    _searchDebounce?.cancel();
    final q = value.trim();
    if (q.length < 2) {
      if (_messageHits.isNotEmpty) setState(() => _messageHits = const []);
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 220), () async {
      final hits = await ChatRepository.instance.searchAll(q);
      if (!mounted || _query.trim() != q) return;
      final settings = AppSettings.instance;
      setState(
        // Locked chats stay hidden until they are unlocked.
        () => _messageHits = hits
            .where((m) => !settings.locked.contains(m.convId))
            .take(60)
            .toList(),
      );
    });
  }

  String _titleOf(String convId, bool isGroup) {
    if (isGroup) {
      for (final g in _groups ?? const <GroupModel>[]) {
        if (g.id == convId) return g.name;
      }
      return 'Group'.tr;
    }
    final peer = convId
        .split('_')
        .firstWhere((u) => u != _currentUid, orElse: () => convId);
    return (_people[peer] ?? UserCache.instance.peek(peer))?.name ?? '';
  }

  void _openHit(MessageModel m) {
    FocusManager.instance.primaryFocus?.unfocus();
    if (m.isGroup) {
      TwoPane.openChat(context, AppRoutes.groupChat, {
        'groupId': m.convId,
        'scrollToMessageId': m.id,
      });
    } else {
      final peer = m.convId
          .split('_')
          .firstWhere((u) => u != _currentUid, orElse: () => m.convId);
      TwoPane.openChat(context, AppRoutes.chat, {
        'otherUid': peer,
        'scrollToMessageId': m.id,
      });
    }
  }

  List<_Conv> _visible(AppSettings settings) {
    final all = <_Conv>[
      // Blocked people's chats stay (read-only), like after "Remove friend".
      for (final c in _chats ?? const <ChatModel>[]) _Conv.chat(c),
      for (final g in _groups ?? const <GroupModel>[]) _Conv.group(g),
    ]..sort((a, b) => b.time.compareTo(a.time));

    bool archived(_Conv c) => settings.archived.contains(c.id);
    bool locked(_Conv c) => settings.locked.contains(c.id);

    Iterable<_Conv> list;
    if (widget.lockedOnly) {
      list = all.where(locked);
    } else if (widget.archivedOnly) {
      list = all.where((c) => archived(c) && !locked(c));
    } else {
      final open = all.where((c) => !archived(c) && !locked(c)).toList();
      list = [
        ...open.where((c) => settings.pinned.contains(c.id)),
        ...open.where((c) => !settings.pinned.contains(c.id)),
      ];
    }

    final folder = _folder == null
        ? null
        : settings.folders.where((f) => f.id == _folder).firstOrNull;
    if (!_special && folder != null) {
      list = list.where((c) => folder.chats.contains(c.id));
    } else if (!_special) {
      list = switch (_filter) {
        _Filter.all => list,
        _Filter.unread => list.where((c) => _unread(c) > 0),
        _Filter.favourites => list.where(
          (c) => settings.favourites.contains(c.id),
        ),
        _Filter.groups => list.where((c) => c.isGroup),
      };
    }

    final q = _query.trim().toLowerCase().replaceFirst(RegExp('^@'), '');
    if (q.isNotEmpty) list = list.where((c) => _matches(c, q));
    return list.toList();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettings>();
    final list = _buildList(settings);
    if (_special) return list;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          child: TextField(
            controller: _search,
            textInputAction: TextInputAction.search,
            onChanged: _onSearch,
            decoration: InputDecoration(
              hintText: 'Search chats, people and messages'.tr,
              prefixIcon: Icon(Icons.search, color: AppColors.textSecondary),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      icon: Icon(Icons.clear, color: AppColors.textSecondary),
                      onPressed: () {
                        _search.clear();
                        _onSearch('');
                      },
                    ),
              contentPadding: const EdgeInsets.symmetric(vertical: 0),
            ),
          ),
        ),
        if (_query.trim().isEmpty) _filters(settings),
        Expanded(child: list),
      ],
    );
  }

  /// All · Unread · Favourites · Groups, like WhatsApp.
  Widget _filters(AppSettings settings) {
    final unread = [
      for (final c in _chats ?? const <ChatModel>[])
        if (c.getUnreadCount(_currentUid) > 0 &&
            !settings.archived.contains(c.id) &&
            !settings.locked.contains(c.id))
          1,
      for (final g in _groups ?? const <GroupModel>[])
        if (g.getUnreadCount(_currentUid) > 0 &&
            !settings.archived.contains(g.id) &&
            !settings.locked.contains(g.id))
          1,
    ].length;

    // The chosen folder was deleted: back to All.
    if (_folder != null && !settings.folders.any((f) => f.id == _folder)) {
      _folder = null;
    }

    Widget chip(
      _Filter? f,
      String label, {
      int count = 0,
      ChatFolder? folder,
      VoidCallback? onTap,
    }) {
      final on = folder != null
          ? _folder == folder.id
          : f != null && _folder == null && _filter == f;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: PressableScale(
          onTap: () {
            HapticFeedback.selectionClick();
            if (onTap != null) return onTap();
            setState(() {
              _folder = folder?.id;
              if (f != null) _filter = f;
            });
          },
          onLongPress: folder == null
              ? null
              : () => editChatFolder(
                  context,
                  folder: folder,
                  choices: _folderChoices(settings),
                ),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 7),
            decoration: BoxDecoration(
              color: on
                  ? AppColors.primary.withValues(
                      alpha: AppColors.dark ? 0.28 : 0.13,
                    )
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: on
                    ? AppColors.primary.withValues(alpha: 0.55)
                    : AppColors.divider,
              ),
            ),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: label),
                  if (count > 0)
                    TextSpan(
                      text: '  $count',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: on ? AppColors.primary : AppColors.textSecondary,
                      ),
                    ),
                ],
              ),
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                color: on ? AppColors.primary : AppColors.textPrimary,
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: 46,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 6),
        children: [
          chip(_Filter.all, 'All'.tr),
          chip(_Filter.unread, 'Unread'.tr, count: unread),
          chip(_Filter.favourites, 'Favourites'.tr),
          chip(_Filter.groups, 'Groups'.tr),
          for (final folder in settings.folders)
            chip(
              null,
              folder.name,
              folder: folder,
              count: _folderUnread(folder, settings),
            ),
          chip(
            null,
            settings.folders.isEmpty ? '+ ${'Folder'.tr}' : '+',
            onTap: () =>
                editChatFolder(context, choices: _folderChoices(settings)),
          ),
        ],
      ),
    );
  }

  /// Every chat and group not locked, for picking a folder's chats.
  List<FolderChoice> _folderChoices(AppSettings settings) {
    final all = [
      for (final c in _chats ?? const <ChatModel>[]) _Conv.chat(c),
      for (final g in _groups ?? const <GroupModel>[]) _Conv.group(g),
    ]..sort((a, b) => b.time.compareTo(a.time));
    return [
      for (final c in all)
        if (!settings.locked.contains(c.id))
          c.isGroup
              ? FolderChoice(
                  id: c.id,
                  isGroup: true,
                  name: c.group!.name,
                  image: c.group!.image,
                )
              : FolderChoice(
                  id: c.id,
                  isGroup: false,
                  peerUid: c.chat!.otherUserId(_currentUid),
                ),
    ];
  }

  /// Chats with unread messages in [folder].
  int _folderUnread(ChatFolder folder, AppSettings settings) => [
    for (final c in _chats ?? const <ChatModel>[])
      if (folder.chats.contains(c.id) &&
          !settings.locked.contains(c.id) &&
          c.getUnreadCount(_currentUid) > 0)
        1,
    for (final g in _groups ?? const <GroupModel>[])
      if (folder.chats.contains(g.id) &&
          !settings.locked.contains(g.id) &&
          g.getUnreadCount(_currentUid) > 0)
        1,
  ].length;

  /// Rows above the list leading to archived and locked chats.
  List<Widget> _folders(AppSettings settings) {
    if (_special ||
        _query.trim().isNotEmpty ||
        _filter != _Filter.all ||
        _folder != null) {
      return const [];
    }
    final ids = {
      for (final c in _chats ?? const <ChatModel>[]) c.id,
      for (final g in _groups ?? const <GroupModel>[]) g.id,
    };
    final locked = ids.where(settings.locked.contains).length;
    final archived = ids
        .where(
          (id) =>
              settings.archived.contains(id) && !settings.locked.contains(id),
        )
        .length;
    return [
      if (archived > 0)
        _FolderRow(
          icon: Icons.archive_outlined,
          label: 'Archived'.tr,
          count: archived,
          onTap: () => Navigator.pushNamed(context, AppRoutes.archived),
        ),
      if (locked > 0)
        _FolderRow(
          icon: Icons.lock_outline_rounded,
          label: 'Locked chats'.tr,
          count: locked,
          // Fingerprint / face / PIN first.
          onTap: () => openLockedChats(context),
        ),
    ];
  }

  /// "Messages" results under the matching chats while searching.
  List<Widget> _messageRows() {
    if (_query.trim().length < 2 || _messageHits.isEmpty) return const [];
    final q = _query.trim();
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
        child: Text(
          'Messages'.tr,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w800,
            color: AppColors.primary,
            letterSpacing: 0.3,
          ),
        ),
      ),
      for (final m in _messageHits)
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          title: Text(
            _titleOf(m.convId, m.isGroup),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: _highlight(m.content, q),
          trailing: Text(
            DateFormat('d MMM').format(m.timestamp),
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
          onTap: () => _openHit(m),
        ),
    ];
  }

  /// [text] with [q] in bold, trimmed so the match stays visible.
  Widget _highlight(String text, String q) {
    final at = text.toLowerCase().indexOf(q.toLowerCase());
    final style = TextStyle(fontSize: 13.5, color: AppColors.textSecondary);
    if (at < 0) {
      return Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    final start = at > 40 ? at - 30 : 0;
    final shown = (start > 0 ? '…' : '') + text.substring(start);
    final offset = at - start + (start > 0 ? 1 : 0);
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          TextSpan(text: shown.substring(0, offset)),
          TextSpan(
            text: shown.substring(offset, offset + q.length),
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: AppColors.textPrimary,
            ),
          ),
          TextSpan(text: shown.substring(offset + q.length)),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }

  Widget _buildList(AppSettings settings) {
    if (_chats == null && _groups == null) {
      if (_error != null) {
        return EmptyState(
          icon: Icons.cloud_off_rounded,
          title: "Couldn't load your chats",
          message: '$_error'.contains('permission-denied')
              ? "The server refused the request (permission-denied). "
                    "The app's Firebase rules need updating."
              : 'Check your connection and try again.'.tr,
        );
      }
      return ListView.builder(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: 8),
        itemCount: 7,
        itemBuilder: (_, _) => const SkeletonListTile(),
      );
    }

    final rows = _visible(settings);
    final folders = _folders(settings);
    // A whole phone number: whoever has it, on Amigos or not.
    final number = _special ? null : Invite.numberIn(_query);
    final hits = [
      if (number != null)
        NumberSearchResult(key: ValueKey('number $number'), number: number),
      ..._messageRows(),
    ];

    if (rows.isEmpty && folders.isEmpty && hits.isEmpty) {
      if (_query.trim().isNotEmpty) {
        return EmptyState(
          icon: Icons.search_off_rounded,
          title: 'Nothing found'.tr,
          message: 'Try a different word.'.tr,
        );
      }
      if (!_special && _folder != null) {
        return EmptyState(
          icon: Icons.folder_open_rounded,
          title: 'No chats in this folder'.tr,
          message: 'Long-press the folder tab to add chats.'.tr,
        );
      }
      if (!_special && _filter != _Filter.all) {
        return EmptyState(
          icon: switch (_filter) {
            _Filter.unread => Icons.mark_chat_read_outlined,
            _Filter.favourites => Icons.favorite_border_rounded,
            _ => Icons.groups_outlined,
          },
          title: switch (_filter) {
            _Filter.unread => 'No unread chats'.tr,
            _Filter.favourites => 'No favourites yet'.tr,
            _ => 'No groups yet'.tr,
          },
          message: switch (_filter) {
            _Filter.favourites =>
              'Long-press a chat or group and add it to favourites.'.tr,
            _Filter.groups =>
              'Create a group to chat and call with several friends.'.tr,
            _ => 'You are all caught up.'.tr,
          },
        );
      }
      return EmptyState(
        icon: widget.lockedOnly
            ? Icons.lock_outline_rounded
            : widget.archivedOnly
            ? Icons.archive_outlined
            : Icons.forum_outlined,
        title: widget.lockedOnly
            ? 'No locked chats'.tr
            : widget.archivedOnly
            ? 'No archived chats'.tr
            : 'No conversations yet'.tr,
        message: widget.lockedOnly
            ? 'Open a chat, tap the menu and choose Lock chat to hide it '
                  'behind your fingerprint.'
            : widget.archivedOnly
            ? 'Long-press a chat and choose Archive to tidy it away here.'.tr
            : 'Add friends from the People tab to start chatting.'.tr,
      );
    }

    final list = ListView.builder(
      // A short list can be pulled down too.
      physics: _special ? null : const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.only(
        top: 4,
        bottom: MediaQuery.paddingOf(context).bottom + 24,
      ),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: rows.length + hits.length,
      // A chat moving to the top keeps its row (no fade-in replay).
      findChildIndexCallback: (key) {
        if (key is! ValueKey<String>) return null;
        final i = rows.indexWhere((r) => r.id == key.value);
        return i < 0 ? null : i;
      },
      itemBuilder: (context, index) {
        if (index >= rows.length) return hits[index - rows.length];
        final row = rows[index];
        return FadeSlideIn(
          key: ValueKey(row.id),
          index: index,
          child: row.isGroup
              ? _groupTile(row.group!, settings)
              : _chatTile(row.chat!, settings),
        );
      },
    );
    if (_special) return list;
    return PullDownRows(always: rows.isEmpty, rows: folders, child: list);
  }

  void _onLongPress(String id, String title, {VoidCallback? onDelete}) {
    if (_special) {
      showConversationActions(
        context,
        convId: id,
        title: title,
        onDelete: onDelete,
      );
    } else {
      _toggleSelect(id);
    }
  }

  Widget _chatTile(ChatModel chat, AppSettings settings) {
    final otherUid = chat.otherUserId(_currentUid);
    return UserBuilder(
      uid: otherUid,
      builder: (context, user) => LatestMessageBuilder(
        convId: chat.id,
        builder: (context, latest) => ConversationTile(
          title: chat.isSelf
              ? '${user?.name ?? ''} (${'You'.tr})'
              : user?.name ?? '',
          imageUrl: user?.profilePic,
          online: user?.online,
          storyRing: _ringFor(otherUid, StoryService.instance.seenIds.value),
          onAvatarTap:
              _isSelecting ||
                  _ringFor(otherUid, StoryService.instance.seenIds.value) ==
                      StoryRing.none
              ? null
              : () => _openStories(otherUid),
          preview: chat.lastMessage.isEmpty
              ? ''
              : (latest?.preview ?? '🔒 Encrypted message'),
          time: chat.lastMessage.isEmpty ? null : chat.lastMessageTime,
          unread: chat.getUnreadCount(_currentUid),
          selected: _selectedIds.contains(chat.id),
          pinned: settings.pinned.contains(chat.id),
          muted: settings.muted.contains(chat.id),
          draft: settings.draftFor(chat.id),
          lastStatus: _lastStatus(chat, otherUid),
          onLongPress: () => _onLongPress(
            chat.id,
            user?.name ?? 'Chat'.tr,
            onDelete: () => deleteSelected({chat.id}),
          ),
          onTap: () {
            if (_isSelecting) {
              _toggleSelect(chat.id);
            } else {
              TwoPane.openChat(context, AppRoutes.chat, otherUid);
            }
          },
        ),
      ),
    );
  }

  /// "You left", "Asha removed you": the last line of a group you are out of.
  String _exitLine(GroupEvent exit) {
    if (exit.type == 'left') return 'You left'.tr;
    if (exit.by.isEmpty || exit.by == _currentUid) {
      return 'You were removed'.tr;
    }
    final name = UserCache.instance.peek(exit.by)?.name;
    return name == null || name.isEmpty
        ? 'You were removed'.tr
        : '{name} removed you'.tr.replaceAll('{name}', name);
  }

  Widget _groupTile(GroupModel group, AppSettings settings) {
    final exit = group.exitOf(_currentUid);
    if (exit != null) {
      if (exit.by.isNotEmpty && UserCache.instance.peek(exit.by) == null) {
        UserCache.instance.get(exit.by).then((_) {
          if (mounted) setState(() {});
        });
      }
      return ConversationTile(
        title: group.name,
        imageUrl: group.image,
        fallbackIcon: Icons.groups_rounded,
        preview: _exitLine(exit),
        time: exit.time,
        unread: 0,
        selected: _selectedIds.contains(group.id),
        pinned: settings.pinned.contains(group.id),
        muted: settings.muted.contains(group.id),
        draft: '',
        onAvatarTap: group.image.isNotEmpty && !_isSelecting
            ? () => _previewImage(group.image)
            : null,
        onLongPress: () => _onLongPress(
          group.id,
          group.name,
          onDelete: () => deleteSelected({group.id}),
        ),
        onTap: () {
          if (_isSelecting) {
            _toggleSelect(group.id);
          } else {
            TwoPane.openChat(context, AppRoutes.groupChat, group.id);
          }
        },
      );
    }
    return LatestMessageBuilder(
      convId: group.id,
      builder: (context, latest) => ConversationTile(
        title: group.name,
        imageUrl: group.image,
        fallbackIcon: Icons.groups_rounded,
        preview: group.lastMessage.isEmpty
            ? group.members.length == 1
                  ? '1 member'
                  : '${group.members.length} members'
            : (latest?.preview ?? '🔒 Encrypted message'),
        time: group.lastMessage.isEmpty ? null : group.lastMessageTime,
        unread: group.getUnreadCount(_currentUid),
        selected: _selectedIds.contains(group.id),
        pinned: settings.pinned.contains(group.id),
        muted: settings.muted.contains(group.id),
        draft: settings.draftFor(group.id),
        onAvatarTap: group.image.isNotEmpty && !_isSelecting
            ? () => _previewImage(group.image)
            : null,
        onLongPress: () => _onLongPress(
          group.id,
          group.name,
          onDelete: () => deleteSelected({group.id}),
        ),
        onTap: () {
          if (_isSelecting) {
            _toggleSelect(group.id);
          } else {
            TwoPane.openChat(context, AppRoutes.groupChat, group.id);
          }
        },
      ),
    );
  }
}

/// Opens the locked-chats folder after the user proves it is them.
Future<void> openLockedChats(BuildContext context) async {
  if (!await AppLock.requireScreenLock(context)) return;
  if (!context.mounted) return;
  final ok = await AppLock.authenticate('Unlock your locked chats'.tr);
  if (ok && context.mounted) {
    Navigator.pushNamed(context, AppRoutes.lockedChats);
  }
}

/// "Archived" / "Locked chats" row at the top of the chat list.
class _FolderRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final int count;
  final VoidCallback onTap;

  const _FolderRow({
    required this.icon,
    required this.label,
    required this.count,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 26),
      leading: Icon(icon, color: AppColors.textSecondary),
      title: Text(label),
      trailing: Text(
        '$count',
        style: const TextStyle(
          color: AppColors.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
      onTap: onTap,
    );
  }
}
