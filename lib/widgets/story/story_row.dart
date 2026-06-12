import 'dart:async';
import 'package:amigos/screens/story/story_circle.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../models/story_model.dart';
import '../../models/user_model.dart';
import '../../services/firestore_service.dart';
import '../../services/story_service.dart';

class StoriesRow extends StatefulWidget {
  final String currentUid;
  final StoryService storyService;
  final FirestoreService firestoreService;
  final Function(List<StoryModel>, int, Map<String, UserModel>) onStoryTap;
  final VoidCallback onAddStory;

  const StoriesRow({
    super.key,
    required this.currentUid,
    required this.storyService,
    required this.firestoreService,
    required this.onStoryTap,
    required this.onAddStory,
  });

  @override
  State<StoriesRow> createState() => _StoriesRowState();
}

class _StoriesRowState extends State<StoriesRow> {
  final Map<String, StoryModel> _storiesMap = {};
  final Map<String, UserModel> _usersMap = {};
  final Map<String, StreamSubscription<StoryModel>> _storySubs = {};
  StreamSubscription? _friendsSub;
  List<String> _friendIds = [];

  @override
  void initState() {
    super.initState();
    // Subscribe to own story immediately
    _subscribeToUser(widget.currentUid);
    _fetchUser(widget.currentUid);
    // Stream friend IDs internally — no dependency on parent
    _streamFriendIds();
  }

  void _streamFriendIds() {
    _friendsSub = FirebaseFirestore.instance
        .collection('friends')
        .doc(widget.currentUid)
        .collection('list')
        .snapshots()
        .listen((snap) {
          final newIds = snap.docs.map((d) => d.id).toList();

          // Subscribe to newly added friends
          for (final uid in newIds) {
            if (!_storySubs.containsKey(uid)) {
              _subscribeToUser(uid);
              _fetchUser(uid);
            }
          }

          // Unsubscribe from removed friends
          final removed = _friendIds
              .where((uid) => !newIds.contains(uid))
              .toList();
          for (final uid in removed) {
            _storySubs[uid]?.cancel();
            _storySubs.remove(uid);
            if (mounted) {
              setState(() {
                _storiesMap.remove(uid);
                _usersMap.remove(uid);
              });
            }
          }

          if (mounted) setState(() => _friendIds = newIds);
        });
  }

  void _subscribeToUser(String uid) {
    _storySubs[uid]?.cancel();
    _storySubs[uid] = widget.storyService.streamUserStory(uid).listen((story) {
      if (!mounted) return;
      setState(() {
        if (story.hasActiveStories) {
          _storiesMap[uid] = story;
        } else {
          _storiesMap.remove(uid);
        }
      });
    }, onError: (e) => debugPrint('Story stream [$uid]: $e'));
  }

  Future<void> _fetchUser(String uid) async {
    final user = await widget.firestoreService.getUser(uid);
    if (user != null && mounted) {
      setState(() => _usersMap[uid] = user);
    }
  }

  @override
  void dispose() {
    _friendsSub?.cancel();
    for (final sub in _storySubs.values) {
      sub.cancel();
    }
    super.dispose();
  }

  void _openViewer(String startUserId) {
    final ordered = <StoryModel>[];
    final own = _storiesMap[widget.currentUid];
    if (own != null) ordered.add(own);
    for (final uid in _friendIds) {
      final s = _storiesMap[uid];
      if (s != null) ordered.add(s);
    }
    if (ordered.isEmpty) return;
    final idx = ordered.indexWhere((s) => s.userId == startUserId);
    widget.onStoryTap(ordered, idx < 0 ? 0 : idx, Map.from(_usersMap));
  }

  @override
  Widget build(BuildContext context) {
    final ownStory = _storiesMap[widget.currentUid];
    final friendsWithStories =
        _friendIds.where((uid) => _storiesMap.containsKey(uid)).toList()
          ..sort((a, b) {
            final aViewed =
                _storiesMap[a]?.allViewedBy(widget.currentUid) ?? true;
            final bViewed =
                _storiesMap[b]?.allViewedBy(widget.currentUid) ?? true;
            if (aViewed == bViewed) return 0;
            return aViewed ? 1 : -1;
          });

    return Container(
      color: Colors.white,
      height: 108,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: StoryCircle(
              story: ownStory,
              user: _usersMap[widget.currentUid],
              isOwn: true,
              isAddButton: true,
              currentUid: widget.currentUid,
              onAddTap: widget.onAddStory,
              onViewTap: ownStory?.hasActiveStories == true
                  ? () => _openViewer(widget.currentUid)
                  : widget.onAddStory,
            ),
          ),
          ...friendsWithStories.map(
            (uid) => Padding(
              padding: const EdgeInsets.only(right: 12),
              child: StoryCircle(
                story: _storiesMap[uid],
                user: _usersMap[uid],
                currentUid: widget.currentUid,
                onViewTap: () => _openViewer(uid),
                onAddTap: () => _openViewer(uid),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
