import 'package:amigos/config/cache_config.dart';
import 'package:amigos/screens/call/video_player_screen.dart';
import 'package:amigos/widgets/chat/image_preview_dialog.dart';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/post_model.dart';
import '../../models/user_model.dart';
import 'post_video_player.dart';

class PostCard extends StatelessWidget {
  final PostModel post;
  final UserModel author;
  final String currentUid;
  final VoidCallback onLikeTap;
  final VoidCallback onCommentTap;
  final VoidCallback onLikeCountTap;
  final VoidCallback? onDeleteTap;

  const PostCard({
    super.key,
    required this.post,
    required this.author,
    required this.currentUid,
    required this.onLikeTap,
    required this.onCommentTap,
    required this.onLikeCountTap,
    this.onDeleteTap,
  });

  @override
  Widget build(BuildContext context) {
    final isLiked = post.isLikedBy(currentUid);
    final isOwner = post.userId == currentUid;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 0, vertical: 4),
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(0)),
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header: avatar, name, time, menu ────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 4, 8),
            child: Row(
              children: [
                // Avatar — tappable to go to profile
                GestureDetector(
                  onTap: () => isOwner
                      ? null
                      : Navigator.pushNamed(
                          context,
                          AppRoutes.otherUserProfile,
                          arguments: author.uid,
                        ),
                  child: CircleAvatar(
                    radius: 20,
                    backgroundColor: AppColors.primary.withValues(alpha: 0.15),
                    backgroundImage: author.profilePic.isNotEmpty
                        ? CachedNetworkImageProvider(author.profilePic)
                        : null,
                    child: author.profilePic.isEmpty
                        ? Text(
                            author.name.isNotEmpty
                                ? author.name[0].toUpperCase()
                                : '?',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              color: AppColors.primary,
                            ),
                          )
                        : null,
                  ),
                ),

                const SizedBox(width: 10),

                // Name + timestamp
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        author.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      Text(
                        _formatTime(post.createdAt),
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),

                // Delete option for post owner
                if (isOwner && onDeleteTap != null)
                  PopupMenuButton<String>(
                    icon: const Icon(
                      Icons.more_vert,
                      color: AppColors.textSecondary,
                    ),
                    onSelected: (value) {
                      if (value == 'delete') onDeleteTap!();
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'delete',
                        child: Row(
                          children: [
                            Icon(Icons.delete_outline, color: AppColors.error),
                            SizedBox(width: 8),
                            Text(
                              'Delete Post',
                              style: TextStyle(color: AppColors.error),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),

          // ── Post Image ───────────────────────────────────────────────────
          AspectRatio(
            aspectRatio: 1,
            child: post.isVideo
                ? PostVideoPlayer(
                    key: ValueKey(post.imageUrl),
                    videoUrl: post.imageUrl,
                    thumbnailUrl: post.thumbnailUrl,
                    postId: post.id,
                    autoplay: true,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            VideoPlayerScreen(videoUrl: post.imageUrl),
                      ),
                    ),
                  )
                : GestureDetector(
                    onTap: () => Navigator.of(context).push(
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
                    child: Hero(
                      tag: 'post_img_${post.id}',
                      child: CachedNetworkImage(
                        imageUrl: post.imageUrl,
                        cacheManager: AmigosImageCacheManager.instance,
                        fit: BoxFit.cover,
                        width: double.infinity,
                        height: double.infinity,
                        placeholder: (_, _) => Container(
                          color: AppColors.divider.withValues(alpha: 0.4),
                          child: const Center(
                            child: CircularProgressIndicator(),
                          ),
                        ),
                        errorWidget: (_, _, _) => Container(
                          color: AppColors.divider.withValues(alpha: 0.4),
                          child: const Icon(Icons.broken_image, size: 48),
                        ),
                      ),
                    ),
                  ),
          ),

          // ── Action Row: like, comment ────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
            child: Row(
              children: [
                // Like button
                IconButton(
                  onPressed: onLikeTap,
                  icon: Icon(
                    isLiked ? Icons.favorite : Icons.favorite_border,
                    color: isLiked ? Colors.red : AppColors.textSecondary,
                    size: 26,
                  ),
                ),

                // Like count — tappable
                GestureDetector(
                  onTap: post.likes.isNotEmpty ? onLikeCountTap : null,
                  child: Text(
                    '${post.likes.length}',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                      color: post.likes.isNotEmpty
                          ? AppColors.textPrimary
                          : AppColors.textSecondary,
                    ),
                  ),
                ),

                const SizedBox(width: 4),

                // Comment button
                IconButton(
                  onPressed: onCommentTap,
                  icon: const Icon(
                    Icons.chat_bubble_outline,
                    color: AppColors.textSecondary,
                    size: 24,
                  ),
                ),

                // Comment count
                Text(
                  '${post.commentCount}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),

          // ── Description ──────────────────────────────────────────────────
          if (post.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: RichText(
                text: TextSpan(
                  children: [
                    TextSpan(
                      text: '${author.name} ',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    TextSpan(
                      text: post.description,
                      style: const TextStyle(
                        fontSize: 14,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            const SizedBox(height: 8),

          const Divider(height: 1),
        ],
      ),
    );
  }

  String _formatTime(DateTime dateTime) {
    final now = DateTime.now();
    final diff = now.difference(dateTime);

    if (diff.inSeconds < 60) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return DateFormat('MMM d, yyyy').format(dateTime);
  }
}
