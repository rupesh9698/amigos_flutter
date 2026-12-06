import '../../services/secure_media.dart';
import 'package:amigos/config/cache_config.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:amigos/screens/call/video_player_screen.dart';
import 'package:amigos/widgets/chat/image_preview_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/post_model.dart';
import '../../models/user_model.dart';
import '../../services/app_settings.dart';
import '../../services/story_service.dart';
import '../common/animations.dart';
import 'post_video_player.dart';

/// The font of a text story.
TextStyle storyFont(int font) => switch (font) {
  1 => const TextStyle(fontFamily: 'serif', fontWeight: FontWeight.w600),
  2 => const TextStyle(fontFamily: 'cursive', fontWeight: FontWeight.w600),
  3 => const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w700),
  _ => const TextStyle(fontWeight: FontWeight.w800),
};

/// One story in a list: who shared it, the photo or video, and what the
/// viewer can do with it.
///
/// * Friends see a heart and a reply box. Both go privately to the owner
///   (as chat messages); no counts are shown.
/// * The owner sees how many people liked it, and can keep or delete it.
class StoryCard extends StatelessWidget {
  final PostModel post;
  final UserModel author;
  final String currentUid;

  /// Opens the full-screen viewer at this story (Story tab, profiles).
  final VoidCallback? onOpen;

  const StoryCard({
    super.key,
    required this.post,
    required this.author,
    required this.currentUid,
    this.onOpen,
  });

  bool get _mine => post.userId == currentUid;

  Future<void> _like(BuildContext context, bool liked) async {
    HapticFeedback.lightImpact();
    try {
      await StoryService.instance.setLiked(post, liked);
    } catch (_) {
      if (context.mounted) {
        showAppSnack(context, 'Something went wrong.'.tr, error: true);
      }
    }
  }

  Future<void> _delete(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete Story'.tr),
        content: Text('This story will be permanently deleted.'.tr),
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
    if (ok == true) await StoryService.instance.delete(post);
  }

  Future<void> _toggleKeep(BuildContext context) async {
    final keep = !post.keep;
    await StoryService.instance.setKeep(post, keep);
    if (context.mounted) {
      showAppSnack(
        context,
        keep
            ? 'This story will stay on your profile'.tr
            : 'This story will be deleted after 24 hours'.tr,
      );
    }
  }

  Future<void> _addToHighlight(BuildContext context) async {
    final existing = await StoryService.instance.highlightsOf(currentUid).first;
    if (!context.mounted) return;
    final title = await showDialog<String>(
      context: context,
      builder: (d) {
        final c = TextEditingController();
        return AlertDialog(
          title: Text('Add to highlight'.tr),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final h in existing)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.collections_bookmark_outlined),
                  title: Text(h.title),
                  onTap: () => Navigator.pop(d, h.title),
                ),
              TextField(
                controller: c,
                maxLength: 24,
                decoration: InputDecoration(hintText: 'New highlight name'.tr),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d),
              child: Text('Cancel'.tr),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, c.text.trim()),
              child: Text('Add'.tr),
            ),
          ],
        );
      },
    );
    if (title == null || title.isEmpty) return;
    await StoryService.instance.addToHighlight(post, title);
    if (context.mounted) showAppSnack(context, 'Added to highlight'.tr);
  }

  Future<void> _mute(BuildContext context) async {
    await AppSettings.instance.setStoriesMuted(post.userId, true);
    if (context.mounted) {
      showAppSnack(context, '${'Stories muted:'.tr} ${author.name}');
    }
  }

  String _when() {
    final diff = DateTime.now().difference(post.createdAt);
    if (diff.inSeconds < 60) return 'Just now'.tr;
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return DateFormat('MMM d, yyyy').format(post.createdAt);
  }

  /// Time left in the Story tab: hours, or minutes in the last hour.
  String? _left() {
    if (!post.isLive) return null;
    final left = post.expiresAt.difference(DateTime.now());
    return left.inMinutes >= 60
        ? '${left.inHours}h ${'left'.tr}'
        : '${left.inMinutes.clamp(1, 59)}m ${'left'.tr}';
  }

  /// The line under the author's name.
  String _subtitle() {
    final left = _left();
    final star = post.closeFriendsOnly ? ' · ★ ${'Close friends'.tr}' : '';
    if (left != null) return '${_when()} · $left$star';
    // Only kept stories are still shown after the 24 hours.
    return _mine ? '${_when()} · ${'Kept on your profile'.tr}' : _when();
  }

  @override
  Widget build(BuildContext context) {
    // Shown on its own (opened from a chat): it counts as viewed. In lists
    // (Stories tab, profiles) it counts as a view for the owner once most of
    // it is on screen, but keeps its coloured ring until it is opened in the
    // viewer.
    if (!_mine && onOpen == null) StoryService.instance.markSeen(post);
    final card = _card(context);
    if (_mine || onOpen == null) return card;
    final half = MediaQuery.sizeOf(context).height / 2;
    return VisibilityDetector(
      key: ValueKey('story-view-${post.id}'),
      onVisibilityChanged: (info) {
        // Mostly on screen, or filling half of it (a tall card).
        if (info.visibleFraction >= 0.6 || info.visibleBounds.height >= half) {
          StoryService.instance.countView(post);
        }
      },
      child: card,
    );
  }

  Widget _card(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      elevation: 0,
      shape: const RoundedRectangleBorder(),
      color: AppColors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Who and when ────────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 4, 8),
            child: Row(
              children: [
                GestureDetector(
                  onTap: _mine
                      ? null
                      : () => Navigator.pushNamed(
                          context,
                          AppRoutes.otherUserProfile,
                          arguments: author.uid,
                        ),
                  child: AppAvatar(
                    imageUrl: author.profilePic,
                    name: author.name,
                    radius: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        author.name,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      Text(
                        _subtitle(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!_mine)
                  PopupMenuButton<String>(
                    icon: Icon(Icons.more_vert, color: AppColors.textSecondary),
                    onSelected: (_) => _mute(context),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'mute',
                        child: Row(
                          children: [
                            Icon(
                              Icons.notifications_off_outlined,
                              color: AppColors.textSecondary,
                            ),
                            const SizedBox(width: 8),
                            Text('Mute stories'.tr),
                          ],
                        ),
                      ),
                    ],
                  ),
                if (_mine)
                  PopupMenuButton<String>(
                    icon: Icon(Icons.more_vert, color: AppColors.textSecondary),
                    onSelected: (value) => switch (value) {
                      'delete' => _delete(context),
                      'highlight' => _addToHighlight(context),
                      _ => _toggleKeep(context),
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'highlight',
                        child: Row(
                          children: [
                            Icon(
                              Icons.collections_bookmark_outlined,
                              color: AppColors.textSecondary,
                            ),
                            const SizedBox(width: 8),
                            Text('Add to highlight'.tr),
                          ],
                        ),
                      ),
                      // Once the 24 hours are over only kept stories remain,
                      // so there is nothing left to switch.
                      if (post.isLive)
                        PopupMenuItem(
                          value: 'keep',
                          child: Row(
                            children: [
                              Icon(
                                post.keep
                                    ? Icons.timer_outlined
                                    : Icons.push_pin_outlined,
                                color: AppColors.textSecondary,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                post.keep
                                    ? 'Delete after 24 hours'.tr
                                    : 'Keep on my profile'.tr,
                              ),
                            ],
                          ),
                        ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Row(
                          children: [
                            const Icon(
                              Icons.delete_outline,
                              color: AppColors.error,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'Delete Story'.tr,
                              style: const TextStyle(color: AppColors.error),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),

          // ── Photo or video ──────────────────────────────────────────────
          AspectRatio(
            aspectRatio: 1,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _media(context),
                if (post.stickers.isNotEmpty)
                  Positioned(
                    left: 10,
                    bottom: 10,
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.touch_app_rounded,
                              color: Colors.white,
                              size: 16,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'Tap to open'.tr,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // ── Like and reply ──────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 12, 0),
            child: _mine ? _ownerRow(context) : _friendRow(context),
          ),

          if (post.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: '${author.name} ',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    TextSpan(text: post.description),
                  ],
                ),
                style: TextStyle(fontSize: 14, color: AppColors.textPrimary),
              ),
            )
          else
            const SizedBox(height: 8),

          const Divider(height: 1),
        ],
      ),
    );
  }

  /// The photo, video or text of the story.
  Widget _media(BuildContext context) {
    if (post.isText) {
      return GestureDetector(
        onTap: onOpen,
        child: Container(
          color: Color(post.bgColor),
          alignment: Alignment.center,
          padding: const EdgeInsets.all(24),
          child: Text(
            post.text,
            textAlign: TextAlign.center,
            maxLines: 8,
            overflow: TextOverflow.ellipsis,
            style: storyFont(post.font).copyWith(
              color: Colors.white,
              fontSize: post.text.length < 60 ? 28 : 20,
              height: 1.3,
            ),
          ),
        ),
      );
    }
    return post.isVideo
        ? PostVideoPlayer(
            key: ValueKey(post.imageUrl),
            videoUrl: post.imageUrl,
            thumbnailUrl: post.thumbnailUrl,
            postId: post.id,
            autoplay: true,
            onTap:
                onOpen ??
                () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => VideoPlayerScreen(videoUrl: post.imageUrl),
                  ),
                ),
          )
        : GestureDetector(
            onTap:
                onOpen ??
                () => Navigator.of(context).push(
                  PageRouteBuilder(
                    opaque: true,
                    barrierColor: Colors.black,
                    pageBuilder: (_, _, _) => ImagePreviewDialog(
                      imageUrl: post.imageUrl,
                      isGif: false,
                    ),
                    transitionsBuilder: (_, animation, _, child) =>
                        FadeTransition(opacity: animation, child: child),
                  ),
                ),
            child: SecureNetworkImage(
              imageUrl: post.imageUrl,
              story: true,
              cacheManager: StoryCacheManager.instance,
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              placeholder: (_) => Container(
                color: AppColors.divider.withValues(alpha: 0.4),
                child: const Center(child: CircularProgressIndicator()),
              ),
              errorWidget: (_) => Container(
                color: AppColors.divider.withValues(alpha: 0.4),
                child: const Icon(Icons.broken_image, size: 48),
              ),
            ),
          );
  }

  /// Friends: a heart (red once liked) and a box that opens the reply sheet.
  Widget _friendRow(BuildContext context) {
    return Row(
      children: [
        StreamBuilder<bool>(
          stream: StoryService.instance.likedByMe(post.id),
          builder: (context, snap) {
            final liked = snap.data ?? false;
            return IconButton(
              tooltip: liked ? 'Unlike'.tr : 'Like'.tr,
              onPressed: () => _like(context, !liked),
              // The heart pops when the like state flips.
              icon: PopSwitcher(
                duration: const Duration(milliseconds: 260),
                child: Icon(
                  liked
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  key: ValueKey(liked),
                  color: liked
                      ? const Color(0xFFFF3B5C)
                      : AppColors.textSecondary,
                  size: 27,
                ),
              ),
            );
          },
        ),
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: () => showStoryReplySheet(context, post, author),
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: AppColors.surfaceTint,
                borderRadius: BorderRadius.circular(22),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${'Reply to'.tr} ${author.name}…',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  Icon(Icons.send_rounded, size: 18, color: AppColors.primary),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Owner: how many people viewed and liked it. Nobody else sees this.
  Widget _ownerRow(BuildContext context) {
    return StreamBuilder<List<String>>(
      stream: StoryService.instance.viewers(post),
      builder: (context, viewsSnap) => StreamBuilder<List<String>>(
        stream: StoryService.instance.likers(post),
        builder: (context, likesSnap) {
          final likes = likesSnap.data?.length ?? 0;
          final views = {
            ...?viewsSnap.data,
            // Someone who liked it has seen it too.
            ...?likesSnap.data,
          }.where((id) => id != post.userId).length;

          Widget stat(IconData icon, Color color, String text) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(width: 6),
              Text(
                text,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                  color: AppColors.textPrimary,
                ),
              ),
            ],
          );

          return InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: views == 0
                ? null
                : () => Navigator.pushNamed(
                    context,
                    AppRoutes.postLikedBy,
                    arguments: post.id,
                  ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              child: Row(
                children: [
                  stat(
                    Icons.visibility_outlined,
                    AppColors.primary,
                    views == 1 ? '1 ${'view'.tr}' : '$views ${'views'.tr}',
                  ),
                  const SizedBox(width: 18),
                  stat(
                    likes > 0
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    likes > 0
                        ? const Color(0xFFFF3B5C)
                        : AppColors.textSecondary,
                    '$likes',
                  ),
                  const Spacer(),
                  Icon(
                    Icons.lock_outline_rounded,
                    size: 13,
                    color: AppColors.textSecondary,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    'Only you can see this'.tr,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  if (views > 0)
                    Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.textSecondary,
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Lets the viewer write a private reply to [post]. It is delivered to the
/// owner as a chat message that quotes the story.
Future<void> showStoryReplySheet(
  BuildContext context,
  PostModel post,
  UserModel author,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => _ReplySheet(post: post, author: author),
  );
}

class _ReplySheet extends StatefulWidget {
  final PostModel post;
  final UserModel author;
  const _ReplySheet({required this.post, required this.author});

  @override
  State<_ReplySheet> createState() => _ReplySheetState();
}

class _ReplySheetState extends State<_ReplySheet> {
  final TextEditingController _text = TextEditingController();
  bool _sending = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final navigator = Navigator.of(context);
    String? problem;
    try {
      await StoryService.instance.reply(widget.post, text);
    } on StoryChatUnavailable {
      problem = "You can't message this person right now".tr;
    } catch (_) {
      problem = 'Could not send that'.tr;
    }
    if (!mounted) return;
    navigator.pop();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(problem ?? '${'Reply sent to'.tr} ${widget.author.name}'),
        backgroundColor: problem == null ? null : AppColors.error,
      ),
    );
  }

  static const List<String> _reactions = [
    '😂',
    '😮',
    '😍',
    '😢',
    '👏',
    '🔥',
    '🎉',
    '💯',
  ];

  Future<void> _react(String emoji) async {
    if (_sending) return;
    setState(() => _sending = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final navigator = Navigator.of(context);
    String? problem;
    try {
      await StoryService.instance.react(widget.post, emoji);
    } on StoryChatUnavailable {
      problem = "You can't message this person right now".tr;
    } catch (_) {
      problem = 'Could not send that'.tr;
    }
    if (!mounted) return;
    navigator.pop();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          problem ?? '${'Reaction sent to'.tr} ${widget.author.name} $emoji',
        ),
        backgroundColor: problem == null ? null : AppColors.error,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cover = widget.post.coverUrl;
    return Padding(
      // Lift the sheet above the keyboard.
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: widget.post.isText
                          // Text story: its colour and words, like the
                          // chat bubble shows it.
                          ? Container(
                              color: Color(widget.post.bgColor),
                              alignment: Alignment.center,
                              padding: const EdgeInsets.all(3),
                              child: Text(
                                widget.post.text,
                                textAlign: TextAlign.center,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: storyFont(widget.post.font).copyWith(
                                  color: Colors.white,
                                  fontSize: 7,
                                  height: 1.1,
                                ),
                              ),
                            )
                          : cover.isEmpty
                          ? ColoredBox(
                              color: AppColors.surfaceTint,
                              child: Icon(
                                widget.post.isVideo
                                    ? Icons.videocam_rounded
                                    : Icons.image_rounded,
                                color: AppColors.textSecondary,
                              ),
                            )
                          : SecureNetworkImage(
                              imageUrl: cover,
                              story: true,
                              cacheManager: StoryCacheManager.instance,
                              fit: BoxFit.cover,
                            ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${'Reply to'.tr} ${widget.author.name}',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        Text(
                          'Only they will see your reply, in your chat.'.tr,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // Quick reactions: one tap sends.
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (final e in _reactions)
                    InkResponse(
                      onTap: _sending ? null : () => _react(e),
                      radius: 24,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Text(e, style: const TextStyle(fontSize: 28)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _text,
                      autofocus: true,
                      minLines: 1,
                      maxLines: 4,
                      maxLength: 1000,
                      textCapitalization: TextCapitalization.sentences,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        hintText: 'Write a reply...'.tr,
                        counterText: '',
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton.filled(
                    onPressed: _text.text.trim().isEmpty || _sending
                        ? null
                        : _send,
                    icon: _sending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.send_rounded),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
