import 'package:amigos/l10n/l10n.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/app_colors.dart';
import '../../models/message_model.dart';
import '../../models/user_model.dart';
import '../common/animations.dart';

class ChatInputBar extends StatefulWidget {
  final Function(String text) onSendText;

  /// Long-press on Send: schedule the text instead.
  final Function(String text)? onScheduleText;
  final VoidCallback onImageTap;
  final bool isEnabled;
  final Function(KeyboardInsertedContent data)? onKeyboardMediaInserted;
  final Function(String url)? onMediaUrlDetected;

  /// Fires true when the user starts typing and false when they stop.
  final ValueChanged<bool>? onTypingChanged;

  /// Text to start with (the unsent draft of this chat).
  final String initialText;

  /// Fires (debounced) with the current text so it can be kept as a draft.
  final ValueChanged<String>? onDraftChanged;

  /// Settings → "Enter key sends": Enter sends instead of adding a new line.
  final bool enterToSend;

  /// Group members that can be @-mentioned (empty in 1:1 chats).
  final List<UserModel> mentionCandidates;

  /// Shown instead of the send button while the field is empty (voice
  /// message). Null hides it.
  final VoidCallback? onMicTap;

  // Reply
  final MessageModel? replyMessage;
  final String? replyToName;
  final VoidCallback? onCancelReply;

  const ChatInputBar({
    super.key,
    required this.onSendText,
    this.onScheduleText,
    required this.onImageTap,
    this.isEnabled = true,
    this.onKeyboardMediaInserted,
    this.onMediaUrlDetected,
    this.onTypingChanged,
    this.initialText = '',
    this.onDraftChanged,
    this.enterToSend = false,
    this.mentionCandidates = const [],
    this.onMicTap,
    this.replyMessage,
    this.replyToName,
    this.onCancelReply,
  });

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );
  final FocusNode _focusNode = FocusNode();
  late bool _hasText = widget.initialText.trim().isNotEmpty;
  bool _typing = false;
  Timer? _typingTimer;
  Timer? _draftTimer;

  /// The "@par" being typed right now (without the @), or null.
  String? _mentionQuery;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant ChatInputBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Picking a message to reply to should bring the keyboard up.
    if (widget.replyMessage != null &&
        oldWidget.replyMessage?.id != widget.replyMessage!.id) {
      _focusNode.requestFocus();
    }
  }

  void _onTextChanged() {
    final text = _controller.text;
    final hasText = text.trim().isNotEmpty;
    final mention = _currentMention();
    if (hasText != _hasText || mention != _mentionQuery) {
      setState(() {
        _hasText = hasText;
        _mentionQuery = mention;
      });
    }

    if (widget.onDraftChanged != null) {
      _draftTimer?.cancel();
      _draftTimer = Timer(
        const Duration(milliseconds: 500),
        () => widget.onDraftChanged?.call(_controller.text),
      );
    }

    if (widget.onTypingChanged == null) return;
    if (hasText) {
      if (!_typing) {
        _typing = true;
        widget.onTypingChanged!(true);
      }
      _typingTimer?.cancel();
      _typingTimer = Timer(const Duration(seconds: 4), _stopTyping);
    } else {
      _stopTyping();
    }
  }

  /// If the cursor sits right after "@something", returns that something.
  String? _currentMention() {
    if (widget.mentionCandidates.isEmpty) return null;
    final selection = _controller.selection;
    if (!selection.isValid || !selection.isCollapsed) return null;
    final before = _controller.text.substring(0, selection.baseOffset);
    final match = RegExp(r'(^|\s)@([a-zA-Z0-9._]*)$').firstMatch(before);
    return match?.group(2)?.toLowerCase();
  }

  void _insertMention(UserModel user) {
    final selection = _controller.selection;
    final text = _controller.text;
    final before = text.substring(0, selection.baseOffset);
    final at = before.lastIndexOf('@');
    if (at < 0) return;
    final inserted = '@${user.username} ';
    final next = before.substring(0, at) + inserted;
    _controller.value = TextEditingValue(
      text: next + text.substring(selection.baseOffset),
      selection: TextSelection.collapsed(offset: next.length),
    );
  }

  void _stopTyping() {
    _typingTimer?.cancel();
    if (_typing) {
      _typing = false;
      widget.onTypingChanged?.call(false);
    }
  }

  @override
  void dispose() {
    _typingTimer?.cancel();
    if (_draftTimer?.isActive ?? false) {
      _draftTimer!.cancel();
      widget.onDraftChanged?.call(_controller.text);
    }
    if (_typing) widget.onTypingChanged?.call(false);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _handleSchedule() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    HapticFeedback.mediumImpact();
    widget.onScheduleText!(text);
    _controller.clear();
    _draftTimer?.cancel();
    widget.onDraftChanged?.call('');
    _stopTyping();
  }

  void _handleSend() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    HapticFeedback.selectionClick();

    if (_isMediaUrl(text) && widget.onMediaUrlDetected != null) {
      widget.onMediaUrlDetected!(text);
    } else {
      widget.onSendText(text);
    }
    _controller.clear();
    _draftTimer?.cancel();
    widget.onDraftChanged?.call('');
    _stopTyping();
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
        lower.contains('klipy.com') ||
        lower.contains('giphy.com') ||
        lower.contains('media.tenor') ||
        lower.contains('i.giphy');
  }

  List<UserModel> get _mentionMatches {
    final query = _mentionQuery;
    if (query == null) return const [];
    return widget.mentionCandidates
        .where((u) => u.username.isNotEmpty && u.username.startsWith(query))
        .take(8)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final mentions = _mentionMatches;
    final showMic = !_hasText && widget.onMicTap != null;

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // ── @mention suggestions ─────────────────────────────────────
            AnimatedSize(
              duration: const Duration(milliseconds: 160),
              alignment: Alignment.bottomCenter,
              child: mentions.isEmpty
                  ? const SizedBox(width: double.infinity)
                  : SizedBox(
                      height: 52,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                        itemCount: mentions.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (context, i) {
                          final user = mentions[i];
                          return ActionChip(
                            avatar: AppAvatar(
                              imageUrl: user.profilePic,
                              name: user.name,
                              radius: 11,
                            ),
                            label: Text('@${user.username}'),
                            onPressed: () => _insertMention(user),
                          );
                        },
                      ),
                    ),
            ),

            // ── Reply preview slides in above the field ──────────────────
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              alignment: Alignment.bottomCenter,
              child: widget.replyMessage == null
                  ? const SizedBox(width: double.infinity)
                  : _ReplyPreviewBanner(
                      message: widget.replyMessage!,
                      replyToName: widget.replyToName ?? 'Unknown'.tr,
                      onCancel: widget.onCancelReply ?? () {},
                    ),
            ),

            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 8, 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    onPressed: widget.isEnabled ? widget.onImageTap : null,
                    icon: const Icon(Icons.add_circle_outline_rounded),
                    iconSize: 27,
                    color: AppColors.primary,
                    tooltip: 'Attach'.tr,
                  ),

                  Expanded(
                    child: Container(
                      constraints: const BoxConstraints(maxHeight: 130),
                      decoration: BoxDecoration(
                        color: AppColors.background,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: TextField(
                        controller: _controller,
                        focusNode: _focusNode,
                        enabled: widget.isEnabled,
                        maxLines: null,
                        // "Enter sends": a single-action keyboard whose Enter
                        // submits; otherwise Enter adds a new line.
                        keyboardType: widget.enterToSend
                            ? TextInputType.text
                            : TextInputType.multiline,
                        textInputAction: widget.enterToSend
                            ? TextInputAction.send
                            : TextInputAction.newline,
                        onSubmitted: widget.enterToSend
                            ? (_) {
                                _handleSend();
                                _focusNode.requestFocus();
                              }
                            : null,
                        textCapitalization: TextCapitalization.sentences,
                        style: TextStyle(
                          fontSize: 15.5,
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
                        decoration: InputDecoration(
                          hintText: 'Message'.tr,
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          disabledBorder: InputBorder.none,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 11,
                          ),
                        ),
                      ),
                    ),
                  ),

                  const SizedBox(width: 8),

                  // Send button (mic while the field is empty).
                  PressableScale(
                    onTap: !widget.isEnabled
                        ? null
                        : showMic
                        ? widget.onMicTap
                        : _hasText
                        ? _handleSend
                        : null,
                    onLongPress: _hasText && widget.onScheduleText != null
                        ? _handleSchedule
                        : null,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                      width: 46,
                      height: 46,
                      margin: const EdgeInsets.only(bottom: 1),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: _hasText || showMic
                            ? AppColors.brandGradient
                            : null,
                        color: _hasText || showMic ? null : AppColors.divider,
                      ),
                      child: PopSwitcher(
                        child: Icon(
                          showMic ? Icons.mic_rounded : Icons.send_rounded,
                          key: ValueKey(showMic),
                          color: Colors.white,
                          size: 22,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Reply Preview Banner ──────────────────────────────────────────────────────
class _ReplyPreviewBanner extends StatelessWidget {
  final MessageModel message;
  final String replyToName;
  final VoidCallback onCancel;

  const _ReplyPreviewBanner({
    required this.message,
    required this.replyToName,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 8, 10, 0),
      padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
      decoration: BoxDecoration(
        color: AppColors.surfaceTint,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 34,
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
                  'Replying to $replyToName',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  message.preview,
                  style: TextStyle(
                    fontSize: 13,
                    color: AppColors.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: onCancel,
            icon: const Icon(Icons.close_rounded, size: 20),
            color: AppColors.textSecondary,
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}
