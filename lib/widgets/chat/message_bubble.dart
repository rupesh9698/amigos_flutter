import 'package:amigos/config/cache_config.dart';
import 'package:amigos/widgets/chat/image_preview_dialog.dart';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../config/app_colors.dart';
import '../../models/message_model.dart';
import '../../services/encryption_service.dart';
import '../../screens/call/video_player_screen.dart';

class MessageBubble extends StatelessWidget {
  final MessageModel message;
  final bool isSent; // true = current user sent this
  final String chatKey; // AES key for decryption
  final BuildContext bubbleContext;
  final bool showTime; // show timestamp below bubble
  final bool showSenderName;
  final String? senderName;
  final bool isStarred;
  final String? thumbnailUrl;

  const MessageBubble({
    super.key,
    required this.message,
    required this.isSent,
    required this.chatKey,
    required this.bubbleContext,
    this.showTime = false,
    this.showSenderName = false,
    this.senderName,
    this.isStarred = false,
    this.thumbnailUrl,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        top: 2,
        bottom: showTime ? 0 : 2,
        left: isSent ? 60 : 12,
        right: isSent ? 12 : 60,
      ),
      child: Column(
        crossAxisAlignment: isSent
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          // ── Bubble ────────────────────────────────────────────────────────
          Container(
            decoration: BoxDecoration(
              color: isSent
                  ? AppColors.chatBubbleSent
                  : AppColors.chatBubbleReceived,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(16),
                topRight: const Radius.circular(16),
                bottomLeft: Radius.circular(isSent ? 16 : 4),
                bottomRight: Radius.circular(isSent ? 4 : 16),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.06),
                  blurRadius: 4,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(16),
                topRight: const Radius.circular(16),
                bottomLeft: Radius.circular(isSent ? 16 : 4),
                bottomRight: Radius.circular(isSent ? 4 : 16),
              ),
              child: _buildContent(),
            ),
          ),

          // ── Timestamp + read receipt ───────────────────────────────────
          if (isStarred || showTime)
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Star indicator
                  if (isStarred)
                    const Padding(
                      padding: EdgeInsets.only(right: 4),
                      child: Icon(Icons.star, size: 11, color: Colors.amber),
                    ),
                  if (showTime)
                    Text(
                      DateFormat('h:mm a').format(message.timestamp),
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  if (showTime && isSent) ...[
                    const SizedBox(width: 3),
                    Icon(
                      message.isRead ? Icons.done_all : Icons.done,
                      size: 14,
                      color: message.isRead
                          ? AppColors.primary
                          : AppColors.textSecondary,
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildContent() {
    switch (message.type) {
      case MessageType.image:
        return _buildImageContent(isGif: false);
      case MessageType.gif:
        return _buildImageContent(isGif: true);
      case MessageType.video:
        return _buildVideoContent();
      case MessageType.sticker:
        return _buildImageContent(isGif: false);
      case MessageType.text:
        return _buildTextContent();
    }
  }

  Widget _buildTextContent() {
    final decrypted = EncryptionService.decrypt(message.content, chatKey);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Sender name (group chats)
          if (showSenderName)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                senderName ?? '...',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: _senderColor(message.senderId),
                ),
              ),
            ),

          // Reply quote
          if (message.hasReply)
            _ReplyQuote(
              replyToContent: message.replyToContent!,
              replyToSenderId: message.replyToSenderId,
              replyToType: message.replyToType,
              chatKey: chatKey,
              isSent: isSent,
            ),

          // Message text with link detection
          _buildTextWithLinks(decrypted),
        ],
      ),
    );
  }

  // Consistent color per sender
  Color _senderColor(String uid) {
    final colors = [
      Colors.red.shade400,
      Colors.green.shade600,
      Colors.blue.shade600,
      Colors.orange.shade600,
      Colors.purple.shade400,
      Colors.teal.shade600,
    ];
    return colors[uid.hashCode.abs() % colors.length];
  }

  Widget _buildTextWithLinks(String text) {
    // Regex to detect URLs
    final urlRegex = RegExp(r'(https?://[^\s]+)', caseSensitive: false);

    final matches = urlRegex.allMatches(text);

    if (matches.isEmpty) {
      return Text(
        text,
        style: TextStyle(
          fontSize: 15,
          color: isSent ? Colors.white : AppColors.textPrimary,
          height: 1.3,
        ),
      );
    }

    // Build spans with clickable URLs
    final spans = <InlineSpan>[];
    int lastEnd = 0;

    for (final match in matches) {
      // Text before URL
      if (match.start > lastEnd) {
        spans.add(
          TextSpan(
            text: text.substring(lastEnd, match.start),
            style: TextStyle(
              fontSize: 15,
              color: isSent ? Colors.white : AppColors.textPrimary,
              height: 1.3,
            ),
          ),
        );
      }

      // URL span
      final url = match.group(0)!;
      spans.add(
        WidgetSpan(
          child: GestureDetector(
            onTap: () => _launchUrl(url),
            child: Text(
              url,
              style: TextStyle(
                fontSize: 15,
                color: isSent ? Colors.lightBlueAccent : Colors.blue.shade700,
                decoration: TextDecoration.underline,
                decorationColor: isSent
                    ? Colors.lightBlueAccent
                    : Colors.blue.shade700,
                height: 1.3,
              ),
            ),
          ),
        ),
      );

      lastEnd = match.end;
    }

    // Remaining text after last URL
    if (lastEnd < text.length) {
      spans.add(
        TextSpan(
          text: text.substring(lastEnd),
          style: TextStyle(
            fontSize: 15,
            color: isSent ? Colors.white : AppColors.textPrimary,
            height: 1.3,
          ),
        ),
      );
    }

    return RichText(text: TextSpan(children: spans));
  }

  Future<void> _launchUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (bubbleContext.mounted) {
        ScaffoldMessenger.of(
          bubbleContext,
        ).showSnackBar(const SnackBar(content: Text('Could not open link')));
      }
    }
  }

  Widget _buildImageContent({required bool isGif}) {
    final url = message.imageUrl ?? '';

    return GestureDetector(
      onTap: _previewImage,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 220, maxHeight: 280),
        child: ClipRRect(
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(isSent ? 16 : 4),
            bottomRight: Radius.circular(isSent ? 4 : 16),
          ),
          child: isGif
              ? Image.network(
                  url,
                  fit: BoxFit.cover,
                  width: 220,
                  // Image.network natively plays GIFs
                  gaplessPlayback: true,
                  loadingBuilder: (_, child, progress) {
                    if (progress == null) return child;
                    return Container(
                      width: 220,
                      height: 160,
                      color: AppColors.divider.withValues(alpha: 0.3),
                      child: const Center(child: CircularProgressIndicator()),
                    );
                  },
                )
              : CachedNetworkImage(
                  imageUrl: url,
                  cacheManager: AmigosImageCacheManager.instance,
                  fit: BoxFit.cover,
                  placeholder: (_, _) => Container(
                    width: 220,
                    height: 200,
                    color: AppColors.divider.withValues(alpha: 0.3),
                    child: const Center(child: CircularProgressIndicator()),
                  ),
                  errorWidget: (_, _, _) => Container(
                    width: 220,
                    height: 200,
                    color: AppColors.divider.withValues(alpha: 0.3),
                    child: const Icon(Icons.broken_image, size: 40),
                  ),
                ),
        ),
      ),
    );
  }

  void _previewImage() {
    Navigator.of(bubbleContext).push(
      PageRouteBuilder(
        opaque: true,
        barrierColor: Colors.black,
        pageBuilder: (_, _, _) => ImagePreviewDialog(
          imageUrl: message.imageUrl ?? '',
          isGif: message.type == MessageType.gif,
        ),
        transitionsBuilder: (_, animation, _, child) {
          return FadeTransition(opacity: animation, child: child);
        },
      ),
    );
  }

  Widget _buildVideoContent() {
    final thumb = thumbnailUrl ?? message.thumbnailUrl;

    return GestureDetector(
      onTap: _previewVideo,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 220, maxHeight: 280),
        child: ClipRRect(
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(isSent ? 16 : 4),
            bottomRight: Radius.circular(isSent ? 4 : 16),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Thumbnail
              if (thumb != null && thumb.isNotEmpty)
                CachedNetworkImage(
                  imageUrl: thumb,
                  cacheManager: AmigosImageCacheManager.instance,
                  width: 220,
                  height: 180,
                  fit: BoxFit.cover,
                  placeholder: (_, _) => Container(
                    width: 220,
                    height: 180,
                    color: Colors.black45,
                    child: const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    ),
                  ),
                  errorWidget: (_, _, _) =>
                      Container(width: 220, height: 180, color: Colors.black45),
                )
              else
                Container(width: 220, height: 180, color: Colors.black54),

              // Play icon overlay
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.6),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.play_arrow,
                  color: Colors.white,
                  size: 32,
                ),
              ),

              // Video label at bottom
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  color: Colors.black.withValues(alpha: 0.4),
                  child: const Row(
                    children: [
                      Icon(Icons.videocam, color: Colors.white, size: 14),
                      SizedBox(width: 4),
                      Text(
                        'Video',
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _previewVideo() {
    Navigator.of(bubbleContext).push(
      PageRouteBuilder(
        opaque: true,
        barrierColor: Colors.black,
        pageBuilder: (_, _, _) =>
            VideoPlayerScreen(videoUrl: message.imageUrl ?? ''),
        transitionsBuilder: (_, animation, _, child) {
          return FadeTransition(opacity: animation, child: child);
        },
      ),
    );
  }
}

class _ReplyQuote extends StatelessWidget {
  final String replyToContent; // encrypted
  final String? replyToSenderId;
  final MessageType? replyToType;
  final String chatKey;
  final bool isSent;

  const _ReplyQuote({
    required this.replyToContent,
    required this.chatKey,
    required this.isSent,
    this.replyToSenderId,
    this.replyToType,
  });

  @override
  Widget build(BuildContext context) {
    Widget content;

    if (replyToType == MessageType.gif) {
      content = const Text(
        '🎞 GIF',
        style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic),
      );
    } else if (replyToType == MessageType.video) {
      content = const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.videocam, size: 14, color: AppColors.textSecondary),
          SizedBox(width: 4),
          Text(
            'Video',
            style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic),
          ),
        ],
      );
    } else if (replyToType == MessageType.image ||
        replyToType == MessageType.sticker) {
      content = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Show small thumbnail if content is a URL
          if (replyToContent.startsWith('http'))
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: CachedNetworkImage(
                imageUrl: replyToContent,
                cacheManager: AmigosImageCacheManager.instance,
                width: 40,
                height: 40,
                fit: BoxFit.cover,
              ),
            )
          else
            const Icon(Icons.image, size: 14, color: AppColors.textSecondary),
          const SizedBox(width: 4),
          const Text(
            'Photo',
            style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic),
          ),
        ],
      );
    } else {
      // Text
      String preview = EncryptionService.decrypt(replyToContent, chatKey);
      if (preview.length > 60) preview = '${preview.substring(0, 60)}...';
      content = Text(
        preview,
        style: TextStyle(
          fontSize: 12,
          color: isSent
              ? Colors.white.withValues(alpha: 0.85)
              : AppColors.textSecondary,
          fontStyle: FontStyle.italic,
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: isSent
            ? Colors.white.withValues(alpha: 0.2)
            : AppColors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border(
          left: BorderSide(
            color: isSent
                ? Colors.white.withValues(alpha: 0.7)
                : AppColors.primary,
            width: 3,
          ),
        ),
      ),
      child: content,
    );
  }
}
