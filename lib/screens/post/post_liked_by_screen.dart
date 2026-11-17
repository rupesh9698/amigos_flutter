import '../../widgets/common/list_card.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/post_model.dart';
import '../../services/story_service.dart';
import '../../widgets/chat/conversation_tile.dart' show UserBuilder;
import '../../widgets/common/animations.dart';

/// Who viewed a story, with the people who liked it at the top (♥).
/// Only the story's owner can open this: views and likes are private, so for
/// anyone else the server returns nothing. Route argument: the story's id.
class PostLikedByScreen extends StatelessWidget {
  const PostLikedByScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final postId = ModalRoute.of(context)?.settings.arguments as String? ?? '';
    final me = FirebaseAuth.instance.currentUser?.uid;

    Widget empty() => EmptyState(
      icon: Icons.visibility_off_outlined,
      title: 'No views yet'.tr,
      message: 'Friends who see your story will be listed here.'.tr,
    );

    return Scaffold(
      appBar: AppBar(title: Text('Views'.tr)),
      backgroundColor: AppColors.background,
      body: postId.isEmpty
          ? empty()
          : StreamBuilder<PostModel?>(
              stream: StoryService.instance.one(postId),
              builder: (context, postSnap) {
                final post = postSnap.data;
                if (post == null) {
                  return postSnap.connectionState == ConnectionState.waiting
                      ? const Center(child: CircularProgressIndicator())
                      : empty();
                }
                if (post.userId != me) return empty();

                return StreamBuilder<List<String>>(
                  stream: StoryService.instance.viewers(post),
                  builder: (context, viewsSnap) => StreamBuilder<List<String>>(
                    stream: StoryService.instance.likers(post),
                    builder: (context, likesSnap) {
                      if (viewsSnap.data == null && likesSnap.data == null) {
                        return viewsSnap.hasError && likesSnap.hasError
                            ? empty()
                            : const Center(child: CircularProgressIndicator());
                      }
                      final liked = (likesSnap.data ?? const <String>[])
                          .where((id) => id != post.userId)
                          .toList();
                      final likedSet = liked.toSet();
                      // Likers first, then everyone else who viewed it.
                      final people = [
                        ...liked,
                        ...(viewsSnap.data ?? const <String>[]).where(
                          (id) => !likedSet.contains(id),
                        ),
                      ];
                      if (people.isEmpty) return empty();

                      return ListView(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
                            child: Text(
                              '${people.length} ${people.length == 1 ? 'view'.tr : 'views'.tr}'
                              '  ·  ${liked.length} ♥',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ),
                          for (final uid in people)
                            UserBuilder(
                              key: ValueKey(uid),
                              uid: uid,
                              builder: (context, user) => ListCard(
                                child: ListTile(
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 2,
                                  ),
                                  onTap: () => Navigator.pushNamed(
                                    context,
                                    AppRoutes.otherUserProfile,
                                    arguments: uid,
                                  ),
                                  leading: AppAvatar(
                                    imageUrl: user?.profilePic,
                                    name: user?.name ?? '',
                                    radius: 24,
                                  ),
                                  title: Text(
                                    user?.name ?? '',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 15,
                                    ),
                                  ),
                                  subtitle: Text(
                                    user?.handle ?? '',
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                  trailing: likedSet.contains(uid)
                                      ? const Icon(
                                          Icons.favorite_rounded,
                                          color: Color(0xFFFF3B5C),
                                          size: 22,
                                        )
                                      : null,
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                );
              },
            ),
    );
  }
}
