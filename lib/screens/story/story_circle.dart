import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../config/app_colors.dart';
import '../../models/story_model.dart';
import '../../models/user_model.dart';

class StoryCircle extends StatelessWidget {
  final StoryModel? story;
  final UserModel? user;
  final bool isOwn;
  final bool isAddButton;
  final VoidCallback onViewTap; // opens story viewer
  final VoidCallback onAddTap; // opens add story screen
  final String currentUid;

  const StoryCircle({
    super.key,
    this.story,
    this.user,
    this.isOwn = false,
    this.isAddButton = false,
    required this.onViewTap,
    required this.onAddTap,
    required this.currentUid,
  });

  @override
  Widget build(BuildContext context) {
    final hasStory = story?.hasActiveStories ?? false;
    final allViewed = story?.allViewedBy(currentUid) ?? false;
    final showGradient = hasStory && !allViewed;
    final showGrey = hasStory && allViewed;

    const unviewedGradient = LinearGradient(
      colors: [Color(0xFFE040FB), Color(0xFFFF6D00)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    );

    const badgeThreshold = 46.0;

    return GestureDetector(
      onTapDown: (details) {
        final x = details.localPosition.dx;
        final y = details.localPosition.dy;
        final tappedBadge =
            isAddButton && x > badgeThreshold && y > badgeThreshold;

        if (tappedBadge) {
          onAddTap();
        } else if (hasStory) {
          onViewTap();
        } else {
          onAddTap();
        }
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 72,
            height: 72,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // ── Gradient / grey ring (outer circle) ─────────────────
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    // ← KEY: never set both gradient and color
                    gradient: showGradient ? unviewedGradient : null,
                    color: showGradient
                        ? null // gradient handles it
                        : (showGrey
                              ? Colors.grey.shade400
                              : Colors.transparent),
                    border: !hasStory
                        ? Border.all(color: AppColors.divider, width: 1.5)
                        : null,
                  ),
                ),

                // ── White gap ────────────────────────────────────────────
                if (hasStory)
                  Container(
                    width: 66, // 72 - 3px on each side
                    height: 66,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white,
                    ),
                  ),

                // ── Avatar ────────────────────────────────────────────────
                Container(
                  width: 60, // inside white gap
                  height: 60,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.primary.withValues(alpha: 0.15),
                    image: (user?.profilePic.isNotEmpty ?? false)
                        ? DecorationImage(
                            image: CachedNetworkImageProvider(user!.profilePic),
                            fit: BoxFit.cover,
                          )
                        : null,
                  ),
                  child: (user?.profilePic.isEmpty ?? true)
                      ? Center(
                          child: Text(
                            user?.name.isNotEmpty == true
                                ? user!.name[0].toUpperCase()
                                : (isOwn ? 'Y' : '?'),
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 22,
                              color: AppColors.primary,
                            ),
                          ),
                        )
                      : null,
                ),

                // ── Add badge ──────────────────────────────────────────────
                if (isAddButton)
                  Positioned(
                    bottom: 2,
                    right: 2,
                    child: IgnorePointer(
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: AppColors.primary,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2),
                        ),
                        child: const Icon(
                          Icons.add,
                          color: Colors.white,
                          size: 14,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            width: 72,
            child: Text(
              isOwn ? 'Your story' : (user?.name ?? ''),
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textPrimary,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }
}
