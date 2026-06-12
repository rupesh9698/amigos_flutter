import 'package:amigos/config/cache_config.dart';
import 'package:amigos/widgets/chat/image_preview_dialog.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/comment_model.dart';
import '../../models/post_model.dart';
import '../../models/user_model.dart';
import '../../services/firestore_service.dart';
import 'package:amigos/widgets/post/post_video_player.dart';
import 'package:amigos/screens/call/video_player_screen.dart';

class PostDetailsScreen extends StatefulWidget {
  const PostDetailsScreen({super.key});

  @override
  State<PostDetailsScreen> createState() => _PostDetailsScreenState();
}

class _PostDetailsScreenState extends State<PostDetailsScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;
  final TextEditingController _commentController = TextEditingController();
  final TextEditingController _replyController = TextEditingController();

  String? _replyingToCommentId;
  String? _replyingToUserName;
  bool _isSending = false;

  // Cache user data to avoid repeated fetches
  final Map<String, UserModel> _userCache = {};

  Future<UserModel?> _getUser(String uid) async {
    if (_userCache.containsKey(uid)) return _userCache[uid];
    final user = await _firestoreService.getUser(uid);
    if (user != null) _userCache[uid] = user;
    return user;
  }

  Future<void> _submitComment(String postId) async {
    final text = _commentController.text.trim();
    if (text.isEmpty) return;
    setState(() => _isSending = true);
    try {
      await _firestoreService.addComment(
        postId: postId,
        userId: _currentUid,
        text: text,
      );
      _commentController.clear();
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Future<void> _submitReply(String postId) async {
    if (_replyingToCommentId == null) return;
    final text = _replyController.text.trim();
    if (text.isEmpty) return;
    setState(() => _isSending = true);
    try {
      await _firestoreService.addReply(
        postId: postId,
        commentId: _replyingToCommentId!,
        userId: _currentUid,
        text: text,
      );
      _replyController.clear();
      setState(() {
        _replyingToCommentId = null;
        _replyingToUserName = null;
      });
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  @override
  void dispose() {
    _commentController.dispose();
    _replyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final postId = ModalRoute.of(context)?.settings.arguments as String?;

    if (postId == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Comments')),
        body: const Center(child: Text('Post not found.')),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: const Text('Comments')),
      body: Column(
        children: [
          // ── Post + Comments list ───────────────────────────────────────
          Expanded(
            child: StreamBuilder<List<CommentModel>>(
              stream: _firestoreService.streamComments(postId),
              builder: (context, commentsSnap) {
                final comments = commentsSnap.data ?? [];
                return ListView.builder(
                  padding: const EdgeInsets.only(bottom: 8),
                  itemCount: comments.length + 1,
                  itemBuilder: (context, index) {
                    // First item is the post image + likes header
                    if (index == 0) {
                      return _PostHeader(
                        postId: postId,
                        currentUid: _currentUid,
                        firestoreService: _firestoreService,
                        getUser: _getUser,
                      );
                    }
                    final comment = comments[index - 1];
                    return _CommentTile(
                      comment: comment,
                      postId: postId,
                      currentUid: _currentUid,
                      firestoreService: _firestoreService,
                      getUser: _getUser,
                      onReplyTap: (commentId, userName) {
                        setState(() {
                          _replyingToCommentId = commentId;
                          _replyingToUserName = userName;
                        });
                        FocusScope.of(context).requestFocus(FocusNode());
                      },
                      onDeleteTap: (commentId) async {
                        await _firestoreService.deleteComment(
                          postId: postId,
                          commentId: commentId,
                        );
                      },
                    );
                  },
                );
              },
            ),
          ),

          // ── Reply indicator ───────────────────────────────────────────
          if (_replyingToCommentId != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              color: AppColors.primary.withValues(alpha: 0.08),
              child: Row(
                children: [
                  const Icon(Icons.reply, size: 16, color: AppColors.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Replying to $_replyingToUserName',
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                  GestureDetector(
                    onTap: () => setState(() {
                      _replyingToCommentId = null;
                      _replyingToUserName = null;
                    }),
                    child: const Icon(
                      Icons.close,
                      size: 18,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),

          // ── Comment input ─────────────────────────────────────────────
          Container(
            padding: EdgeInsets.only(
              left: 12,
              right: 8,
              top: 8,
              bottom: MediaQuery.of(context).padding.bottom + 8,
            ),
            decoration: BoxDecoration(
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.06),
                  blurRadius: 8,
                  offset: const Offset(0, -2),
                ),
              ],
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _replyingToCommentId != null
                        ? _replyController
                        : _commentController,
                    maxLines: null,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      hintText: _replyingToCommentId != null
                          ? 'Write a reply...'
                          : 'Add a comment...',
                      hintStyle: const TextStyle(
                        color: AppColors.textSecondary,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: const BorderSide(color: AppColors.divider),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: const BorderSide(color: AppColors.divider),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: const BorderSide(
                          color: AppColors.primary,
                          width: 2,
                        ),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      filled: true,
                      fillColor: AppColors.background,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _isSending
                    ? const Padding(
                        padding: EdgeInsets.all(10),
                        child: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : Material(
                        color: AppColors.primary,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => _replyingToCommentId != null
                              ? _submitReply(postId)
                              : _submitComment(postId),
                          child: const Padding(
                            padding: EdgeInsets.all(10),
                            child: Icon(
                              Icons.send_rounded,
                              color: Colors.white,
                              size: 20,
                            ),
                          ),
                        ),
                      ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── Post Header (image + likes) ───────────────────────────────────────────────
class _PostHeader extends StatelessWidget {
  final String postId;
  final String currentUid;
  final FirestoreService firestoreService;
  final Future<UserModel?> Function(String uid) getUser;

  const _PostHeader({
    required this.postId,
    required this.currentUid,
    required this.firestoreService,
    required this.getUser,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<PostModel?>(
      stream: firestoreService.streamPost(postId),
      builder: (context, snap) {
        final post = snap.data;

        if (post == null) {
          return const SizedBox(
            height: 300,
            child: Center(child: CircularProgressIndicator()),
          );
        }

        final isLiked = post.isLikedBy(currentUid);

        return Column(
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: post.isVideo
                  ? PostVideoPlayer(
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
                        tag: 'post_detail_img_${post.id}',
                        child: CachedNetworkImage(
                          imageUrl: post.imageUrl,
                          cacheManager: AmigosImageCacheManager.instance,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
            ),

            // Like row
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => firestoreService.toggleLike(
                      postId: post.id,
                      userId: currentUid,
                      isLiked: isLiked,
                    ),
                    icon: Icon(
                      isLiked ? Icons.favorite : Icons.favorite_border,
                      color: isLiked ? Colors.red : AppColors.textSecondary,
                    ),
                  ),
                  GestureDetector(
                    onTap: post.likes.isNotEmpty
                        ? () => Navigator.pushNamed(
                            context,
                            AppRoutes.postLikedBy,
                            arguments: post.id,
                          )
                        : null,
                    child: Text(
                      '${post.likes.length} likes',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Description
            if (post.description.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: FutureBuilder<UserModel?>(
                  future: getUser(post.userId),
                  builder: (_, userSnap) {
                    return RichText(
                      text: TextSpan(
                        children: [
                          TextSpan(
                            text: '${userSnap.data?.name ?? ''} ',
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
                    );
                  },
                ),
              ),

            const Divider(height: 1),

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${post.commentCount} Comments',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

// ── Comment Tile ──────────────────────────────────────────────────────────────
class _CommentTile extends StatefulWidget {
  final CommentModel comment;
  final String postId;
  final String currentUid;
  final FirestoreService firestoreService;
  final Future<UserModel?> Function(String uid) getUser;
  final Function(String commentId, String userName) onReplyTap;
  final Function(String commentId) onDeleteTap;

  const _CommentTile({
    required this.comment,
    required this.postId,
    required this.currentUid,
    required this.firestoreService,
    required this.getUser,
    required this.onReplyTap,
    required this.onDeleteTap,
  });

  @override
  State<_CommentTile> createState() => _CommentTileState();
}

class _CommentTileState extends State<_CommentTile> {
  bool _showReplies = false;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<UserModel?>(
      future: widget.getUser(widget.comment.userId),
      builder: (context, userSnap) {
        final user = userSnap.data;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Comment row ────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Avatar
                  GestureDetector(
                    onTap: widget.comment.userId != widget.currentUid
                        ? () => Navigator.pushNamed(
                            context,
                            AppRoutes.otherUserProfile,
                            arguments: widget.comment.userId,
                          )
                        : null,
                    child: CircleAvatar(
                      radius: 18,
                      backgroundColor: AppColors.primary.withValues(
                        alpha: 0.15,
                      ),
                      backgroundImage: (user?.profilePic.isNotEmpty ?? false)
                          ? CachedNetworkImageProvider(user!.profilePic)
                          : null,
                      child: (user?.profilePic.isEmpty ?? true)
                          ? Text(
                              user?.name.isNotEmpty == true
                                  ? user!.name[0].toUpperCase()
                                  : '?',
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: AppColors.primary,
                              ),
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(width: 10),

                  // Comment body
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                user?.name ?? 'Loading...',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                widget.comment.text,
                                style: const TextStyle(
                                  fontSize: 14,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),

                        // Time + reply + delete
                        Padding(
                          padding: const EdgeInsets.only(top: 4, left: 4),
                          child: Row(
                            children: [
                              Text(
                                _formatTime(widget.comment.createdAt),
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                              const SizedBox(width: 12),
                              GestureDetector(
                                onTap: () => widget.onReplyTap(
                                  widget.comment.id,
                                  user?.name ?? 'User',
                                ),
                                child: const Text(
                                  'Reply',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ),
                              if (widget.comment.userId ==
                                  widget.currentUid) ...[
                                const SizedBox(width: 12),
                                GestureDetector(
                                  onTap: () =>
                                      widget.onDeleteTap(widget.comment.id),
                                  child: const Text(
                                    'Delete',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.error,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),

                        // Show/hide replies
                        if (widget.comment.replyCount > 0)
                          GestureDetector(
                            onTap: () =>
                                setState(() => _showReplies = !_showReplies),
                            child: Padding(
                              padding: const EdgeInsets.only(top: 4, left: 4),
                              child: Text(
                                _showReplies
                                    ? 'Hide replies'
                                    : 'View ${widget.comment.replyCount} ${widget.comment.replyCount == 1 ? 'reply' : 'replies'}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.primary,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // ── Replies ────────────────────────────────────────────────
            if (_showReplies)
              StreamBuilder<List<CommentModel>>(
                stream: widget.firestoreService.streamReplies(
                  postId: widget.postId,
                  commentId: widget.comment.id,
                ),
                builder: (context, repliesSnap) {
                  final replies = repliesSnap.data ?? [];
                  return Column(
                    children: replies.map((reply) {
                      return FutureBuilder<UserModel?>(
                        future: widget.getUser(reply.userId),
                        builder: (context, rUserSnap) {
                          final rUser = rUserSnap.data;
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(52, 4, 16, 4),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                CircleAvatar(
                                  radius: 14,
                                  backgroundColor: AppColors.primary.withValues(
                                    alpha: 0.15,
                                  ),
                                  backgroundImage:
                                      (rUser?.profilePic.isNotEmpty ?? false)
                                      ? CachedNetworkImageProvider(
                                          rUser!.profilePic,
                                        )
                                      : null,
                                  child: (rUser?.profilePic.isEmpty ?? true)
                                      ? Text(
                                          rUser?.name.isNotEmpty == true
                                              ? rUser!.name[0].toUpperCase()
                                              : '?',
                                          style: const TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                            color: AppColors.primary,
                                          ),
                                        )
                                      : null,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 7,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          rUser?.name ?? '...',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 12,
                                          ),
                                        ),
                                        Text(
                                          reply.text,
                                          style: const TextStyle(fontSize: 13),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      );
                    }).toList(),
                  );
                },
              ),
          ],
        );
      },
    );
  }

  String _formatTime(DateTime dateTime) {
    final now = DateTime.now();
    final diff = now.difference(dateTime);
    if (diff.inSeconds < 60) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    if (diff.inDays < 7) return '${diff.inDays}d';
    return DateFormat('MMM d').format(dateTime);
  }
}
