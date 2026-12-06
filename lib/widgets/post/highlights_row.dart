import '../../services/secure_media.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../screens/post/story_viewer_screen.dart';
import '../../services/story_service.dart';
import '../common/animations.dart';

/// Story highlights on a profile: round covers that play their stories.
/// Hidden when there are none. The owner can long-press one to delete it.
class HighlightsRow extends StatelessWidget {
  final String uid;
  const HighlightsRow({super.key, required this.uid});

  bool get _mine => uid == FirebaseAuth.instance.currentUser?.uid;

  Future<void> _open(BuildContext context, Highlight h) async {
    final stories = await StoryService.instance.byIds(h.storyIds);
    if (!context.mounted) return;
    if (stories.isEmpty) {
      showAppSnack(context, 'This highlight has no stories left.'.tr);
      return;
    }
    await StoryViewerScreen.open(context, [StoryGroup(uid, stories)]);
  }

  Future<void> _delete(BuildContext context, Highlight h) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Delete highlight?'.tr),
        content: Text(
          'The stories stay on your profile; only this highlight is removed.'
              .tr,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text('Delete'.tr, style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (ok == true) await StoryService.instance.deleteHighlight(h.id);
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Highlight>>(
      stream: StoryService.instance.highlightsOf(uid),
      builder: (context, snap) {
        final list = snap.data ?? const <Highlight>[];
        if (list.isEmpty) return const SizedBox.shrink();
        return SizedBox(
          height: 104,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            itemCount: list.length,
            separatorBuilder: (_, _) => const SizedBox(width: 14),
            itemBuilder: (context, i) {
              final h = list[i];
              return GestureDetector(
                onTap: () => _open(context, h),
                onLongPress: _mine ? () => _delete(context, h) : null,
                child: SizedBox(
                  width: 66,
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(2.5),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: AppColors.divider,
                            width: 2,
                          ),
                        ),
                        child: CircleAvatar(
                          radius: 27,
                          backgroundColor: AppColors.primary.withValues(
                            alpha: 0.12,
                          ),
                          child: h.cover.isEmpty
                              ? Icon(
                                  Icons.auto_stories_rounded,
                                  color: AppColors.primary,
                                )
                              : ClipOval(
                                  child: RetryingSecureImage(
                                    ref: h.cover,
                                    story: true,
                                    width: 54,
                                    height: 54,
                                    decodeWidth: 162,
                                    placeholder: const SizedBox(
                                      width: 54,
                                      height: 54,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        h.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}
