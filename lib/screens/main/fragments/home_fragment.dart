import 'package:amigos/widgets/story/story_row.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../../config/app_colors.dart';
import '../../../config/app_routes.dart';
import '../../../models/post_model.dart';
import '../../../models/story_model.dart';
import '../../../models/user_model.dart';
import '../../../services/firestore_service.dart';
import '../../../services/story_service.dart';
import '../../../widgets/post/post_card.dart';
import '../../story/add_story_screen.dart';
import '../../story/story_viewer_screen.dart';

class HomeFragment extends StatefulWidget {
  const HomeFragment({super.key});

  @override
  State<HomeFragment> createState() => _HomeFragmentState();
}

class _HomeFragmentState extends State<HomeFragment> {
  final FirestoreService _firestoreService = FirestoreService();
  final StoryService _storyService = StoryService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  Future<void> _toggleLike(PostModel post) async {
    await _firestoreService.toggleLike(
      postId: post.id,
      userId: _currentUid,
      isLiked: post.isLikedBy(_currentUid),
    );
  }

  Future<void> _deletePost(PostModel post) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Post'),
        content: const Text('This post will be permanently deleted.'),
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
    if (confirm == true) await _firestoreService.deletePost(post.id);
  }

  void _openStoryViewer({
    required List<StoryModel> stories,
    required int startIndex,
    required Map<String, UserModel> usersMap,
  }) {
    Navigator.push(
      context,
      PageRouteBuilder(
        opaque: false,
        barrierColor: Colors.black,
        pageBuilder: (_, _, _) => StoryViewerScreen(
          stories: stories,
          initialUserIndex: startIndex,
          usersMap: usersMap,
        ),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      // ← FAB removed
      body: StreamBuilder<List<String>>(
        stream: _firestoreService.streamFriendIds(_currentUid),
        builder: (context, friendSnap) {
          final friendIds = friendSnap.data ?? [];

          return StreamBuilder<List<PostModel>>(
            stream: _firestoreService.streamHomeFeedPosts(
              currentUid: _currentUid,
              friendIds: friendIds,
            ),
            builder: (context, postsSnap) {
              if (postsSnap.connectionState == ConnectionState.waiting &&
                  !postsSnap.hasData) {
                return const Center(child: CircularProgressIndicator());
              }

              if (postsSnap.hasError) {
                return const Center(child: Text('Something went wrong.'));
              }

              final posts = postsSnap.data ?? [];

              return CustomScrollView(
                slivers: [
                  // ── Stories Row ──────────────────────────────────────
                  SliverToBoxAdapter(
                    child: StoriesRow(
                      currentUid: _currentUid,
                      storyService: _storyService,
                      firestoreService: _firestoreService,
                      onStoryTap: (stories, index, usersMap) =>
                          _openStoryViewer(
                            stories: stories,
                            startIndex: index,
                            usersMap: usersMap,
                          ),
                      onAddStory: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const AddStoryScreen(),
                        ),
                      ),
                    ),
                  ),

                  // ── Divider ──────────────────────────────────────────
                  const SliverToBoxAdapter(child: Divider(height: 1)),

                  // ── Posts ────────────────────────────────────────────
                  if (posts.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.photo_library_outlined,
                              size: 72,
                              color: AppColors.textSecondary.withValues(
                                alpha: 0.5,
                              ),
                            ),
                            const SizedBox(height: 16),
                            const Text(
                              'No Posts Yet',
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Add friends and share posts\nto see them here.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: AppColors.textSecondary),
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    SliverList(
                      delegate: SliverChildBuilderDelegate((context, index) {
                        final post = posts[index];
                        return FutureBuilder<UserModel?>(
                          future: _firestoreService.getUser(post.userId),
                          builder: (context, userSnap) {
                            final author = userSnap.data;
                            if (author == null) return _PostPlaceholder();
                            return PostCard(
                              post: post,
                              author: author,
                              currentUid: _currentUid,
                              onLikeTap: () => _toggleLike(post),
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
                              onDeleteTap: post.userId == _currentUid
                                  ? () => _deletePost(post)
                                  : null,
                            );
                          },
                        );
                      }, childCount: posts.length),
                    ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

// ── Post placeholder ──────────────────────────────────────────────────────────
class _PostPlaceholder extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      color: Colors.white,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                const CircleAvatar(
                  radius: 20,
                  backgroundColor: AppColors.divider,
                ),
                const SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 120,
                      height: 12,
                      decoration: BoxDecoration(
                        color: AppColors.divider,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Container(
                      width: 72,
                      height: 10,
                      decoration: BoxDecoration(
                        color: AppColors.divider.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          AspectRatio(
            aspectRatio: 1,
            child: Container(color: AppColors.divider.withValues(alpha: 0.4)),
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}
