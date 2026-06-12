import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../../config/app_colors.dart';
import '../../../config/app_routes.dart';
import '../../../models/post_model.dart';
import '../../../models/user_model.dart';
import '../../../providers/auth_provider.dart' as ap;
import '../../../services/firestore_service.dart';
import '../../../widgets/chat/image_preview_dialog.dart';
import '../../../widgets/post/post_card.dart';
import '../../profile/edit_profile_screen.dart';

class ProfileFragment extends StatelessWidget {
  const ProfileFragment({super.key});

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser!.uid;
    final firestoreService = FirestoreService();

    return StreamBuilder<UserModel?>(
      stream: firestoreService.streamUser(uid),
      builder: (context, userSnap) {
        final user = userSnap.data;

        if (user == null) {
          return const Center(child: CircularProgressIndicator());
        }

        return Scaffold(
          backgroundColor: AppColors.background,
          floatingActionButton: FloatingActionButton(
            onPressed: () => Navigator.pushNamed(context, AppRoutes.addPost),
            backgroundColor: AppColors.primary,
            child: const Icon(Icons.add, color: Colors.white),
          ),
          body: StreamBuilder<int>(
            stream: firestoreService.streamFriendsCount(uid),
            builder: (context, friendsSnap) {
              final friendsCount = friendsSnap.data ?? 0;
              return StreamBuilder<List<PostModel>>(
                stream: firestoreService.streamUserPosts(uid),
                builder: (context, postsSnap) {
                  final posts = postsSnap.data ?? [];

                  return RefreshIndicator(
                    color: AppColors.primary,
                    onRefresh: () async =>
                        await Future.delayed(const Duration(milliseconds: 500)),
                    child: CustomScrollView(
                      slivers: [
                        // ── Profile Header ───────────────────────────────────
                        SliverToBoxAdapter(
                          child: _ProfileHeader(
                            user: user,
                            postCount: posts.length,
                            friendsCount: friendsCount,
                          ),
                        ),

                        // ── Posts label ──────────────────────────────────────
                        if (posts.isNotEmpty)
                          const SliverToBoxAdapter(
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
                              child: Text(
                                'Posts',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ),
                          ),

                        // ── Posts List ───────────────────────────────────────
                        if (posts.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.photo_library_outlined,
                                  size: 64,
                                  color: AppColors.textSecondary.withValues(
                                    alpha: 0.4,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                const Text(
                                  'No posts yet',
                                  style: TextStyle(
                                    fontSize: 16,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                ElevatedButton.icon(
                                  onPressed: () => Navigator.pushNamed(
                                    context,
                                    AppRoutes.addPost,
                                  ),
                                  icon: const Icon(Icons.add),
                                  label: const Text('Create Post'),
                                  style: ElevatedButton.styleFrom(
                                    minimumSize: const Size(160, 44),
                                  ),
                                ),
                              ],
                            ),
                          )
                        else
                          SliverList(
                            delegate: SliverChildBuilderDelegate((
                              context,
                              index,
                            ) {
                              final post = posts[index];
                              return PostCard(
                                post: post,
                                author: user,
                                currentUid: uid,
                                onLikeTap: () => firestoreService.toggleLike(
                                  postId: post.id,
                                  userId: uid,
                                  isLiked: post.isLikedBy(uid),
                                ),
                                onCommentTap: () => Navigator.pushNamed(
                                  context,
                                  AppRoutes.postDetails,
                                  arguments: post.id,
                                ),
                                onLikeCountTap: () => Navigator.pushNamed(
                                  context,
                                  AppRoutes.postLikedBy,
                                  arguments: post.id,
                                ),
                                onDeleteTap: () => _deletePost(
                                  context,
                                  firestoreService,
                                  post,
                                ),
                              );
                            }, childCount: posts.length),
                          ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        );
      },
    );
  }

  Future<void> _deletePost(
    BuildContext context,
    FirestoreService firestoreService,
    PostModel post,
  ) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Post'),
        content: const Text(
          'This post will be permanently deleted. Are you sure?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Delete',
              style: TextStyle(color: AppColors.error),
            ),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await firestoreService.deletePost(post.id);
    }
  }
}

// ── Profile Header Widget ─────────────────────────────────────────────────────
class _ProfileHeader extends StatelessWidget {
  final UserModel user;
  final int postCount;
  final int friendsCount;

  const _ProfileHeader({
    required this.user,
    required this.postCount,
    required this.friendsCount,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(20),
      child: Column(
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
                user.name.isNotEmpty ? user.name[0].toUpperCase() : '?',
                style: const TextStyle(
                  fontSize: 36,
                  fontWeight: FontWeight.bold,
                  color: AppColors.primary,
                ),
              )
                  : null,
            ),
          ),

          const SizedBox(height: 12),

          // ── Name ─────────────────────────────────────────────────────────
          Text(
            user.name,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: AppColors.textPrimary,
            ),
          ),

          const SizedBox(height: 4),

          // ── Email ─────────────────────────────────────────────────────────
          Text(
            user.email,
            style: const TextStyle(
              fontSize: 14,
              color: AppColors.textSecondary,
            ),
          ),

          // ── Phone ─────────────────────────────────────────────────────────
          if (user.phone.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              user.phone,
              style: const TextStyle(
                fontSize: 14,
                color: AppColors.textSecondary,
              ),
            ),
          ],

          const SizedBox(height: 12),

          // ── Post Count ───────────────────────────────────────────────────
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _buildStatBadge(postCount, 'Posts'),
              const SizedBox(width: 16),
              _buildStatBadge(friendsCount, 'Friends'),
            ],
          ),

          const SizedBox(height: 16),

          // ── Action Buttons ────────────────────────────────────────────────
          Row(
            children: [
              // Edit Profile
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => EditProfileScreen(user: user),
                    ),
                  ),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Edit Profile'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.primary,
                    side: const BorderSide(color: AppColors.primary),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 10),

              // Log Out
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _handleLogout(context),
                  icon: const Icon(Icons.logout, size: 18),
                  label: const Text('Log Out'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.error,
                    side: const BorderSide(color: AppColors.error),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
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
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _handleLogout(BuildContext context) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Log Out'),
        content: const Text('Are you sure you want to log out?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Log Out',
              style: TextStyle(color: AppColors.error),
            ),
          ),
        ],
      ),
    );

    if (confirm == true && context.mounted) {
      await context.read<ap.AuthProvider>().logout();
      if (context.mounted) {
        Navigator.pushReplacementNamed(context, AppRoutes.login);
      }
    }
  }
}
