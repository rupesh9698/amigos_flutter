import 'dart:async';

import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../config/app_routes.dart';
import '../../../models/post_model.dart';
import '../../../models/user_model.dart';
import '../../../services/app_settings.dart';
import '../../../services/firestore_service.dart';
import '../../../services/story_service.dart';
import '../../../widgets/common/animations.dart';
import '../../post/story_viewer_screen.dart';
import '../../../widgets/chat/conversation_tile.dart' show UserBuilder;
import '../../../widgets/post/story_card.dart';

/// The Story tab: stories from you and your friends from the last 24 hours.
class HomeFragment extends StatefulWidget {
  const HomeFragment({super.key});

  @override
  State<HomeFragment> createState() => _HomeFragmentState();
}

class _HomeFragmentState extends State<HomeFragment> {
  final FirestoreService _firestoreService = FirestoreService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;

  StreamSubscription<List<String>>? _friendsSub;
  StreamSubscription<List<PostModel>>? _feedSub;
  List<String> _friends = const [];
  List<PostModel>? _stories;
  bool _failed = false;

  /// Stories leave the tab when their 24 hours end, even if nothing else
  /// changes on screen.
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _friendsSub = _firestoreService
        .streamFriendIds(_currentUid)
        .listen(
          (ids) {
            final changed =
                ids.length != _friends.length ||
                !ids.toSet().containsAll(_friends);
            if (_feedSub != null && !changed) return;
            _friends = ids;
            _listenFeed();
          },
          onError: (e) {
            _listenFeed();
          },
        );
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  void _listenFeed() {
    _feedSub?.cancel();
    _feedSub = StoryService.instance
        .feed([_currentUid, ..._friends])
        .listen(
          (stories) {
            if (mounted) {
              setState(() {
                _stories = stories;
                _failed = false;
              });
            }
          },
          onError: (e) {
            debugPrint('story feed failed: $e');
            if (mounted) setState(() => _failed = true);
          },
        );
  }

  @override
  void dispose() {
    _friendsSub?.cancel();
    _feedSub?.cancel();
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final all = _stories;
    if (all == null) {
      if (_failed) {
        return EmptyState(
          icon: Icons.cloud_off_rounded,
          title: 'Something went wrong.'.tr,
          message: 'Check your connection and try again.'.tr,
        );
      }
      return const Center(child: CircularProgressIndicator());
    }

    // Rebuild when someone is muted or unmuted.
    final settings = context.watch<AppSettings>();
    final blocked = settings.blocked;
    final muted = settings.mutedStories;
    final stories = all
        .where(
          (s) =>
              s.isLive &&
              !blocked.contains(s.userId) &&
              (s.userId == _currentUid || !muted.contains(s.userId)),
        )
        .toList();

    // The viewer plays one person after another, each oldest first.
    final order = <String>[];
    final byUser = <String, List<PostModel>>{};
    for (final s in stories) {
      if (!byUser.containsKey(s.userId)) order.add(s.userId);
      byUser.putIfAbsent(s.userId, () => []).add(s);
    }
    final groups = [
      for (final uid in order)
        StoryGroup(
          uid,
          byUser[uid]!..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
        ),
    ];
    void open(PostModel story) {
      final g = order.indexOf(story.userId);
      StoryViewerScreen.open(
        context,
        groups,
        group: g,
        story: groups[g].stories.indexWhere((s) => s.id == story.id),
      );
    }

    if (stories.isEmpty) {
      return ListView(
        // Scrollable so pull-to-refresh style gestures still feel alive.
        children: [
          SizedBox(height: MediaQuery.sizeOf(context).height * 0.16),
          EmptyState(
            icon: Icons.auto_stories_outlined,
            title: 'No stories yet'.tr,
            message:
                'Stories from you and your friends show here for 24 hours.'.tr,
          ),
          const SizedBox(height: 16),
          Center(
            child: ElevatedButton.icon(
              onPressed: () => Navigator.pushNamed(context, AppRoutes.addPost),
              icon: const Icon(Icons.add),
              label: Text('Create story'.tr),
              style: ElevatedButton.styleFrom(minimumSize: const Size(180, 46)),
            ),
          ),
        ],
      );
    }

    return ListView.builder(
      padding: EdgeInsets.only(
        bottom: MediaQuery.paddingOf(context).bottom + 24,
      ),
      itemCount: stories.length,
      itemBuilder: (context, index) {
        final story = stories[index];
        // The card shows at once; the author's name and photo fill in from
        // their live profile (saved copy first, then the server).
        return UserBuilder(
          key: ValueKey(story.id),
          uid: story.userId,
          builder: (context, author) => StoryCard(
            post: story,
            author:
                author ??
                UserModel(
                  uid: story.userId,
                  name: '',
                  createdAt: story.createdAt,
                ),
            currentUid: _currentUid,
            onOpen: () => open(story),
          ),
        );
      },
    );
  }
}
