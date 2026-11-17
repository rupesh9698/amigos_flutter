import '../../widgets/post/highlights_row.dart';
import '../post/story_viewer_screen.dart';
import '../../services/story_service.dart';
import 'package:amigos/l10n/l10n.dart';
import '../../widgets/common/animations.dart';
import '../friend/friends_list_screen.dart';
import '../../services/app_settings.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/post_model.dart';
import '../../models/user_model.dart';
import '../../models/friend_request_model.dart';
import '../../services/firestore_service.dart';
import '../../widgets/chat/image_preview_dialog.dart';
import '../../widgets/common/user_list_tile.dart';
import '../../widgets/post/story_card.dart';

class OtherUserProfileScreen extends StatefulWidget {
  const OtherUserProfileScreen({super.key});

  @override
  State<OtherUserProfileScreen> createState() => _OtherUserProfileScreenState();
}

class _OtherUserProfileScreenState extends State<OtherUserProfileScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;
  bool _isActionLoading = false;

  Future<void> _handleFriendAction({
    required UserModel otherUser,
    required FriendStatus status,
  }) async {
    setState(() => _isActionLoading = true);
    try {
      switch (status) {
        case FriendStatus.none:
          await _firestoreService.sendFriendRequest(
            senderId: _currentUid,
            receiverId: otherUser.uid,
          );
          _showSnack('Friend request sent to ${otherUser.name}');
          break;

        case FriendStatus.requestSent:
          final confirm = await _showConfirm(
            title: 'Cancel Request'.tr,
            content: 'Cancel your friend request to ${otherUser.name}?',
            confirmText: 'Cancel'.tr,
          );
          if (confirm == true) {
            await _firestoreService.cancelFriendRequest(
              senderId: _currentUid,
              receiverId: otherUser.uid,
            );
          }
          break;

        case FriendStatus.requestReceived:
          await _firestoreService.acceptFriendRequest(
            senderId: otherUser.uid,
            receiverId: _currentUid,
          );
          _showSnack('You are now friends with ${otherUser.name}!');
          break;

        case FriendStatus.friend:
          final confirm = await _showConfirm(
            title: 'Unfriend'.tr,
            content:
                'Remove ${otherUser.name} from your friends? Their stories will no longer appear in your feed.',
            confirmText: 'Unfriend'.tr,
          );
          if (confirm == true) {
            await _firestoreService.unfriend(
              userA: _currentUid,
              userB: otherUser.uid,
            );
            _showSnack('${otherUser.name} removed from friends.');
          }
          break;
      }
    } finally {
      if (mounted) setState(() => _isActionLoading = false);
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(12),
      ),
    );
  }

  Future<bool?> _showConfirm({
    required String title,
    required String content,
    required String confirmText,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              confirmText,
              style: const TextStyle(color: AppColors.error),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleBlock(UserModel user) async {
    final settings = AppSettings.instance;
    final blocked = settings.blocked.contains(user.uid);
    if (!blocked) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Block ${user.name}?'),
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
      if (ok != true) return;
    }
    await settings.setBlocked(user.uid, !blocked);
    if (mounted) {
      setState(() {});
      showAppSnack(context, blocked ? 'Unblocked'.tr : 'Blocked'.tr);
    }
  }

  Future<void> _toggleHideOnline(UserModel user) async {
    final hide = !AppSettings.instance.hideOnlineFrom.contains(user.uid);
    await AppSettings.instance.setHideOnlineFrom(user.uid, hide);
    if (!mounted) return;
    setState(() {});
    showAppSnack(
      context,
      hide
          ? '${user.name} ${"won't see when you are online".tr}'
          : '${user.name} ${'can see when you are online again'.tr}',
    );
  }

  Future<void> _report(UserModel user) async {
    final reasons = [
      'Spam',
      'Harassment or bullying'.tr,
      'Fake account'.tr,
      'Inappropriate content'.tr,
      'Something else'.tr,
    ];
    final reason = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                'Report ${user.name}',
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
                ),
              ),
              subtitle: Text('Why are you reporting this account?'.tr),
            ),
            for (final r in reasons)
              ListTile(title: Text(r), onTap: () => Navigator.pop(ctx, r)),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (reason == null) return;
    try {
      await _firestoreService.reportUser(
        reporterId: _currentUid,
        reportedId: user.uid,
        reason: reason,
      );
      if (mounted) {
        showAppSnack(context, 'Thanks, we will review it'.tr, success: true);
      }
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Could not send the report'.tr, error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final otherUid = ModalRoute.of(context)?.settings.arguments as String?;

    final selfUid = FirebaseAuth.instance.currentUser?.uid;

    if (otherUid == selfUid) {
      // Redirect to own profile — just pop back
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Navigator.pop(context);
      });
      return Scaffold(
        appBar: AppBar(title: Text('Profile'.tr)),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (otherUid == null) {
      return Scaffold(
        appBar: AppBar(title: Text('Profile'.tr)),
        body: Center(child: Text('User not found.'.tr)),
      );
    }

    return StreamBuilder<UserModel?>(
      stream: _firestoreService.streamUser(otherUid),
      builder: (context, userSnap) {
        final user = userSnap.data;

        if (user == null) {
          return Scaffold(
            appBar: AppBar(title: Text('Profile'.tr)),
            body: const Center(child: CircularProgressIndicator()),
          );
        }

        return Scaffold(
          appBar: AppBar(
            title: Text(user.name),
            actions: [
              PopupMenuButton<String>(
                onSelected: (value) => switch (value) {
                  'block' => _toggleBlock(user),
                  'online' => _toggleHideOnline(user),
                  _ => _report(user),
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'online',
                    child: Text(
                      AppSettings.instance.hideOnlineFrom.contains(user.uid)
                          ? 'Show my online status'.tr
                          : 'Hide my online status'.tr,
                    ),
                  ),
                  PopupMenuItem(
                    value: 'block',
                    child: Text(
                      AppSettings.instance.blocked.contains(user.uid)
                          ? 'Unblock'.tr
                          : 'Block'.tr,
                    ),
                  ),
                  PopupMenuItem(value: 'report', child: Text('Report'.tr)),
                ],
              ),
            ],
          ),
          backgroundColor: AppColors.background,
          body: StreamBuilder<List<String>>(
            stream: _firestoreService.streamFriendIds(_currentUid),
            builder: (context, friendSnap) {
              final friendIds = friendSnap.data ?? [];
              final isFriend = friendIds.contains(otherUid);

              return StreamBuilder<int>(
                stream: isFriend
                    ? _firestoreService.streamFriendsCount(otherUid)
                    : Stream.value(0),
                builder: (context, friendsCountSnap) {
                  final otherFriendsCount = friendsCountSnap.data ?? 0;
                  return StreamBuilder<List<PostModel>>(
                    stream: isFriend
                        ? StoryService.instance.ofUser(otherUid)
                        : Stream.value([]),
                    builder: (context, postsSnap) {
                      final posts = postsSnap.data ?? [];

                      return StreamBuilder<FriendRequestModel?>(
                        stream: _firestoreService.streamRequestBetween(
                          userA: _currentUid,
                          userB: otherUid,
                        ),
                        builder: (context, requestSnap) {
                          // Resolve friend status
                          FriendStatus status = FriendStatus.none;
                          if (isFriend) {
                            status = FriendStatus.friend;
                          } else if (requestSnap.data != null) {
                            final req = requestSnap.data!;
                            if (req.senderId == _currentUid) {
                              status = FriendStatus.requestSent;
                            } else {
                              status = FriendStatus.requestReceived;
                            }
                          }

                          return CustomScrollView(
                            slivers: [
                              // ── Profile Header ───────────────────────────
                              SliverToBoxAdapter(
                                child: _OtherUserHeader(
                                  user: user,
                                  isFriend: isFriend,
                                  friendStatus: status,
                                  postCount: posts.length,
                                  friendsCount: otherFriendsCount,
                                  isActionLoading: _isActionLoading,
                                  onFriendAction: () => _handleFriendAction(
                                    otherUser: user,
                                    status: status,
                                  ),
                                  onMessageTap: isFriend
                                      ? () => Navigator.pushNamed(
                                          context,
                                          AppRoutes.chat,
                                          arguments: user.uid,
                                        )
                                      : null,
                                ),
                              ),

                              // ── Posts or locked state ─────────────────────
                              if (!isFriend)
                                SliverFillRemaining(
                                  hasScrollBody: false,
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        Icons.lock_outline,
                                        size: 56,
                                        color: AppColors.textSecondary
                                            .withValues(alpha: 0.5),
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        'Add as friend to see stories'.tr,
                                        style: TextStyle(
                                          fontSize: 15,
                                          color: AppColors.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else if (posts.isEmpty)
                                SliverFillRemaining(
                                  hasScrollBody: false,
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        Icons.photo_library_outlined,
                                        size: 56,
                                        color: AppColors.textSecondary
                                            .withValues(alpha: 0.4),
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        '${user.name} has no stories yet.',
                                        style: TextStyle(
                                          color: AppColors.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else ...[
                                SliverToBoxAdapter(
                                  child: HighlightsRow(uid: otherUid),
                                ),
                                SliverToBoxAdapter(
                                  child: Padding(
                                    padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
                                    child: Text(
                                      'Stories'.tr,
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                        color: AppColors.textPrimary,
                                      ),
                                    ),
                                  ),
                                ),
                                SliverList(
                                  delegate: SliverChildBuilderDelegate((
                                    context,
                                    index,
                                  ) {
                                    final post = posts[index];
                                    return StoryCard(
                                      key: ValueKey(post.id),
                                      post: post,
                                      author: user,
                                      currentUid: _currentUid,
                                      onOpen: () =>
                                          StoryViewerScreen.open(context, [
                                            StoryGroup(
                                              otherUid,
                                              posts.reversed.toList(),
                                            ),
                                          ], story: posts.length - 1 - index),
                                    );
                                  }, childCount: posts.length),
                                ),
                              ],
                            ],
                          );
                        },
                      );
                    },
                  );
                },
              );
            },
          ),
        );
      },
    );
  }
}

// ── Other User Header Widget ──────────────────────────────────────────────────
class _OtherUserHeader extends StatelessWidget {
  final UserModel user;
  final bool isFriend;
  final FriendStatus friendStatus;
  final int postCount;
  final int friendsCount;
  final bool isActionLoading;
  final VoidCallback onFriendAction;
  final VoidCallback? onMessageTap;

  const _OtherUserHeader({
    required this.user,
    required this.isFriend,
    required this.friendStatus,
    required this.postCount,
    required this.friendsCount,
    required this.isActionLoading,
    required this.onFriendAction,
    this.onMessageTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.surface,
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          // ── Avatar with online dot ───────────────────────────────────────
          Stack(
            alignment: Alignment.bottomRight,
            children: [
              // ── Avatar ───────────────────────────────────────────────────────
              GestureDetector(
                onTap: user.profilePic.isNotEmpty
                    ? () => Navigator.of(context).push(
                        PageRouteBuilder(
                          opaque: true,
                          barrierColor: Colors.black,
                          pageBuilder: (_, _, _) => ImagePreviewDialog(
                            imageUrl: user.profilePic,
                            isGif: false,
                            protected: true,
                          ),
                          transitionsBuilder: (_, animation, _, child) =>
                              FadeTransition(opacity: animation, child: child),
                        ),
                      )
                    : null,
                child: CircleAvatar(
                  radius: 48,
                  backgroundColor: AppColors.primary.withValues(alpha: 0.15),
                  backgroundImage: user.profilePic.isNotEmpty
                      ? CachedNetworkImageProvider(user.profilePic)
                      : null,
                  child: user.profilePic.isEmpty
                      ? Text(
                          user.name.isNotEmpty
                              ? user.name[0].toUpperCase()
                              : '?',
                          style: const TextStyle(
                            fontSize: 36,
                            fontWeight: FontWeight.bold,
                            color: AppColors.primary,
                          ),
                        )
                      : null,
                ),
              ),
              Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  color: user.online ? AppColors.online : AppColors.offline,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2.5),
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),

          // ── Name ──────────────────────────────────────────────────────────
          Text(
            user.name,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: AppColors.textPrimary,
            ),
          ),

          const SizedBox(height: 4),

          Text(
            user.online ? 'Online'.tr : 'Offline'.tr,
            style: TextStyle(
              fontSize: 13,
              color: user.online ? AppColors.online : AppColors.textSecondary,
              fontWeight: FontWeight.w500,
            ),
          ),

          const SizedBox(height: 4),

          Text(
            user.handle,
            style: TextStyle(fontSize: 14, color: AppColors.textSecondary),
          ),

          const SizedBox(height: 12),

          // ── Post Count (only visible to friends) ─────────────────────────
          if (isFriend)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _buildStatBadge(postCount, 'Stories'.tr),
                const SizedBox(width: 16),
                // A friend's friends are visible; a stranger's are not.
                GestureDetector(
                  onTap: !isFriend
                      ? null
                      : () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => FriendsListScreen(
                              userId: user.uid,
                              title: "${user.name}'s friends",
                            ),
                          ),
                        ),
                  child: _buildStatBadge(friendsCount, 'Friends'.tr),
                ),
              ],
            ),

          const SizedBox(height: 16),

          // ── Action Buttons ────────────────────────────────────────────────
          Row(
            children: [
              // Friend action button
              Expanded(child: _buildFriendButton()),

              // Message button — only if friends
              if (isFriend) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: onMessageTap,
                    icon: const Icon(Icons.chat_bubble_outline, size: 18),
                    label: Text('Message'.tr),
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatBadge(int count, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        children: [
          Text(
            '$count',
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: AppColors.primary,
            ),
          ),
          Text(
            label,
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildFriendButton() {
    if (isActionLoading) {
      return OutlinedButton(
        onPressed: null,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        child: const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }

    switch (friendStatus) {
      case FriendStatus.friend:
        return OutlinedButton.icon(
          onPressed: onFriendAction,
          icon: const Icon(Icons.person_remove_outlined, size: 18),
          label: Text('Unfriend'.tr),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 48),
            foregroundColor: AppColors.error,
            side: const BorderSide(color: AppColors.error),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        );

      case FriendStatus.requestSent:
        return OutlinedButton.icon(
          onPressed: onFriendAction,
          icon: const Icon(Icons.schedule, size: 18),
          label: Text('Requested'.tr),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 48),
            foregroundColor: AppColors.textSecondary,
            side: BorderSide(color: AppColors.divider),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        );

      case FriendStatus.requestReceived:
        return ElevatedButton.icon(
          onPressed: onFriendAction,
          icon: const Icon(Icons.person_add, size: 18),
          label: Text('Accept Request'.tr),
          style: ElevatedButton.styleFrom(
            minimumSize: const Size(0, 48),
            backgroundColor: AppColors.online,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        );

      case FriendStatus.none:
        return ElevatedButton.icon(
          onPressed: onFriendAction,
          icon: const Icon(Icons.person_add_outlined, size: 18),
          label: Text('Add Friend'.tr),
          style: ElevatedButton.styleFrom(
            minimumSize: const Size(0, 48),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        );
    }
  }
}
