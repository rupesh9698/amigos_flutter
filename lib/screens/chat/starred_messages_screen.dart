import 'package:amigos/config/cache_config.dart';
import 'package:amigos/widgets/chat/image_preview_dialog.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import '../../config/app_colors.dart';
import '../../config/app_routes.dart';
import '../../models/message_model.dart';
import '../../models/starred_message_model.dart';
import '../../services/encryption_service.dart';
import '../../services/firestore_service.dart';
import '../call/video_player_screen.dart';

class StarredMessagesScreen extends StatelessWidget {
  const StarredMessagesScreen({super.key});

  void _navigateToChat(
      BuildContext context,
      StarredMessageModel item,
      String currentUid,
      ) {
    if (item.isGroup) {
      Navigator.pushNamedAndRemoveUntil(
        context,
        AppRoutes.groupChat,
            (route) => route.isFirst,
        arguments: {
          'groupId': item.chatId,
          'scrollToMessageId': item.messageId,  // ← ADD
        },
      );
    } else {
      final uids = item.chatId.split('_');
      final otherUid = uids.firstWhere(
            (uid) => uid != currentUid,
        orElse: () => uids.first,
      );
      Navigator.pushNamedAndRemoveUntil(
        context,
        AppRoutes.chat,
            (route) => route.isFirst,
        arguments: {
          'otherUid': otherUid,
          'scrollToMessageId': item.messageId,  // ← ADD
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentUid = FirebaseAuth.instance.currentUser!.uid;
    final firestoreService = FirestoreService();

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: const Text('Starred Messages')),
      body: StreamBuilder<List<StarredMessageModel>>(
        stream: firestoreService.streamStarredMessages(currentUid),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          final starred = snap.data ?? [];

          if (starred.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.star_border,
                    size: 72,
                    color: AppColors.textSecondary.withValues(alpha: 0.4),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'No Starred Messages',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Long press a message and tap\nthe star to save it here.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                ],
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: starred.length,
            separatorBuilder: (_, _) => const Divider(height: 1, indent: 16),
            itemBuilder: (context, index) {
              final item = starred[index];
              final isSentByMe = item.senderId == currentUid;

              // Derive chat key for decryption
              String chatKey;
              if (item.isGroup) {
                chatKey = firestoreService.getGroupEncryptionKey(item.chatId);
              } else {
                // chatId is sorted uid1_uid2
                final uids = item.chatId.split('_');
                chatKey = uids.length == 2
                    ? EncryptionService.deriveChatKey(uids[0], uids[1])
                    : item.chatId;
              }

              String contentPreview;
              if (item.type == MessageType.text) {
                contentPreview = EncryptionService.decrypt(
                  item.content,
                  chatKey,
                );
              } else if (item.type == MessageType.gif) {
                contentPreview = '🎞 GIF';
              } else {
                contentPreview = '📷 Photo';
              }

              return InkWell(
                onTap: () {
                  if (item.type == MessageType.video && item.imageUrl != null) {
                    // Open video player directly
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) =>
                            VideoPlayerScreen(videoUrl: item.imageUrl!),
                      ),
                    );
                  } else if ((item.type == MessageType.image ||
                          item.type == MessageType.gif) &&
                      item.imageUrl != null) {
                    // Open image preview directly
                    Navigator.of(context).push(
                      PageRouteBuilder(
                        opaque: true,
                        barrierColor: Colors.black,
                        pageBuilder: (_, _, _) => ImagePreviewDialog(
                          imageUrl: item.imageUrl!,
                          isGif: item.type == MessageType.gif,
                        ),
                      ),
                    );
                  } else if (item.type == MessageType.text) {
                    // Navigate to the specific chat and scroll to message
                    _navigateToChat(context, item, currentUid);
                  }
                },
                onLongPress: () async {
                  final confirm = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Unstar Message'),
                      content: const Text('Remove this message from starred?'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Cancel'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text(
                            'Unstar',
                            style: TextStyle(color: AppColors.error),
                          ),
                        ),
                      ],
                    ),
                  );
                  if (confirm == true) {
                    await firestoreService.unstarMessage(
                      userId: currentUid,
                      messageId: item.messageId,
                    );
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Star icon
                      const Icon(Icons.star, color: Colors.amber, size: 20),
                      const SizedBox(width: 12),

                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Chat name + time
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    item.chatName,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                      color: AppColors.textPrimary,
                                    ),
                                  ),
                                ),
                                Text(
                                  DateFormat(
                                    'MMM d, h:mm a',
                                  ).format(item.originalTimestamp),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),

                            // Message preview
                            if (item.type == MessageType.text)
                              Text(
                                contentPreview,
                                style: const TextStyle(
                                  fontSize: 14,
                                  color: AppColors.textPrimary,
                                ),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                              )
                            else if (item.type == MessageType.video)
                              GestureDetector(
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => VideoPlayerScreen(
                                      videoUrl: item.imageUrl!,
                                    ),
                                  ),
                                ),
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(8),
                                      child:
                                          item.content.isNotEmpty &&
                                              item.content.startsWith('http')
                                          ? CachedNetworkImage(
                                              imageUrl: item.content,
                                              cacheManager:
                                                  AmigosImageCacheManager
                                                      .instance,
                                              height: 120,
                                              width: 120,
                                              fit: BoxFit.cover,
                                            )
                                          : Container(
                                              height: 120,
                                              width: 120,
                                              color: Colors.black45,
                                              child: const Icon(
                                                Icons.videocam,
                                                color: Colors.white54,
                                                size: 40,
                                              ),
                                            ),
                                    ),
                                    Container(
                                      width: 36,
                                      height: 36,
                                      decoration: BoxDecoration(
                                        color: Colors.black.withValues(
                                          alpha: 0.6,
                                        ),
                                        shape: BoxShape.circle,
                                      ),
                                      child: const Icon(
                                        Icons.play_arrow,
                                        color: Colors.white,
                                        size: 22,
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else if (item.imageUrl != null)
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: item.type == MessageType.gif
                                      ? Image.network(
                                    item.imageUrl!,
                                    height: 120, width: 120, fit: BoxFit.cover,
                                    gaplessPlayback: true,
                                    errorBuilder: (_, _, _) => _DeletedMediaPlaceholder(),
                                  )
                                      : CachedNetworkImage(
                                    imageUrl: item.imageUrl!,
                                    cacheManager: AmigosImageCacheManager.instance,
                                    height: 120, width: 120, fit: BoxFit.cover,
                                    errorWidget: (_, _, _) => _DeletedMediaPlaceholder(),
                                  ),
                                ),
                            const SizedBox(height: 4),
                            Text(
                              isSentByMe ? 'You' : item.chatName,
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _DeletedMediaPlaceholder extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      width: 120, height: 120,
      decoration: BoxDecoration(
        color: Colors.grey.shade200,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.hide_image_outlined,
              color: Colors.grey.shade400, size: 32),
          const SizedBox(height: 4),
          Text('Deleted',
              style: TextStyle(
                  fontSize: 11, color: Colors.grey.shade500)),
        ],
      ),
    );
  }
}