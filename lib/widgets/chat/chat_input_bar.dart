import 'package:flutter/material.dart';
import '../../config/app_colors.dart';
import '../../models/message_model.dart';
import '../../services/encryption_service.dart';

class ChatInputBar extends StatefulWidget {
  final Function(String text) onSendText;
  final VoidCallback onImageTap;
  final bool isEnabled;
  final Function(KeyboardInsertedContent data)? onKeyboardMediaInserted;
  final Function(String url)? onMediaUrlDetected;

  // Reply
  final MessageModel? replyMessage;
  final String? replyToName;
  final String chatKey;
  final VoidCallback? onCancelReply;

  const ChatInputBar({
    super.key,
    required this.onSendText,
    required this.onImageTap,
    required this.chatKey,
    this.isEnabled = true,
    this.onKeyboardMediaInserted,
    this.onMediaUrlDetected,
    this.replyMessage,
    this.replyToName,
    this.onCancelReply,
  });

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  final TextEditingController _controller = TextEditingController();
  bool _hasText = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      final hasText = _controller.text.trim().isNotEmpty;
      if (hasText != _hasText) setState(() => _hasText = hasText);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handleSend() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;

    if (_isMediaUrl(text) && widget.onMediaUrlDetected != null) {
      widget.onMediaUrlDetected!(text);
      _controller.clear();
      return;
    }

    widget.onSendText(text);
    _controller.clear();
  }

  bool _isMediaUrl(String text) {
    final lower = text.toLowerCase();
    if (text.contains(' ')) return false;
    if (!lower.startsWith('http')) return false;
    return lower.endsWith('.gif') ||
        lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.webp') ||
        lower.contains('tenor.com') ||
        lower.contains('giphy.com') ||
        lower.contains('media.tenor') ||
        lower.contains('i.giphy');
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // ── Reply Preview Banner ───────────────────────────────────────────
        if (widget.replyMessage != null)
          _ReplyPreviewBanner(
            message: widget.replyMessage!,
            replyToName: widget.replyToName ?? 'Unknown',
            chatKey: widget.chatKey,
            onCancel: widget.onCancelReply ?? () {},
          ),

        // ── Input Row ──────────────────────────────────────────────────────
        Container(
          padding: EdgeInsets.only(
            left: 8,
            right: 8,
            top: 8,
            bottom: MediaQuery.of(context).padding.bottom + 8,
          ),
          decoration: BoxDecoration(
            color: Colors.white,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.06),
                blurRadius: 8,
                offset: const Offset(0, -2),
              ),
            ],
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              // Attachment button
              IconButton(
                onPressed: widget.isEnabled ? widget.onImageTap : null,
                icon: const Icon(Icons.attach_file_rounded),
                color: AppColors.primary,
              ),

              // Text input
              Expanded(
                child: Container(
                  constraints: const BoxConstraints(maxHeight: 120),
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: AppColors.divider),
                  ),
                  child: TextField(
                    controller: _controller,
                    enabled: widget.isEnabled,
                    maxLines: null,
                    textCapitalization: TextCapitalization.sentences,
                    style: const TextStyle(
                      fontSize: 15,
                      color: AppColors.textPrimary,
                    ),
                    contentInsertionConfiguration:
                        ContentInsertionConfiguration(
                          allowedMimeTypes: const [
                            'image/gif',
                            'image/png',
                            'image/jpeg',
                            'image/webp',
                          ],
                          onContentInserted: (data) {
                            if (data.hasData) {
                              widget.onKeyboardMediaInserted?.call(data);
                            }
                          },
                        ),
                    decoration: const InputDecoration(
                      hintText: 'Type a message...',
                      hintStyle: TextStyle(color: AppColors.textSecondary),
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                    ),
                    onSubmitted: (_) => _handleSend(),
                  ),
                ),
              ),

              const SizedBox(width: 8),

              // Send button
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                child: Material(
                  color: _hasText ? AppColors.primary : AppColors.divider,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: _hasText && widget.isEnabled ? _handleSend : null,
                    child: const Padding(
                      padding: EdgeInsets.all(10),
                      child: Icon(
                        Icons.send_rounded,
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ── Reply Preview Banner ──────────────────────────────────────────────────────
class _ReplyPreviewBanner extends StatelessWidget {
  final MessageModel message;
  final String replyToName;
  final String chatKey;
  final VoidCallback onCancel;

  const _ReplyPreviewBanner({
    required this.message,
    required this.replyToName,
    required this.chatKey,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    String preview;
    if (message.type == MessageType.text) {
      preview = EncryptionService.decrypt(message.content, chatKey);
      if (preview.length > 80) preview = '${preview.substring(0, 80)}...';
    } else if (message.type == MessageType.gif) {
      preview = '🎞 GIF';
    } else {
      preview = '📷 Photo';
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: 0.06),
        border: Border(
          top: BorderSide(color: AppColors.divider.withValues(alpha: 0.5)),
        ),
      ),
      child: Row(
        children: [
          // Colored left bar
          Container(
            width: 3,
            height: 36,
            decoration: BoxDecoration(
              color: AppColors.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 10),

          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  replyToName,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  preview,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),

          // Cancel reply
          IconButton(
            onPressed: onCancel,
            icon: const Icon(
              Icons.close,
              size: 20,
              color: AppColors.textSecondary,
            ),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
          ),
        ],
      ),
    );
  }
}
