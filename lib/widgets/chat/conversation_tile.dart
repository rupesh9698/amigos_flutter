import '../../services/relationships.dart';
import 'package:amigos/l10n/l10n.dart';
import '../../services/app_lock.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../config/app_colors.dart';
import '../../models/message_model.dart';
import '../../models/user_model.dart';
import '../../services/app_settings.dart';
import '../../services/chat_repository.dart';
import '../../services/user_cache.dart';
import '../common/animations.dart';

/// Builds with a user's profile: instantly from the cache when we have it,
/// otherwise once it has been fetched. Replaces per-row `FutureBuilder`s that
/// hit Firestore again on every rebuild.
class UserBuilder extends StatefulWidget {
  final String uid;
  final Widget Function(BuildContext context, UserModel? user) builder;

  const UserBuilder({super.key, required this.uid, required this.builder});

  @override
  State<UserBuilder> createState() => _UserBuilderState();
}

class _UserBuilderState extends State<UserBuilder> {
  UserModel? _user;
  StreamSubscription<UserModel?>? _sub;

  @override
  void initState() {
    super.initState();
    _listen();
    Relationships.revision.addListener(_onFriendsChanged);
  }

  /// A friends-only photo shows once the friend list has arrived.
  void _onFriendsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant UserBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uid != widget.uid) _listen();
  }

  /// Follows the profile live: a name that could not be fetched (weak
  /// network) fills itself in once the connection is back.
  void _listen() {
    _sub?.cancel();
    _user = UserCache.instance.peek(widget.uid);
    _sub = UserCache.instance.watch(widget.uid).listen((user) {
      if (mounted && user != null && !identical(user, _user)) {
        setState(() => _user = user);
      }
    });
  }

  @override
  void dispose() {
    Relationships.revision.removeListener(_onFriendsChanged);
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _user);
}

/// Shows the newest message of a conversation from the on-device store and
/// keeps itself up to date. Used because the server cannot read (and so
/// cannot provide) the preview of an encrypted message.
class LatestMessageBuilder extends StatefulWidget {
  final String convId;
  final Widget Function(BuildContext context, MessageModel? latest) builder;

  const LatestMessageBuilder({
    super.key,
    required this.convId,
    required this.builder,
  });

  @override
  State<LatestMessageBuilder> createState() => _LatestMessageBuilderState();
}

class _LatestMessageBuilderState extends State<LatestMessageBuilder> {
  static final Map<String, MessageModel?> _cache = {};

  MessageModel? _latest;
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    _latest = _cache[widget.convId];
    _load();
    _sub = ChatRepository.instance.watch(widget.convId).listen((_) => _load());
  }

  Future<void> _load() async {
    try {
      final latest = await ChatRepository.instance.latest(widget.convId);
      _cache[widget.convId] = latest;
      if (mounted && latest?.id != _latest?.id ||
          latest?.isDeleted != _latest?.isDeleted) {
        if (mounted) setState(() => _latest = latest);
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _latest);
}

String formatListTime(DateTime time) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(time.year, time.month, time.day);
  final diff = today.difference(day).inDays;
  if (diff <= 0) return DateFormat('h:mm a').format(time);
  if (diff == 1) return 'Yesterday'.tr;
  if (diff < 7) return DateFormat('EEE').format(time);
  return DateFormat('dd/MM/yy').format(time);
}

/// A row in the Chats / Groups list.
/// Ring around a chat photo when that person has a live story.
enum StoryRing { none, unseen, seen }

/// Wraps an avatar in a story ring: brand colours while there is something
/// new to see, grey once everything has been seen.
class StoryRingAvatar extends StatelessWidget {
  final StoryRing ring;
  final Widget child;
  const StoryRingAvatar({super.key, required this.ring, required this.child});

  @override
  Widget build(BuildContext context) {
    if (ring == StoryRing.none) return child;
    return Container(
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: ring == StoryRing.unseen
            ? const SweepGradient(
                colors: [
                  AppColors.primaryLight,
                  AppColors.primary,
                  AppColors.primaryDark,
                  AppColors.primaryLight,
                ],
              )
            : null,
        color: ring == StoryRing.seen ? AppColors.offline : null,
      ),
      child: Container(
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: AppColors.surface,
        ),
        child: child,
      ),
    );
  }
}

class ConversationTile extends StatelessWidget {
  final String title;
  final String? imageUrl;
  final bool? online;
  final IconData? fallbackIcon;
  final String preview;
  final DateTime? time;
  final int unread;
  final bool selected;

  final bool pinned;
  final bool muted;

  /// Unsent text typed in this chat; shown instead of the last message.
  final String draft;

  /// Tick for "my message was the last one"; null hides it.
  final MessageStatus? lastStatus;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onAvatarTap;

  /// Story ring around the photo (1:1 chats).
  final StoryRing storyRing;

  const ConversationTile({
    super.key,
    required this.title,
    required this.imageUrl,
    required this.preview,
    required this.onTap,
    this.online,
    this.fallbackIcon,
    this.time,
    this.unread = 0,
    this.selected = false,
    this.pinned = false,
    this.muted = false,
    this.draft = '',
    this.lastStatus,
    this.onLongPress,
    this.onAvatarTap,
    this.storyRing = StoryRing.none,
  });

  @override
  Widget build(BuildContext context) {
    final hasUnread = unread > 0;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: selected ? AppColors.surfaceTint : AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: selected ? AppColors.primary : Colors.transparent,
          width: 1.2,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 14, 10),
            child: Row(
              children: [
                GestureDetector(
                  onTap: onAvatarTap,
                  child: PopSwitcher(
                    child: selected
                        ? Container(
                            key: const ValueKey('check'),
                            width: 54,
                            height: 54,
                            decoration: const BoxDecoration(
                              color: AppColors.primary,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.check_rounded,
                              color: Colors.white,
                              size: 28,
                            ),
                          )
                        : StoryRingAvatar(
                            key: const ValueKey('avatar'),
                            ring: storyRing,
                            child: AppAvatar(
                              imageUrl: imageUrl,
                              name: title,
                              // Slightly smaller inside a ring, same overall size.
                              radius: storyRing == StoryRing.none ? 27 : 22.5,
                              online: online,
                              fallbackIcon: fallbackIcon,
                            ),
                          ),
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: title.isEmpty
                                ? const Align(
                                    alignment: Alignment.centerLeft,
                                    child: Skeleton(width: 120, height: 14),
                                  )
                                : Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: hasUnread
                                          ? FontWeight.w800
                                          : FontWeight.w600,
                                      color: AppColors.textPrimary,
                                    ),
                                  ),
                          ),
                          if (time != null)
                            Text(
                              formatListTime(time!),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: hasUnread
                                    ? FontWeight.w700
                                    : FontWeight.w400,
                                color: hasUnread
                                    ? AppColors.primary
                                    : AppColors.textSecondary,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          if (draft.isNotEmpty)
                            Padding(
                              padding: EdgeInsets.only(right: 4),
                              child: Text(
                                'Draft:'.tr,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.success,
                                ),
                              ),
                            )
                          else if (lastStatus != null)
                            Padding(
                              padding: const EdgeInsets.only(right: 4),
                              child: Icon(
                                lastStatus == MessageStatus.sent
                                    ? Icons.done_rounded
                                    : Icons.done_all_rounded,
                                size: 16,
                                color: lastStatus == MessageStatus.read
                                    ? AppColors.primary
                                    : AppColors.textSecondary,
                              ),
                            ),
                          Expanded(
                            child: Text(
                              draft.isNotEmpty
                                  ? draft
                                  : preview.isEmpty
                                  ? 'Say hello 👋'.tr
                                  : preview,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: hasUnread
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: hasUnread
                                    ? AppColors.textPrimary
                                    : AppColors.textSecondary,
                              ),
                            ),
                          ),
                          if (muted)
                            Padding(
                              padding: EdgeInsets.only(left: 6),
                              child: Icon(
                                Icons.notifications_off_rounded,
                                size: 15,
                                color: AppColors.offline,
                              ),
                            ),
                          if (pinned)
                            Padding(
                              padding: EdgeInsets.only(left: 6),
                              child: Icon(
                                Icons.push_pin_rounded,
                                size: 15,
                                color: AppColors.offline,
                              ),
                            ),
                          PopSwitcher(
                            child: hasUnread
                                ? Container(
                                    key: ValueKey(unread),
                                    margin: const EdgeInsets.only(left: 8),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 3,
                                    ),
                                    constraints: const BoxConstraints(
                                      minWidth: 22,
                                    ),
                                    decoration: BoxDecoration(
                                      gradient: AppColors.brandGradient,
                                      borderRadius: BorderRadius.circular(11),
                                    ),
                                    child: Text(
                                      unread > 99 ? '99+' : '$unread',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  )
                                : const SizedBox.shrink(key: ValueKey('none')),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Long-press menu for a chat or group: pin, mute, archive (and delete).
Future<void> showConversationActions(
  BuildContext context, {
  required String convId,
  required String title,
  VoidCallback? onDelete,
}) {
  final settings = AppSettings.instance;
  final pinned = settings.pinned.contains(convId);
  final favourite = settings.favourites.contains(convId);
  final muted = settings.muted.contains(convId);
  final archived = settings.archived.contains(convId);
  final locked = settings.locked.contains(convId);

  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) {
      Widget item(
        IconData icon,
        String label,
        VoidCallback onTap, {
        Color? color,
      }) {
        return ListTile(
          leading: Icon(icon, color: color),
          title: Text(label, style: TextStyle(color: color)),
          onTap: () {
            Navigator.pop(ctx);
            onTap();
          },
        );
      }

      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
                ),
              ),
            ),
            if (!archived)
              item(
                favourite
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                favourite
                    ? 'Remove from favourites'.tr
                    : 'Add to favourites'.tr,
                () => settings.setFavourite(convId, !favourite),
              ),
            item(
              pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
              pinned ? 'Unpin'.tr : 'Pin to top'.tr,
              () async {
                final ok = await settings.togglePinned(convId);
                if (!ok && context.mounted) {
                  showAppSnack(
                    context,
                    'You can pin up to ${AppSettings.maxPinned} chats',
                  );
                }
              },
            ),
            item(
              muted
                  ? Icons.notifications_active_outlined
                  : Icons.notifications_off_outlined,
              muted ? 'Unmute notifications'.tr : 'Mute notifications'.tr,
              () => settings.setMuted(convId, !muted),
            ),
            item(
              archived ? Icons.unarchive_outlined : Icons.archive_outlined,
              archived ? 'Unarchive'.tr : 'Archive'.tr,
              () => settings.setArchived(convId, !archived),
            ),
            item(
              locked ? Icons.lock_open_rounded : Icons.lock_outline_rounded,
              locked ? 'Unlock chat'.tr : 'Lock chat'.tr,
              () async {
                // Locking and unlocking both need the owner's fingerprint.
                final ok = await AppLock.authenticate(
                  locked ? 'Unlock this chat'.tr : 'Lock this chat'.tr,
                );
                if (ok) await settings.setLocked(convId, !locked);
              },
            ),
            if (onDelete != null)
              item(
                Icons.delete_outline_rounded,
                'Delete chat'.tr,
                onDelete,
                color: AppColors.error,
              ),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
}
