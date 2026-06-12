import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:video_player/video_player.dart';

import '../../config/app_colors.dart';
import '../../models/story_model.dart';
import '../../models/user_model.dart';
import '../../services/story_service.dart';

class StoryViewerScreen extends StatefulWidget {
  final List<StoryModel> stories;
  final int initialUserIndex;
  final Map<String, UserModel> usersMap;

  const StoryViewerScreen({
    super.key,
    required this.stories,
    required this.initialUserIndex,
    required this.usersMap,
  });

  @override
  State<StoryViewerScreen> createState() => _StoryViewerScreenState();
}

class _StoryViewerScreenState extends State<StoryViewerScreen>
    with TickerProviderStateMixin {
  final StoryService _storyService = StoryService();
  final String _currentUid = FirebaseAuth.instance.currentUser!.uid;
  final Map<String, bool> _imageReadyMap = {};

  late int _userIndex;
  int _itemIndex = 0;

  AnimationController? _progressController;
  Timer? _imageTimer;
  VideoPlayerController? _videoController;

  @override
  void initState() {
    super.initState();
    _userIndex = widget.initialUserIndex;
    _itemIndex = _findFirstUnviewedIndex(_userIndex);
    _showStory();
  }

  StoryModel get _currentUserStory => widget.stories[_userIndex];

  /// Find first item not yet viewed by current user
  int _findFirstUnviewedIndex(int userIdx) {
    if (userIdx >= widget.stories.length) return 0;
    final items = widget.stories[userIdx].activeItems;
    for (int i = 0; i < items.length; i++) {
      if (!items[i].isViewedBy(_currentUid)) return i;
    }
    // All viewed — start from beginning (let user re-watch)
    return 0;
  }

  Future<void> _showStory() async {
    _cleanup();

    if (_userIndex >= widget.stories.length) {
      if (mounted) Navigator.pop(context);
      return;
    }

    final items = _currentUserStory.activeItems;
    if (items.isEmpty) {
      _nextUser();
      return;
    }

    if (_itemIndex >= items.length) {
      _nextUser();
      return;
    }

    final item = items[_itemIndex];

    if (!item.isViewedBy(_currentUid)) {
      _storyService.markViewed(
        storyUserId: _currentUserStory.userId,
        storyItemId: item.id,
        viewerId: _currentUid,
      );
    }

    if (item.mediaType == StoryMediaType.video) {
      _videoController = VideoPlayerController.networkUrl(
        Uri.parse(item.mediaUrl),
      );
      await _videoController!.initialize();

      if (!mounted) return;

      final videoDuration = _videoController!.value.duration;
      final clampedDuration = Duration(
        seconds: videoDuration.inSeconds.clamp(1, 30),
      );

      _progressController = AnimationController(
        vsync: this,
        duration: clampedDuration,
      );

      _progressController!.addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          _nextItem();
        }
      });

      _videoController!.play();

      _progressController!.forward();
    } else {
      final itemKey = '${_userIndex}_$_itemIndex';
      _imageReadyMap[itemKey] = false;

      final duration = Duration(seconds: item.duration.clamp(3, 10));
      _progressController = AnimationController(
        vsync: this,
        duration: duration,
      );
      _progressController!.addStatusListener((status) {
        if (status == AnimationStatus.completed) _nextItem();
      });

      // Pre-cache image then start timer
      precacheImage(NetworkImage(item.mediaUrl), context)
          .then((_) {
            if (mounted &&
                _progressController != null &&
                !(_progressController!.isAnimating)) {
              _progressController!.forward();
            }
          })
          .catchError((_) {
            // If precache fails, start anyway
            if (mounted && _progressController != null) {
              _progressController!.forward();
            }
          });
    }

    if (mounted) setState(() {});
  }

  void _cleanup() {
    _progressController?.stop();
    _progressController?.removeStatusListener((_) {});
    _progressController?.dispose();
    _progressController = null;
    _imageTimer?.cancel();
    _videoController?.removeListener(_onVideoProgress);
    _videoController?.pause();
    _videoController?.dispose();
    _videoController = null;
  }

  void _onVideoProgress() {
    if (_videoController == null) return;
    if (_videoController!.value.position >= _videoController!.value.duration) {
      _nextItem();
    }
  }

  void _nextItem() {
    final items = _currentUserStory.activeItems;
    if (_itemIndex < items.length - 1) {
      setState(() => _itemIndex++);
      _showStory();
    } else {
      _nextUser();
    }
  }

  void _prevItem() {
    if (_itemIndex > 0) {
      setState(() => _itemIndex--);
      _showStory();
    } else if (_userIndex > 0) {
      setState(() {
        _userIndex--;
        _itemIndex = widget.stories[_userIndex].activeItems.length - 1;
      });
      _showStory();
    }
  }

  void _prevUser() {
    if (_userIndex > 0) {
      setState(() {
        _userIndex--;
        _itemIndex = 0;
      });
      _showStory();
    }
  }

  void _nextUser() {
    if (_userIndex < widget.stories.length - 1) {
      setState(() {
        _userIndex++;
        _itemIndex = _findFirstUnviewedIndex(_userIndex);  // ← first unwatched
      });
      _showStory();
    } else {
      Navigator.pop(context);
    }
  }

  void _pauseStory() {
    _progressController?.stop();
    _videoController?.pause();
  }

  void _resumeStory() {
    _progressController?.forward();
    _videoController?.play();
  }

  Future<void> _deleteStory(StoryItemModel item) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Story'),
        content: const Text('Delete this story item?'),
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
    if (confirm != true) return;

    await _storyService.deleteStoryItem(
      userId: _currentUid,
      storyItemId: item.id,
      mediaUrl: item.mediaUrl,
      thumbnailUrl: item.thumbnailUrl,
    );

    final items = _currentUserStory.activeItems;
    if (items.length <= 1) {
      // ignore: use_build_context_synchronously
      Navigator.pop(context);
    } else {
      _nextItem();
    }
  }

  @override
  void dispose() {
    _cleanup();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_userIndex >= widget.stories.length) return const SizedBox.shrink();

    final story = _currentUserStory;
    final items = story.activeItems;
    if (items.isEmpty) return const SizedBox.shrink();

    final item = items[_itemIndex];
    final user = widget.usersMap[story.userId];
    final isOwnStory = story.userId == _currentUid;

    return Scaffold(
      backgroundColor: Colors.black,
      body: _StoryGestureHandler(
        onTapLeft: _prevItem,
        onTapRight: _nextItem,
        onSwipeLeft: _nextUser,
        // swipe left = next user
        onSwipeRight: _prevUser,
        // swipe right = prev user
        onLongPressStart: (_) => _pauseStory(),
        onLongPressEnd: (_) => _resumeStory(),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // ── Media ──────────────────────────────────────────────────
            if (item.mediaType == StoryMediaType.video &&
                _videoController?.value.isInitialized == true)
              Center(
                child: AspectRatio(
                  aspectRatio: _videoController!.value.aspectRatio,
                  child: VideoPlayer(_videoController!),
                ),
              )
            else if (item.mediaType == StoryMediaType.image)
              _StoryImageWidget(
                key: ValueKey('story_img_${_userIndex}_$_itemIndex'),
                imageUrl: item.mediaUrl,
                onLoaded: () {
                  final itemKey = '${_userIndex}_$_itemIndex';
                  if (_imageReadyMap[itemKey] == false &&
                      mounted &&
                      _progressController != null &&
                      !_progressController!.isAnimating) {
                    _imageReadyMap[itemKey] = true;
                    _progressController!.forward();
                  }
                },
                onError: () {
                  if (mounted &&
                      _progressController != null &&
                      !_progressController!.isAnimating) {
                    _progressController!.forward();
                  }
                },
              )
            else
              const Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),

            // ── Progress bars ──────────────────────────────────────────
            Positioned(
              top: MediaQuery.of(context).padding.top + 8,
              left: 8,
              right: 8,
              child: Row(
                children: List.generate(items.length, (i) {
                  return Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: _StoryProgressBar(
                        isActive: i == _itemIndex,
                        isCompleted: i < _itemIndex,
                        animation: i == _itemIndex ? _progressController : null,
                      ),
                    ),
                  );
                }),
              ),
            ),

            // ── User info header ───────────────────────────────────────
            Positioned(
              top: MediaQuery.of(context).padding.top + 24,
              left: 12,
              right: 12,
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 20,
                    backgroundColor: AppColors.primary.withValues(alpha: 0.3),
                    backgroundImage: (user?.profilePic.isNotEmpty ?? false)
                        ? CachedNetworkImageProvider(user!.profilePic)
                        : null,
                    child: (user?.profilePic.isEmpty ?? true)
                        ? Text(
                            user?.name.isNotEmpty == true
                                ? user!.name[0].toUpperCase()
                                : '?',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                          )
                        : null,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isOwnStory ? 'Your Story' : (user?.name ?? ''),
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                          ),
                        ),
                        Text(
                          _timeAgo(item.createdAt),
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (isOwnStory)
                    PopupMenuButton<String>(
                      icon: const Icon(Icons.more_vert, color: Colors.white),
                      onSelected: (val) {
                        if (val == 'delete') _deleteStory(item);
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: 'delete',
                          child: Row(
                            children: [
                              Icon(
                                Icons.delete_outline,
                                color: AppColors.error,
                              ),
                              SizedBox(width: 8),
                              Text(
                                'Delete',
                                style: TextStyle(color: AppColors.error),
                              ),
                            ],
                          ),
                        ),
                      ],
                    )
                  else
                    const SizedBox(width: 48),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),

            // ── Viewers count (own story only) ─────────────────────────
            if (isOwnStory)
              Positioned(
                bottom: MediaQuery.of(context).padding.bottom + 24,
                left: 16,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.remove_red_eye_outlined,
                        color: Colors.white70,
                        size: 18,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${item.viewedBy.length} viewer${item.viewedBy.length != 1 ? 's' : ''}',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _timeAgo(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return DateFormat('MMM d').format(dt);
  }
}

// ── Progress bar widget ───────────────────────────────────────────────────────
// In _StoryViewerScreenState, replace the _StoryProgressBar class at bottom of file:

class _StoryProgressBar extends StatelessWidget {
  final bool isActive;
  final bool isCompleted;
  final Animation<double>? animation; // ← use Animation not Controller

  const _StoryProgressBar({
    required this.isActive,
    required this.isCompleted,
    this.animation,
  });

  @override
  Widget build(BuildContext context) {
    if (isCompleted) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: const LinearProgressIndicator(
          value: 1.0,
          backgroundColor: Colors.transparent,
          valueColor: AlwaysStoppedAnimation(Colors.white),
          minHeight: 3,
        ),
      );
    }

    if (isActive && animation != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: AnimatedBuilder(
          animation: animation!,
          builder: (_, _) => LinearProgressIndicator(
            value: animation!.value,
            backgroundColor: Colors.white.withValues(alpha: 0.35),
            valueColor: const AlwaysStoppedAnimation(Colors.white),
            minHeight: 3,
          ),
        ),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: LinearProgressIndicator(
        value: 0,
        backgroundColor: Colors.white.withValues(alpha: 0.35),
        valueColor: const AlwaysStoppedAnimation(Colors.white),
        minHeight: 3,
      ),
    );
  }
}

class _StoryGestureHandler extends StatefulWidget {
  final Widget child;
  final VoidCallback onTapLeft;
  final VoidCallback onTapRight;
  final VoidCallback onSwipeLeft;
  final VoidCallback onSwipeRight;
  final GestureLongPressStartCallback onLongPressStart;
  final GestureLongPressEndCallback onLongPressEnd;

  const _StoryGestureHandler({
    required this.child,
    required this.onTapLeft,
    required this.onTapRight,
    required this.onSwipeLeft,
    required this.onSwipeRight,
    required this.onLongPressStart,
    required this.onLongPressEnd,
  });

  @override
  State<_StoryGestureHandler> createState() => _StoryGestureHandlerState();
}

class _StoryGestureHandlerState extends State<_StoryGestureHandler> {
  double _dragStartX = 0;

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;

    return GestureDetector(
      // ── Long press anywhere ────────────────────────────────────────
      onLongPressStart: widget.onLongPressStart,
      onLongPressEnd: widget.onLongPressEnd,

      // ── Swipe detection ────────────────────────────────────────────
      onHorizontalDragStart: (details) {
        _dragStartX = details.globalPosition.dx;
      },
      onHorizontalDragEnd: (details) {
        final diff = details.globalPosition.dx - _dragStartX;
        const threshold = 80.0;
        if (diff > threshold) {
          widget.onSwipeRight(); // swipe right = prev user
        } else if (diff < -threshold) {
          widget.onSwipeLeft(); // swipe left = next user
        }
      },

      // ── Tap left / right ──────────────────────────────────────────
      onTapUp: (details) {
        final x = details.localPosition.dx;
        if (x < screenWidth / 2.5) {
          widget.onTapLeft();
        } else {
          widget.onTapRight();
        }
      },

      child: widget.child,
    );
  }
}

class _StoryImageWidget extends StatefulWidget {
  final String imageUrl;
  final VoidCallback onLoaded;
  final VoidCallback onError;

  const _StoryImageWidget({
    super.key,
    required this.imageUrl,
    required this.onLoaded,
    required this.onError,
  });

  @override
  State<_StoryImageWidget> createState() => _StoryImageWidgetState();
}

class _StoryImageWidgetState extends State<_StoryImageWidget> {
  bool _loading = true;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.network(
          widget.imageUrl,
          fit: BoxFit.contain,
          width: double.infinity,
          height: double.infinity,
          loadingBuilder: (context, child, loadingProgress) {
            if (loadingProgress == null) {
              // Fully loaded
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _loading) {
                  setState(() => _loading = false);
                  widget.onLoaded();
                }
              });
              return child;
            }
            return const SizedBox.shrink(); // show spinner below
          },
          errorBuilder: (_, _, _) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              widget.onError();
            });
            return const Center(
              child: Icon(Icons.broken_image, color: Colors.white54, size: 64),
            );
          },
        ),

        // Loading spinner (only while loading)
        if (_loading)
          const Center(
            child: CircularProgressIndicator(color: Colors.white),
          ),
      ],
    );
  }
}