import '../../../widgets/post/highlights_row.dart';
import '../../../screens/post/story_viewer_screen.dart';
import '../../../services/story_service.dart';
import 'package:amigos/l10n/l10n.dart';
import '../../../widgets/common/animations.dart';
import '../../friend/friends_list_screen.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../../config/app_colors.dart';
import '../../../config/app_routes.dart';
import '../../../models/post_model.dart';
import '../../../models/user_model.dart';
import '../../../services/firestore_service.dart';
import '../../../widgets/chat/image_preview_dialog.dart';
import '../../../widgets/post/story_card.dart';
import '../../profile/edit_profile_screen.dart';

final GlobalKey _postsKey = GlobalKey();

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
          body: StreamBuilder<int>(
            stream: firestoreService.streamFriendsCount(uid),
            builder: (context, friendsSnap) {
              final friendsCount = friendsSnap.data ?? 0;
              return StreamBuilder<List<PostModel>>(
                stream: StoryService.instance.ofUser(uid),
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
                            onPostsTap: () {
                              final target = _postsKey.currentContext;
                              if (target != null) {
                                Scrollable.ensureVisible(
                                  target,
                                  duration: const Duration(milliseconds: 450),
                                  curve: Curves.easeOutCubic,
                                );
                              }
                            },
                          ),
                        ),

                        // Scroll target for the "Posts" counter.
                        SliverToBoxAdapter(child: SizedBox(key: _postsKey)),

                        SliverToBoxAdapter(child: HighlightsRow(uid: uid)),

                        // ── Posts label ──────────────────────────────────────
                        if (posts.isNotEmpty)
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
                                Text(
                                  'No stories yet'.tr,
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
                                  label: Text('Create story'.tr),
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
                              return StoryCard(
                                key: ValueKey(post.id),
                                post: post,
                                author: user,
                                currentUid: uid,
                                onOpen: () => StoryViewerScreen.open(context, [
                                  StoryGroup(uid, posts.reversed.toList()),
                                ], story: posts.length - 1 - index),
                              );
                            }, childCount: posts.length),
                          ),
                        // Room to scroll the last story clear of the bar.
                        SliverToBoxAdapter(
                          child: SizedBox(
                            height: MediaQuery.paddingOf(context).bottom + 80,
                          ),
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
}

// ── Profile Header Widget ─────────────────────────────────────────────────────
class _ProfileHeader extends StatelessWidget {
  final UserModel user;
  final int postCount;
  final int friendsCount;

  /// Tapping the story counter scrolls down to the stories.
  final VoidCallback onPostsTap;

  const _ProfileHeader({
    required this.user,
    required this.postCount,
    required this.friendsCount,
    required this.onPostsTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.surface,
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

          // ── Name and @username (the phone number is never shown) ─────────
          Text(
            user.name,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: AppColors.textPrimary,
            ),
          ),
          if (user.handle.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              user.handle,
              style: TextStyle(fontSize: 14, color: AppColors.textSecondary),
            ),
          ],

          const SizedBox(height: 12),

          // ── Counters ─────────────────────────────────────────────────────
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              PressableScale(
                onTap: onPostsTap,
                child: _buildStatBadge(postCount, 'Stories'.tr),
              ),
              const SizedBox(width: 16),
              PressableScale(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => FriendsListScreen(userId: user.uid),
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
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => EditProfileScreen(user: user),
                    ),
                  ),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: Text('Edit Profile'.tr),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.primary,
                    side: const BorderSide(color: AppColors.primary),
                    minimumSize: const Size(0, 48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              // Log out lives in Settings; the profile's main action is
              // sharing a story.
              Expanded(
                child: FilledButton.icon(
                  onPressed: () =>
                      Navigator.pushNamed(context, AppRoutes.addPost),
                  icon: const Icon(Icons.add_a_photo_outlined, size: 18),
                  label: Text('Create story'.tr),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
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
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }
}
