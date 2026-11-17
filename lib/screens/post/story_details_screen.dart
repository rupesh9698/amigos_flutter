import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/post_model.dart';
import '../../models/user_model.dart';
import '../../services/story_service.dart';
import '../../widgets/chat/conversation_tile.dart' show UserBuilder;
import '../../widgets/common/animations.dart';
import '../../widgets/post/story_card.dart';

/// A single story on its own screen (opened from a notification or from the
/// story quoted in a chat). Route argument: the story's id.
class StoryDetailsScreen extends StatelessWidget {
  const StoryDetailsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final id = ModalRoute.of(context)?.settings.arguments as String? ?? '';
    final me = FirebaseAuth.instance.currentUser?.uid ?? '';

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text('Story'.tr)),
      body: id.isEmpty
          ? _gone()
          : StreamBuilder<PostModel?>(
              stream: StoryService.instance.one(id),
              builder: (context, snap) {
                if (snap.connectionState == ConnectionState.waiting &&
                    !snap.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final story = snap.data;
                // Deleted, or its 24 hours ended and it was not kept.
                if (story == null || !story.onProfile) return _gone();
                return UserBuilder(
                  uid: story.userId,
                  builder: (context, author) => SingleChildScrollView(
                    child: StoryCard(
                      post: story,
                      author:
                          author ??
                          UserModel(
                            uid: story.userId,
                            name: '',
                            createdAt: story.createdAt,
                          ),
                      currentUid: me,
                    ),
                  ),
                );
              },
            ),
    );
  }

  Widget _gone() => EmptyState(
    icon: Icons.auto_stories_outlined,
    title: 'This story is no longer available'.tr,
    message: 'Stories disappear after 24 hours unless they are kept.'.tr,
  );
}
