import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../../models/post_model.dart';
import '../../services/story_service.dart';
import '../../widgets/common/animations.dart';
import 'story_viewer_screen.dart';

/// Someone's stories from the last 24 hours (opened from the ring around
/// their photo in Chats), full screen, from the first one not yet seen.
class UserStoriesScreen extends StatefulWidget {
  final String uid;
  const UserStoriesScreen({super.key, required this.uid});

  @override
  State<UserStoriesScreen> createState() => _UserStoriesScreenState();
}

class _UserStoriesScreenState extends State<UserStoriesScreen> {
  /// Taken once, so new stories do not jump the viewer around.
  List<PostModel>? _stories;

  @override
  void initState() {
    super.initState();
    StoryService.instance
        .feed([widget.uid])
        .first
        .then(
          (all) {
            if (!mounted) return;
            setState(
              () =>
                  _stories = all.where((s) => s.isLive).toList()
                    ..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
            );
          },
          onError: (_) {
            if (mounted) setState(() => _stories = const []);
          },
        );
  }

  @override
  Widget build(BuildContext context) {
    final stories = _stories;
    if (stories == null) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: Center(child: CircularProgressIndicator(color: Colors.white)),
      );
    }
    if (stories.isEmpty) {
      return Scaffold(
        appBar: AppBar(),
        body: EmptyState(
          icon: Icons.auto_stories_outlined,
          title: 'This story is no longer available'.tr,
          message: 'Stories disappear after 24 hours unless they are kept.'.tr,
        ),
      );
    }
    final seen = StoryService.instance.seenIds.value;
    final firstNew = stories.indexWhere((s) => !seen.contains(s.id));
    return StoryViewerScreen(
      groups: [StoryGroup(widget.uid, stories)],
      initialStory: firstNew < 0 ? 0 : firstNew,
    );
  }
}
