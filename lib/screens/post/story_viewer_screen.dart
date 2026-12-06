import 'dart:io';
import '../../services/secure_media.dart';
import 'dart:async';

import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/post_model.dart';
import '../../models/user_model.dart';
import '../../services/story_service.dart';
import '../../widgets/chat/conversation_tile.dart' show UserBuilder;
import '../../widgets/common/animations.dart';
import '../../widgets/post/story_card.dart' show showStoryReplySheet;
import 'story_music.dart';

/// One person's stories in the viewer.
class StoryGroup {
  final String uid;
  final List<PostModel> stories;
  const StoryGroup(this.uid, this.stories);
}

/// Full-screen stories: tap right / left for next / previous, hold to pause,
/// swipe sideways for the next person, swipe down to close.
class StoryViewerScreen extends StatefulWidget {
  final List<StoryGroup> groups;
  final int initialGroup;
  final int initialStory;

  const StoryViewerScreen({
    super.key,
    required this.groups,
    this.initialGroup = 0,
    this.initialStory = 0,
  });

  static Future<void> open(
    BuildContext context,
    List<StoryGroup> groups, {
    int group = 0,
    int story = 0,
  }) {
    final usable = groups.where((g) => g.stories.isNotEmpty).toList();
    if (usable.isEmpty) return Future.value();
    return Navigator.of(context).push(
      PageRouteBuilder(
        opaque: true,
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (_, _, _) => StoryViewerScreen(
          groups: usable,
          initialGroup: group.clamp(0, usable.length - 1),
          initialStory: story,
        ),
        transitionsBuilder: (_, a, _, child) => FadeTransition(
          opacity: a,
          child: ScaleTransition(
            scale: Tween(begin: 0.96, end: 1.0).animate(a),
            child: child,
          ),
        ),
      ),
    );
  }

  @override
  State<StoryViewerScreen> createState() => _StoryViewerScreenState();
}

class _StoryViewerScreenState extends State<StoryViewerScreen> {
  late final PageController _pages = PageController(
    initialPage: widget.initialGroup,
  );

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _pages.dispose();
    super.dispose();
  }

  void _next(int group) {
    if (group + 1 < widget.groups.length) {
      _pages.nextPage(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
    } else {
      Navigator.maybePop(context);
    }
  }

  void _previous(int group) {
    if (group > 0) {
      _pages.previousPage(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) > 300) Navigator.maybePop(context);
        },
        child: PageView.builder(
          controller: _pages,
          itemCount: widget.groups.length,
          itemBuilder: (_, i) => _PersonStories(
            key: ValueKey(widget.groups[i].uid),
            group: widget.groups[i],
            startAt: i == widget.initialGroup ? widget.initialStory : 0,
            onDone: () => _next(i),
            onBefore: () => _previous(i),
          ),
        ),
      ),
    );
  }
}

class _PersonStories extends StatefulWidget {
  final StoryGroup group;
  final int startAt;
  final VoidCallback onDone;
  final VoidCallback onBefore;

  const _PersonStories({
    super.key,
    required this.group,
    required this.startAt,
    required this.onDone,
    required this.onBefore,
  });

  @override
  State<_PersonStories> createState() => _PersonStoriesState();
}

class _PersonStoriesState extends State<_PersonStories>
    with SingleTickerProviderStateMixin {
  static const Duration _photoTime = Duration(seconds: 6);

  final String _me = FirebaseAuth.instance.currentUser?.uid ?? '';
  late int _index = widget.startAt.clamp(0, widget.group.stories.length - 1);
  late final AnimationController _progress = AnimationController(
    vsync: this,
    duration: _photoTime,
  );
  VideoPlayerController? _video;
  bool _loading = true;

  /// The current story's music, if it has any.
  final StoryMusicPlayback _music = StoryMusicPlayback();

  PostModel get _story => widget.group.stories[_index];
  bool get _mine => _story.userId == _me;

  @override
  void initState() {
    super.initState();
    _progress.addStatusListener((s) {
      if (s == AnimationStatus.completed) _forward();
    });
    _show();
  }

  @override
  void dispose() {
    _progress.dispose();
    _video?.dispose();
    _music.dispose();
    super.dispose();
  }

  /// Starts the current story; the bar only runs once it has loaded.
  Future<void> _show() async {
    _progress.stop();
    _progress.value = 0;
    unawaited(_music.stop());
    final old = _video;
    _video = null;
    await old?.dispose();
    setState(() => _loading = true);
    StoryService.instance.markSeen(_story);

    final story = _story;
    if (story.isVideo) {
      // Encrypted: downloaded and opened into a private file first.
      File? file;
      try {
        file = await SecureMedia.file(story.imageUrl);
      } catch (e) {
        debugPrint('story video unavailable: $e');
      }
      if (!mounted || story != _story) return;
      if (file == null) {
        // Cannot be shown: a short pause on the error, then the next one.
        _progress.duration = _photoTime;
        _ready();
        return;
      }
      final controller = VideoPlayerController.file(file);
      try {
        await controller.initialize().timeout(const Duration(seconds: 15));
      } catch (_) {}
      if (!mounted || story != _story) {
        await controller.dispose();
        return;
      }
      _video = controller;
      final length = controller.value.duration;
      _progress.duration = length > Duration.zero ? length : _photoTime;
      await controller.play();
      _ready();
    } else if (story.isText) {
      _progress.duration = story.hasMusic ? StoryMusic.clip : _photoTime;
      _ready();
    } else {
      _progress.duration = story.hasMusic ? StoryMusic.clip : _photoTime;
      // Image: _ready() is called by the image's frameBuilder.
    }
  }

  void _ready() {
    if (!mounted || !_loading) return;
    setState(() => _loading = false);
    _progress.forward(from: 0);
    if (_story.hasMusic && !_story.isVideo) unawaited(_music.start(_story.music));
  }

  void _forward() {
    if (_index + 1 < widget.group.stories.length) {
      setState(() => _index++);
      _show();
    } else {
      widget.onDone();
    }
  }

  void _back() {
    if (_index > 0) {
      setState(() => _index--);
      _show();
    } else {
      widget.onBefore();
    }
  }

  void _pause() {
    _progress.stop();
    _video?.pause();
    unawaited(_music.pause());
  }

  void _resume() {
    if (_loading) return;
    _progress.forward();
    _video?.play();
    unawaited(_music.resume());
  }

  String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'Just now'.tr;
    if (d.inHours < 1) return '${d.inMinutes}m';
    if (d.inDays < 1) return '${d.inHours}h';
    return '${d.inDays}d';
  }

  static TextStyle _textStyle(int font) => switch (font) {
    1 => const TextStyle(fontFamily: 'serif', fontWeight: FontWeight.w600),
    2 => const TextStyle(fontFamily: 'cursive', fontWeight: FontWeight.w600),
    3 => const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w700),
    _ => const TextStyle(fontWeight: FontWeight.w800),
  };

  Widget _content() {
    final story = _story;
    if (story.isText) {
      return Container(
        color: Color(story.bgColor),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(32),
        child: Text(
          story.text,
          textAlign: TextAlign.center,
          style: _textStyle(story.font).copyWith(
            color: Colors.white,
            fontSize: story.text.length < 60 ? 34 : 24,
            height: 1.3,
          ),
        ),
      );
    }
    final video = _video;
    if (story.isVideo) {
      return video == null
          ? const SizedBox.expand()
          : Center(
              child: AspectRatio(
                aspectRatio: video.value.aspectRatio,
                child: VideoPlayer(video),
              ),
            );
    }
    const broken = Center(
      child: Icon(Icons.broken_image_outlined, color: Colors.white54, size: 48),
    );
    if (!SecureMedia.isEncrypted(story.imageUrl)) return broken;
    return RetryingSecureImage(
      key: ValueKey(story.id),
      ref: story.imageUrl,
      story: true,
      fit: BoxFit.contain,
      width: double.infinity,
      height: double.infinity,
      placeholder: const SizedBox.expand(),
      error: broken,
      // The timer runs only once the picture is up; a picture that cannot
      // be loaded gets the same short pause, then the next story.
      onShown: _ready,
      onFailed: _ready,
    );
  }

  @override
  Widget build(BuildContext context) {
    final story = _story;
    final top = MediaQuery.paddingOf(context).top;
    final bottom = MediaQuery.paddingOf(context).bottom;
    return UserBuilder(
      uid: widget.group.uid,
      builder: (context, user) => Stack(
        fit: StackFit.expand,
        children: [
          _content(),
          if (_loading)
            const Center(child: CircularProgressIndicator(color: Colors.white)),
          // Tap left third: back; elsewhere: next; hold: pause.
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTapUp: (d) {
              final w = MediaQuery.sizeOf(context).width;
              d.localPosition.dx < w / 3 ? _back() : _forward();
            },
            onLongPressStart: (_) => _pause(),
            onLongPressEnd: (_) => _resume(),
          ),
          // Progress bars and who posted it.
          Positioned(
            top: top + 8,
            left: 10,
            right: 10,
            child: Column(
              children: [
                Row(
                  children: [
                    for (var i = 0; i < widget.group.stories.length; i++)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: AnimatedBuilder(
                              animation: _progress,
                              builder: (_, _) => LinearProgressIndicator(
                                minHeight: 2.5,
                                value: i < _index
                                    ? 1
                                    : i == _index
                                    ? _progress.value
                                    : 0,
                                color: Colors.white,
                                backgroundColor: Colors.white30,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    AppAvatar(
                      imageUrl: user?.profilePic,
                      name: user?.name ?? '',
                      radius: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '${_mine ? 'Your story'.tr : (user?.name ?? '')}  ·  ${_ago(story.createdAt)}'
                        '${story.closeFriendsOnly ? '  ·  ★' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          shadows: [
                            Shadow(blurRadius: 6, color: Colors.black54),
                          ],
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white,
                      ),
                      onPressed: () => Navigator.maybePop(context),
                    ),
                  ],
                ),
                if (story.hasMusic && story.musicName.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 46, top: 2),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.music_note_rounded,
                          color: Colors.white,
                          size: 15,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            story.musicName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              shadows: [
                                Shadow(blurRadius: 6, color: Colors.black54),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          // Stickers.
          if (story.stickers.isNotEmpty)
            Positioned(
              left: 24,
              right: 24,
              bottom: bottom + 120,
              child: Column(
                children: [
                  for (final sticker in story.stickers)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: _StickerView(
                        sticker: sticker,
                        story: story,
                        mine: _mine,
                        author: user,
                        onInteract: _pause,
                        onDone: _resume,
                      ),
                    ),
                ],
              ),
            ),
          // Caption, then reply / like or the owner's views.
          Positioned(
            left: 14,
            right: 14,
            bottom: bottom + 14,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (story.description.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      story.description,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        shadows: [Shadow(blurRadius: 6, color: Colors.black)],
                      ),
                    ),
                  ),
                if (_mine)
                  _OwnerBar(story: story)
                else if (user != null)
                  _FriendBar(
                    story: story,
                    author: user,
                    onPause: _pause,
                    onResume: _resume,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Owner: who viewed (opens the list).
class _OwnerBar extends StatelessWidget {
  final PostModel story;
  const _OwnerBar({required this.story});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<String>>(
      stream: StoryService.instance.viewers(story),
      builder: (context, snap) {
        final views = snap.data?.length ?? 0;
        return GestureDetector(
          onTap: () => Navigator.pushNamed(
            context,
            AppRoutes.postLikedBy,
            arguments: story.id,
          ),
          child: Row(
            children: [
              const Icon(Icons.visibility_outlined, color: Colors.white),
              const SizedBox(width: 8),
              Text(
                views == 1 ? '1 ${'view'.tr}' : '$views ${'views'.tr}',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Icon(Icons.keyboard_arrow_up_rounded, color: Colors.white),
            ],
          ),
        );
      },
    );
  }
}

/// Friend: reply box and heart.
class _FriendBar extends StatelessWidget {
  final PostModel story;
  final UserModel author;
  final VoidCallback onPause;
  final VoidCallback onResume;

  const _FriendBar({
    required this.story,
    required this.author,
    required this.onPause,
    required this.onResume,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: GestureDetector(
            onTap: () async {
              onPause();
              await showStoryReplySheet(context, story, author);
              onResume();
            },
            child: Container(
              height: 46,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white70),
                borderRadius: BorderRadius.circular(24),
              ),
              child: Text(
                '${'Reply to'.tr} ${author.name}…',
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        StreamBuilder<bool>(
          stream: StoryService.instance.likedByMe(story.id),
          builder: (context, snap) {
            final liked = snap.data ?? false;
            return IconButton(
              iconSize: 30,
              onPressed: () {
                HapticFeedback.lightImpact();
                StoryService.instance.setLiked(story, !liked);
              },
              icon: PopSwitcher(
                child: Icon(
                  liked
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  key: ValueKey(liked),
                  color: liked ? const Color(0xFFFF3B5C) : Colors.white,
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// Poll / question / location / mention on a story.
class _StickerView extends StatelessWidget {
  final StorySticker sticker;
  final PostModel story;
  final bool mine;
  final UserModel? author;
  final VoidCallback onInteract;
  final VoidCallback onDone;

  const _StickerView({
    required this.sticker,
    required this.story,
    required this.mine,
    required this.author,
    required this.onInteract,
    required this.onDone,
  });

  BoxDecoration get _card => BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(18),
    boxShadow: const [BoxShadow(blurRadius: 12, color: Colors.black26)],
  );

  @override
  Widget build(BuildContext context) {
    switch (sticker['t']) {
      case 'poll':
        return _PollSticker(
          sticker: sticker,
          story: story,
          mine: mine,
          card: _card,
        );
      case 'question':
        return GestureDetector(
          onTap: mine || author == null
              ? null
              : () async {
                  onInteract();
                  await showStoryReplySheet(context, story, author!);
                  onDone();
                },
          child: Container(
            width: 280,
            padding: const EdgeInsets.all(14),
            decoration: _card,
            child: Column(
              children: [
                Text(
                  (sticker['q'] ?? '').toString(),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                    color: Color(0xFF1B1B2F),
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1EFFF),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    mine
                        ? 'Answers arrive in your chats'.tr
                        : 'Tap to answer'.tr,
                    style: const TextStyle(color: Color(0xFF6E6E85)),
                  ),
                ),
              ],
            ),
          ),
        );
      case 'location':
        return _chip(
          Icons.location_on_rounded,
          (sticker['n'] ?? '').toString(),
        );
      case 'mention':
        return GestureDetector(
          onTap: () => Navigator.pushNamed(
            context,
            AppRoutes.otherUserProfile,
            arguments: sticker['u'],
          ),
          child: _chip(
            Icons.alternate_email_rounded,
            (sticker['n'] ?? '').toString(),
          ),
        );
    }
    return const SizedBox.shrink();
  }

  Widget _chip(IconData icon, String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
    decoration: _card,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: AppColors.primary, size: 20),
        const SizedBox(width: 6),
        Text(
          text,
          style: const TextStyle(
            fontWeight: FontWeight.w800,
            color: Color(0xFF1B1B2F),
          ),
        ),
      ],
    ),
  );
}

/// A poll on a story. Votes show at once and stay live (the owner watches
/// them come in).
class _PollSticker extends StatefulWidget {
  final Map<String, dynamic> sticker;
  final PostModel story;
  final bool mine;
  final BoxDecoration card;

  const _PollSticker({
    required this.sticker,
    required this.story,
    required this.mine,
    required this.card,
  });

  @override
  State<_PollSticker> createState() => _PollStickerState();
}

class _PollStickerState extends State<_PollSticker> {
  final String _me = FirebaseAuth.instance.currentUser?.uid ?? '';
  late final Stream<Map<String, int>> _stream = StoryService.instance.votes(
    widget.story.id,
  );
  int? _myPick;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Map<String, int>>(
      stream: _stream,
      initialData: widget.story.votes,
      builder: (context, snap) {
        final votes = {...?snap.data};
        if (_myPick != null) votes[_me] = _myPick!;
        return _build(votes);
      },
    );
  }

  Widget _build(Map<String, int> votes) {
    final options = List<String>.from(widget.sticker['o'] as List? ?? const []);
    final myVote = votes[_me];
    final showResults = widget.mine || myVote != null;
    final total = votes.length;
    int count(int i) => votes.values.where((v) => v == i).length;
    return Container(
      width: 280,
      padding: const EdgeInsets.all(14),
      decoration: widget.card,
      child: Column(
        children: [
          Text(
            (widget.sticker['q'] ?? '').toString(),
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 16,
              color: Color(0xFF1B1B2F),
            ),
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < options.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: GestureDetector(
                onTap: widget.mine || myVote != null
                    ? null
                    : () {
                        HapticFeedback.selectionClick();
                        setState(() => _myPick = i);
                        StoryService.instance.vote(widget.story, i).catchError((
                          _,
                        ) {
                          if (mounted) setState(() => _myPick = null);
                        });
                      },
                child: Stack(
                  children: [
                    Container(
                      height: 40,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF1EFFF),
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    if (showResults && total > 0)
                      TweenAnimationBuilder<double>(
                        tween: Tween(end: count(i) / total),
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.easeOutCubic,
                        builder: (_, f, _) => FractionallySizedBox(
                          widthFactor: f,
                          child: Container(
                            height: 40,
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                    SizedBox(
                      height: 40,
                      child: Row(
                        children: [
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              options[i],
                              style: TextStyle(
                                fontWeight: myVote == i
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                color: const Color(0xFF1B1B2F),
                              ),
                            ),
                          ),
                          if (myVote == i)
                            const Padding(
                              padding: EdgeInsets.only(right: 6),
                              child: Icon(
                                Icons.check_circle_rounded,
                                size: 16,
                                color: AppColors.primary,
                              ),
                            ),
                          if (showResults)
                            Padding(
                              padding: const EdgeInsets.only(right: 12),
                              child: Text(
                                total == 0
                                    ? '0%'
                                    : '${(count(i) * 100 / total).round()}%',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF1B1B2F),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (widget.mine)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '$total ${total == 1 ? 'vote'.tr : 'votes'.tr}',
                style: const TextStyle(color: Color(0xFF6E6E85), fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }
}
