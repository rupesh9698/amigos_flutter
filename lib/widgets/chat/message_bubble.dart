import '../common/phone_number.dart';
import 'shared_album_card.dart';
import '../../services/secure_media.dart';
import 'upload_overlay.dart';
import '../../config/app_routes.dart';
import 'package:amigos/l10n/l10n.dart';
import 'attachment_bubbles.dart';
import 'dart:io';

import 'package:amigos/config/cache_config.dart';
import 'package:amigos/widgets/chat/image_preview_dialog.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../config/app_colors.dart';
import '../../models/message_model.dart';
import '../../screens/call/video_player_screen.dart';
import '../../services/app_settings.dart';
import '../../services/chat_repository.dart';
import '../../services/deep_links.dart';
import '../../services/user_cache.dart';
import '../common/animations.dart';
import '../post/story_card.dart' show storyFont;

/// One chat bubble. Content is already plain text (it comes from the
/// on-device store), so building a bubble does no crypto work at all.
class MessageBubble extends StatelessWidget {
  final MessageModel message;
  final bool isSent; // true = current user sent this
  final BuildContext bubbleContext;
  final bool showSenderName;
  final String? senderName;

  /// Tick state for my own messages (computed from receipts by the screen).
  final MessageStatus status;

  /// Whether this bubble is the last of a run from the same sender (gets the
  /// little tail corner).
  final bool isLastInGroup;
  final VoidCallback? onReplyTap;
  final VoidCallback? onRetry;

  /// My own username, so "@me" can be highlighted.
  final String myUsername;

  /// My uid (to show which reaction is mine).
  final String myUid;

  /// Tapping a reaction chip (toggles that emoji for me).
  final ValueChanged<String>? onReactionTap;

  /// Voting in a poll (the full list of chosen option indexes).
  final ValueChanged<List<int>>? onVote;

  /// Checklist: {'c': 'check', 'k': key, 'v': done} or {'c': 'add'}.
  final ValueChanged<Map<String, dynamic>>? onChecklist;

  /// A shared album's card was tapped.
  final VoidCallback? onOpenAlbum;

  /// Opens a view-once photo / video (receiver only).
  final VoidCallback? onOpenViewOnce;

  /// Photos sent together: shown as one grid (oldest first). The bubble's
  /// own [message] is the newest of them.
  final List<MessageModel>? album;
  final ValueChanged<MessageModel>? onAlbumTap;

  /// Opens a photo / video in the chat's swipeable viewer.
  final ValueChanged<MessageModel>? onOpenMedia;

  /// Colour of this user's bubbles (the chat's theme), else the brand one.
  final Gradient? sentGradient;

  /// Colour of the other person's bubbles (the chat's theme).
  final Color? receivedColor;

  const MessageBubble({
    super.key,
    required this.message,
    required this.isSent,
    this.sentGradient,
    this.receivedColor,
    required this.bubbleContext,
    this.showSenderName = false,
    this.senderName,
    this.status = MessageStatus.sent,
    this.isLastInGroup = true,
    this.onReplyTap,
    this.onRetry,
    this.myUsername = '',
    this.myUid = '',
    this.onReactionTap,
    this.onVote,
    this.onChecklist,
    this.onOpenAlbum,
    this.onOpenViewOnce,
    this.album,
    this.onAlbumTap,
    this.onOpenMedia,
  });

  static final DateFormat _time = DateFormat('h:mm a');
  Color get _fg => isSent ? Colors.white : AppColors.textPrimary;
  Color get _meta =>
      isSent ? Colors.white.withValues(alpha: 0.75) : AppColors.textSecondary;

  BorderRadius get _radius => BorderRadius.only(
    topLeft: const Radius.circular(18),
    topRight: const Radius.circular(18),
    bottomLeft: Radius.circular(isSent || !isLastInGroup ? 18 : 5),
    bottomRight: Radius.circular(!isSent || !isLastInGroup ? 18 : 5),
  );

  /// Upload ring / retry over voice notes and documents being sent.
  Widget _withUpload(Widget card) {
    if (!isSent || message.isDeleted) return card;
    return Stack(
      children: [
        card,
        Positioned.fill(
          // Documents: at the end of the row, where the download button of
          // a received file sits; centred it covered "40 MB · Tap to open".
          child: Padding(
            padding: message.type == MessageType.file
                ? const EdgeInsets.only(right: 12)
                : EdgeInsets.zero,
            child: UploadOverlay(
              messageId: message.id,
              failed: status == MessageStatus.failed,
              onRetry: onRetry,
              compact: true,
              alignment: message.type == MessageType.file
                  ? Alignment.centerRight
                  : Alignment.center,
            ),
          ),
        ),
      ],
    );
  }

  /// "Liked your story" reads differently for the two sides of the chat.
  String? get _storyLikeText {
    final story = message.extra['story'];
    if (story is! Map || story['like'] != true) return null;
    return isSent
        ? '❤️ ${'You liked their story'.tr}'
        : '❤️ ${'Liked your story'.tr}';
  }

  @override
  Widget build(BuildContext context) {
    final maxWidth = MediaQuery.sizeOf(context).width * 0.78;
    final viewOnce = message.extra['vo'] == true && !message.isDeleted;
    final isMediaOnly = message.isMedia && !message.isDeleted && !viewOnce;
    final reacted = message.reactions.isNotEmpty && !message.isDeleted;

    return Padding(
      padding: EdgeInsets.only(
        top: 1.5,
        bottom: isLastInGroup ? 6 : 1.5,
        left: 10,
        right: 10,
      ),
      // Align takes the full row width itself, so the side never depends on
      // what the list happens to wrap this bubble in.
      child: Align(
        alignment: isSent ? Alignment.centerRight : Alignment.centerLeft,
        // Reactions sit on the bubble's bottom edge (like WhatsApp), not
        // under it where they looked like a message of their own.
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Padding(
              padding: EdgeInsets.only(bottom: reacted ? 18 : 0),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: maxWidth,
                  minWidth: reacted ? 76 : 0,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    // Stickers float on the chat, without a bubble.
                    color: _bare
                        ? Colors.transparent
                        : isSent
                        ? null
                        : (receivedColor ?? AppColors.chatBubbleReceived),
                    gradient: isSent && !_bare
                        ? (sentGradient ?? AppColors.brandGradient)
                        : null,
                    borderRadius: _radius,
                    boxShadow: _bare
                        ? null
                        : [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.05),
                              blurRadius: 3,
                              offset: const Offset(0, 1),
                            ),
                          ],
                  ),
                  child: ClipRRect(
                    borderRadius: _radius,
                    child: viewOnce
                        ? _viewOnce()
                        : album != null && album!.length > 1
                        ? _albumGrid(context)
                        : message.extra['kind'] == 'galbum' &&
                              !message.isDeleted
                        ? SharedAlbumCard(
                            album: message,
                            isSent: isSent,
                            footer: _footer(),
                            senderLabel: showSenderName ? _senderLabel() : null,
                            onOpen: onOpenAlbum,
                          )
                        : isMediaOnly
                        ? _buildMedia(context)
                        : _isAttachment
                        ? _withUpload(
                            AttachmentBody(
                              message: message,
                              isSent: isSent,
                              footer: _footer(),
                              myUid: myUid,
                              senderLabel: showSenderName
                                  ? _senderLabel()
                                  : null,
                              onVote: onVote,
                              onChecklist: onChecklist,
                            ),
                          )
                        : _buildText(),
                  ),
                ),
              ),
            ),
            if (reacted)
              Positioned(
                bottom: 0,
                right: isSent ? 10 : null,
                left: isSent ? null : 10,
                child: _reactionChips(),
              ),
          ],
        ),
      ),
    );
  }

  /// Emoji reactions in one small pill: the most used (up to three) and
  /// the total, e.g. "❤️😂 3". Tapping it shows who reacted.
  Widget _reactionChips() {
    final counts = <String, int>{};
    for (final emoji in message.reactions.values) {
      counts[emoji] = (counts[emoji] ?? 0) + 1;
    }
    final top = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    final total = message.reactions.length;
    final mine = message.reactions.containsKey(myUid);
    return GestureDetector(
      onTap: onReactionTap == null ? null : () => onReactionTap!(top.first),
      child: PopSwitcher(
        child: Container(
          key: ValueKey(message.reactions.toString()),
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 7),
          decoration: BoxDecoration(
            color: mine ? AppColors.surfaceTint : AppColors.surface,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: mine ? AppColors.primary : AppColors.divider,
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.08),
                blurRadius: 3,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                top.take(3).join(),
                style: const TextStyle(fontSize: 14, height: 1.1),
              ),
              if (total > 1) ...[
                const SizedBox(width: 3),
                Text(
                  '$total',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Voice message, document, location, contact or poll.
  bool get _isAttachment =>
      !message.isDeleted &&
      (message.type == MessageType.audio ||
          message.type == MessageType.file ||
          message.type == MessageType.location ||
          message.type == MessageType.contact ||
          message.type == MessageType.poll);

  // ── Footer: star · time · ticks ────────────────────────────────────────────
  /// "Photo · View once": never shows a preview, opens one time only.
  Widget _viewOnce() {
    final opened = message.extra['opened'] == true;
    final isVideo = message.type == MessageType.video;
    final label = opened
        ? 'Opened'.tr
        : isVideo
        ? 'Video'.tr
        : 'Photo'.tr;
    return InkWell(
      onTap: !isSent && !opened ? onOpenViewOnce : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showSenderName) _senderLabel(),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // While it is being sent: a ring with the percentage.
                ValueListenableBuilder<Map<String, double>>(
                  valueListenable: ChatRepository.instance.uploads,
                  builder: (context, uploads, _) {
                    final p = isSent ? uploads[message.id] : null;
                    if (p == null) {
                      return Icon(
                        opened
                            ? Icons.radio_button_unchecked_rounded
                            : Icons.looks_one_outlined,
                        color: _fg,
                        size: 22,
                      );
                    }
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            value: p < 0 ? null : p.clamp(0.02, 1.0),
                            strokeWidth: 2.4,
                            color: _fg,
                            backgroundColor: _fg.withValues(alpha: 0.2),
                          ),
                        ),
                        if (p >= 0) ...[
                          const SizedBox(width: 6),
                          Text(
                            '${(p * 100).floor()}%',
                            style: TextStyle(
                              color: _fg,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(
                    color: _fg,
                    fontSize: 15,
                    fontWeight: opened ? FontWeight.w400 : FontWeight.w700,
                    fontStyle: opened ? FontStyle.italic : FontStyle.normal,
                  ),
                ),
                const SizedBox(width: 10),
                _footer(),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Up to four photos in a 2×2 grid; "+N" on the last one.
  Widget _albumGrid(BuildContext context) {
    final items = album!;
    final shown = items.take(4).toList();
    const size = 236.0;
    final tile = (size - 4) / 2;
    final repo = ChatRepository.instance;

    Widget cell(MessageModel m, int i) {
      final local = repo.localFilePath(m);
      if (local == null &&
          m.isEncryptedMedia &&
          AppSettings.instance.photos == AutoDownload.always &&
          repo.mayAutoDownload(m.id)) {
        repo.downloadMedia(m);
      }
      final busy = local == null && repo.isDownloading(m.id);
      final extra = i == 3 && items.length > 4 ? items.length - 4 : 0;
      return GestureDetector(
        onTap: () => onAlbumTap?.call(m),
        child: SizedBox(
          width: tile,
          height: tile,
          child: Stack(
            fit: StackFit.expand,
            children: [
              local == null
                  ? GestureDetector(
                      onTap: busy ? null : () => repo.downloadMedia(m),
                      child: ColoredBox(
                        color: isSent
                            ? Colors.white.withValues(alpha: 0.18)
                            : AppColors.surfaceTint,
                        child: Center(
                          child: busy
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Icon(
                                  repo.downloadGone(m.id)
                                      ? Icons.broken_image_outlined
                                      : Icons.download_for_offline_rounded,
                                  color: AppColors.offline,
                                ),
                        ),
                      ),
                    )
                  : Image.file(
                      File(local),
                      fit: BoxFit.cover,
                      cacheWidth: 400,
                      gaplessPlayback: true,
                    ),
              if (extra > 0)
                ColoredBox(
                  color: Colors.black.withValues(alpha: 0.5),
                  child: Center(
                    child: Text(
                      '+$extra',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              if (isSent)
                UploadOverlay(messageId: m.id, failed: false, compact: true),
            ],
          ),
        ),
      );
    }

    return Stack(
      children: [
        Padding(
          padding: const EdgeInsets.all(3),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(15),
            child: SizedBox(
              width: size,
              child: Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (var i = 0; i < shown.length; i++) cell(shown[i], i),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          right: 9,
          bottom: 9,
          child: _chip(_footer(color: Colors.white)),
        ),
      ],
    );
  }

  bool get _bare => message.type == MessageType.sticker && !message.isDeleted;

  /// A scheduled message that has not gone out yet.
  bool get _waiting {
    // Only the sender's own copy waits; a received one has arrived.
    if (!isSent) return false;
    final at = message.extra['sched'];
    return at is int && at > DateTime.now().millisecondsSinceEpoch;
  }

  Widget _footer({Color? color}) {
    final c = color ?? _meta;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (message.isStarred)
          Padding(
            padding: const EdgeInsets.only(right: 3),
            child: Icon(Icons.star_rounded, size: 12, color: c),
          ),
        if (message.expiresAt != null)
          Padding(
            padding: const EdgeInsets.only(right: 3),
            child: Icon(Icons.timer_outlined, size: 11, color: c),
          ),
        if (message.isEdited && !message.isDeleted)
          Text('edited  '.tr, style: TextStyle(fontSize: 10.5, color: c)),
        if (_waiting) ...[
          Icon(Icons.schedule_send_rounded, size: 12, color: c),
          const SizedBox(width: 3),
          Text(
            '${'Scheduled'.tr} · ',
            style: TextStyle(fontSize: 10.5, color: c),
          ),
        ],
        Text(
          _waiting
              ? DateFormat('d MMM, h:mm a').format(message.timestamp)
              : _time.format(message.timestamp),
          style: TextStyle(fontSize: 10.5, color: c),
        ),
        if (isSent && !message.isDeleted && !_waiting) ...[
          const SizedBox(width: 3),
          PopSwitcher(child: _tick(c)),
        ],
      ],
    );
  }

  Widget _tick(Color c) {
    switch (status) {
      case MessageStatus.sending:
        return Icon(
          Icons.schedule_rounded,
          key: const ValueKey('sending'),
          size: 13,
          color: c,
        );
      case MessageStatus.failed:
        return const Icon(
          Icons.error_rounded,
          key: ValueKey('failed'),
          size: 14,
          color: Color(0xFFFFC2C2),
        );
      case MessageStatus.sent:
        return Icon(
          Icons.done_rounded,
          key: const ValueKey('sent'),
          size: 14,
          color: c,
        );
      case MessageStatus.delivered:
        return Icon(
          Icons.done_all_rounded,
          key: const ValueKey('delivered'),
          size: 14,
          color: c,
        );
      case MessageStatus.read:
        return const Icon(
          Icons.done_all_rounded,
          key: ValueKey('read'),
          size: 14,
          color: AppColors.readTick,
        );
    }
  }

  Widget _senderLabel() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Text(
        senderName ?? '…',
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: _senderColor(message.senderId),
        ),
      ),
    );
  }

  // Consistent colour per sender (stable across launches — no hashCode).
  static const List<Color> _senderColors = [
    Color(0xFFE5534B),
    Color(0xFF2E9E5B),
    Color(0xFF2F7DE1),
    Color(0xFFE0822D),
    Color(0xFF9B59D0),
    Color(0xFF1B9AAA),
  ];

  Color _senderColor(String uid) {
    var sum = 0;
    for (final unit in uid.codeUnits) {
      sum = (sum + unit) & 0xFFFF;
    }
    return _senderColors[sum % _senderColors.length];
  }

  // ── Text / deleted ─────────────────────────────────────────────────────────
  Widget _buildText() {
    if (message.isDeleted) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 7),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.block_rounded, size: 15, color: _meta),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                isSent
                    ? 'You deleted this message'.tr
                    : 'This message was deleted'.tr,
                style: TextStyle(
                  fontSize: 14,
                  fontStyle: FontStyle.italic,
                  color: _meta,
                ),
              ),
            ),
            const SizedBox(width: 8),
            _footer(),
          ],
        ),
      );
    }

    // The bubble is as wide as its widest part (the text, or a quoted
    // story / reply / link), and every quote card stretches to that width.
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 10, 6),
      child: IntrinsicWidth(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showSenderName) _senderLabel(),
            if (message.hasReply)
              GestureDetector(
                onTap: onReplyTap,
                child: _ReplyQuote(
                  message: message,
                  isSent: isSent,
                  myUid: myUid,
                ),
              ),
            if (message.extra['story'] is Map)
              StoryQuote(
                story: Map<String, dynamic>.from(message.extra['story'] as Map),
                isSent: isSent,
              ),
            if (message.extra['lp'] is Map)
              LinkPreviewCard(
                preview: Map<String, dynamic>.from(message.extra['lp'] as Map),
                isSent: isSent,
              ),
            // Text on the left; the time sits in the bottom-right corner, in
            // space kept free at the end of the last line (or on a line of its
            // own when that line is full).
            Stack(
              children: [
                _textWithLinks(
                  _storyLikeText ?? message.content,
                  trailing: WidgetSpan(
                    alignment: PlaceholderAlignment.bottom,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Visibility(
                        visible: false,
                        maintainSize: true,
                        maintainAnimation: true,
                        maintainState: true,
                        child: _footer(),
                      ),
                    ),
                  ),
                ),
                Positioned(right: 0, bottom: 1, child: _footer()),
              ],
            ),
            if (status == MessageStatus.failed && onRetry != null)
              GestureDetector(
                onTap: onRetry,
                child: Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(
                    'Not sent · Tap to retry'.tr,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFFFD5D5),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static final RegExp _tokenRegex = RegExp(
    r'(https?://[^\s]+)|((?<=^|\s)@[a-zA-Z0-9._]{3,20})'
    '|$phonePattern',
    caseSensitive: false,
  );

  /// A phone number: with its country code, or ten digits the way people
  /// group them. Not part of a longer number, an amount or a UPI id.
  @visibleForTesting
  static const String phonePattern =
      r'(?<![\w@+/\-]|\d[.,])'
      r'(?:\+\d[\d \-()]{6,16}\d|'
      r'(?:0|91[ \-]?)?(?:[2-9]\d{9}|[2-9]\d{4}[ \-]\d{5}|'
      r'[2-9]\d{2}[ \-]\d{3}[ \-]\d{4}|[2-9]\d{3}[ \-]\d{3}[ \-]\d{3}|'
      r'[2-9]\d{2}[ \-]\d{4}[ \-]\d{3}))'
      r'(?![\w@]|[.,]\d)';

  /// The message text with tappable links, numbers and @mentions; [trailing] is
  /// placed after the last word (room kept for the time).
  Widget _textWithLinks(String text, {InlineSpan? trailing}) {
    final base = TextStyle(fontSize: 15.5, color: _fg, height: 1.32);
    final matches = _tokenRegex.allMatches(text);
    if (matches.isEmpty) {
      return Text.rich(
        TextSpan(
          style: base,
          children: [
            TextSpan(text: text),
            ?trailing,
          ],
        ),
      );
    }

    final linkColor = isSent ? const Color(0xFFD6F0FF) : AppColors.primary;
    final spans = <InlineSpan>[];
    var lastEnd = 0;
    for (final match in matches) {
      if (match.start > lastEnd) {
        spans.add(TextSpan(text: text.substring(lastEnd, match.start)));
      }
      final token = match.group(0)!;
      if (token.startsWith('@')) {
        // @mention: bold, and tinted when it is me.
        final me =
            myUsername.isNotEmpty &&
            token.substring(1).toLowerCase() == myUsername;
        spans.add(
          TextSpan(
            text: token,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: isSent ? Colors.white : AppColors.primary,
              backgroundColor: me
                  ? (isSent
                        ? Colors.white.withValues(alpha: 0.22)
                        : AppColors.surfaceTint)
                  : null,
            ),
          ),
        );
      } else {
        spans.add(
          WidgetSpan(
            // Not "baseline": the bubble measures its text, which baseline
            // placeholders do not allow.
            alignment: PlaceholderAlignment.middle,
            child: GestureDetector(
              onTap: () =>
                  token.startsWith(RegExp('http', caseSensitive: false))
                  ? _launchUrl(token)
                  : openPhoneNumber(bubbleContext, token),
              child: Text(
                token,
                style: base.copyWith(
                  color: linkColor,
                  decoration: TextDecoration.underline,
                  decorationColor: linkColor,
                ),
              ),
            ),
          ),
        );
      }
      lastEnd = match.end;
    }
    if (lastEnd < text.length) {
      spans.add(TextSpan(text: text.substring(lastEnd)));
    }
    if (trailing != null) spans.add(trailing);
    return Text.rich(TextSpan(style: base, children: spans));
  }

  Future<void> _launchUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    // Our own group / call / profile links open right here.
    if (DeepLinks.isOurs(uri) && await DeepLinks.handle(uri)) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (bubbleContext.mounted) {
        showAppSnack(bubbleContext, 'Could not open link'.tr, error: true);
      }
    }
  }

  // ── Media ──────────────────────────────────────────────────────────────────
  Widget _buildMedia(BuildContext context) {
    final isVideo = message.type == MessageType.video;
    // Photos and videos can carry a caption (sent with them).
    final caption = message.type == MessageType.image || isVideo
        ? message.content.trim()
        : '';
    final localPath = ChatRepository.instance.localFilePath(message);
    final sticker = message.type == MessageType.sticker;
    final width = sticker ? 160.0 : 236.0;
    final height = sticker ? 160.0 : (isVideo ? 190.0 : 250.0);
    final cacheWidth = (width * MediaQuery.devicePixelRatioOf(context)).round();

    Widget placeholder({IconData? icon}) => Container(
      width: width,
      height: height,
      color: isSent
          ? Colors.white.withValues(alpha: 0.18)
          : AppColors.surfaceTint,
      alignment: Alignment.center,
      child: icon == null
          ? const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.2),
            )
          : Icon(icon, size: 36, color: AppColors.offline),
    );

    final repo = ChatRepository.instance;
    final encrypted = message.isEncryptedMedia;
    final localThumb = isVideo ? repo.localThumbPath(message) : null;

    Widget fromFile(String path) => Image.file(
      File(path),
      width: width,
      height: height,
      fit: sticker ? BoxFit.contain : BoxFit.cover,
      cacheWidth: message.type == MessageType.gif ? null : cacheWidth,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => placeholder(icon: Icons.broken_image),
    );

    Widget picture;
    final remote = isVideo ? message.thumbnailUrl : message.imageUrl;
    if (!isVideo && localPath != null) {
      // On-device copy: instant, offline, no network.
      picture = fromFile(localPath);
    } else if (isVideo && localThumb != null) {
      picture = fromFile(localThumb);
    } else if (encrypted) {
      // What is on the server is ciphertext: fetch + decrypt it onto the
      // phone (once), then this bubble rebuilds from the local file.
      if (isVideo) {
        repo.downloadThumbnail(message);
        picture = placeholder(icon: Icons.videocam_rounded);
      } else {
        if (AppSettings.instance.photos == AutoDownload.always &&
            repo.mayAutoDownload(message.id)) {
          repo.downloadMedia(message);
        }
        if (repo.isDownloading(message.id)) {
          picture = placeholder();
        } else if (repo.downloadGone(message.id)) {
          // Deleted from the server before it reached this phone.
          picture = _unavailable(placeholder);
        } else {
          // Not fetched yet (auto-download off) or the last try failed
          // (bad connection): tap to download.
          picture = GestureDetector(
            onTap: () => repo.downloadMedia(message),
            child: placeholder(icon: Icons.download_for_offline_rounded),
          );
        }
      }
    } else if (remote != null && remote.isNotEmpty) {
      picture = CachedNetworkImage(
        imageUrl: remote,
        cacheManager: AmigosImageCacheManager.instance,
        width: width,
        height: height,
        fit: BoxFit.cover,
        memCacheWidth: message.type == MessageType.gif ? null : cacheWidth,
        fadeInDuration: const Duration(milliseconds: 160),
        placeholder: (_, _) => placeholder(),
        errorWidget: (_, _, _) => placeholder(
          icon: isVideo ? Icons.videocam_rounded : Icons.broken_image,
        ),
      );
    } else {
      picture = placeholder(
        icon: isVideo ? Icons.videocam_rounded : Icons.broken_image,
      );
    }

    return GestureDetector(
      onTap: onOpenMedia != null && message.type != MessageType.gif
          ? () => onOpenMedia!(message)
          : (isVideo ? _openVideo : _openImage),
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showSenderName)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
                  child: _senderLabel(),
                ),
              Padding(
                padding: const EdgeInsets.all(3),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(15),
                  child: Stack(
                    children: [
                      picture,
                      if (isVideo)
                        Positioned.fill(
                          child: Center(
                            child: Container(
                              width: 54,
                              height: 54,
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.55),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 36,
                              ),
                            ),
                          ),
                        ),
                      if (message.type == MessageType.gif)
                        Positioned(
                          left: 7,
                          bottom: 7,
                          child: _chip(
                            const Text(
                              'GIF',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      if (message.extra['hd'] == true)
                        Positioned(
                          left: 7,
                          bottom: 7,
                          child: _chip(
                            const Text(
                              'HD',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                        ),
                      // Time + ticks over the picture (under the caption
                      // when there is one).
                      if (caption.isEmpty)
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: _chip(_footer(color: Colors.white)),
                        ),
                    ],
                  ),
                ),
              ),
              if (caption.isNotEmpty)
                SizedBox(
                  width: width + 6,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 3, 9, 6),
                    child: Stack(
                      children: [
                        _textWithLinks(
                          caption,
                          trailing: WidgetSpan(
                            alignment: PlaceholderAlignment.bottom,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 8),
                              child: Visibility(
                                visible: false,
                                maintainSize: true,
                                maintainAnimation: true,
                                maintainState: true,
                                child: _footer(),
                              ),
                            ),
                          ),
                        ),
                        Positioned(right: 0, bottom: 1, child: _footer()),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          // Uploading: ring with the percentage; failed: retry.
          if (isSent && !message.isDeleted)
            Positioned.fill(
              child: UploadOverlay(
                messageId: message.id,
                failed: status == MessageStatus.failed,
                onRetry: onRetry,
              ),
            ),
        ],
      ),
    );
  }

  Widget _chip(Widget child) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(10),
    ),
    child: child,
  );

  Widget _unavailable(Widget Function({IconData? icon}) placeholder) => Stack(
    alignment: Alignment.center,
    children: [
      placeholder(icon: Icons.broken_image_outlined),
      Positioned(
        bottom: 34,
        child: Text(
          'Photo not available'.tr,
          style: TextStyle(color: AppColors.offline, fontSize: 12),
        ),
      ),
    ],
  );

  void _openImage() {
    final local = ChatRepository.instance.localFilePath(message);
    // Encrypted pictures can only be shown once decrypted onto the phone.
    if (local == null && message.isEncryptedMedia) return;
    Navigator.of(bubbleContext).push(
      PageRouteBuilder(
        opaque: true,
        barrierColor: Colors.black,
        pageBuilder: (_, _, _) => ImagePreviewDialog(
          imageUrl: message.imageUrl ?? '',
          isGif: message.type == MessageType.gif,
          localPath: local,
        ),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  Future<void> _openVideo() async {
    final repo = ChatRepository.instance;
    var local = repo.localFilePath(message);

    if (local == null && message.isEncryptedMedia) {
      // Encrypted video cannot be streamed: download + decrypt first.
      final navigator = Navigator.of(bubbleContext);
      showDialog<void>(
        context: bubbleContext,
        barrierDismissible: false,
        builder: (_) => PopScope(
          canPop: false,
          child: Center(
            child: Card(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 28, vertical: 22),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 16),
                    Text('Downloading video…'.tr),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      local = await repo.downloadMedia(message);
      if (navigator.mounted) navigator.pop();
      if (local == null) {
        if (bubbleContext.mounted) {
          showAppSnack(
            bubbleContext,
            'Could not download the video'.tr,
            error: true,
          );
        }
        return;
      }
    } else if (local == null) {
      // Older, unencrypted video: stream now, keep a copy for next time.
      repo.downloadMedia(message);
    }

    if (!bubbleContext.mounted) return;
    Navigator.of(bubbleContext).push(
      PageRouteBuilder(
        opaque: true,
        barrierColor: Colors.black,
        pageBuilder: (_, _, _) => VideoPlayerScreen(
          videoUrl: message.imageUrl ?? '',
          localPath: local,
        ),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }
}

/// The story a chat message replies to (or likes): a small cover picture
/// with a label. Tapping it opens the story while it still exists.
class StoryQuote extends StatelessWidget {
  final Map<String, dynamic> story;
  final bool isSent;

  const StoryQuote({super.key, required this.story, required this.isSent});

  @override
  Widget build(BuildContext context) {
    final cover = (story['u'] ?? '').toString();
    final isVideo = story['v'] == true;
    final text = (story['t'] ?? '').toString();
    final bg = story['bg'] is int ? Color(story['bg'] as int) : null;
    final like = story['like'] == true;
    final reaction = story['r'] is String ? story['r'] as String : null;
    final fg = isSent
        ? Colors.white.withValues(alpha: 0.92)
        : AppColors.textSecondary;
    final title = isSent ? 'Their story'.tr : 'Your story'.tr;

    Widget thumb;
    if (cover.isNotEmpty) {
      thumb = SecureNetworkImage(
        imageUrl: cover,
        story: true,
        cacheManager: AmigosImageCacheManager.instance,
        fit: BoxFit.cover,
        // The story has been deleted since.
        errorWidget: (_) => _placeholder(isVideo, fg),
      );
    } else if (text.isNotEmpty) {
      thumb = Container(
        color: bg ?? AppColors.primary,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(4),
        child: Text(
          text,
          textAlign: TextAlign.center,
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: storyFont(
            (story['f'] as num?)?.toInt() ?? 0,
          ).copyWith(color: Colors.white, fontSize: 9, height: 1.15),
        ),
      );
    } else {
      thumb = _placeholder(isVideo, fg);
    }

    return GestureDetector(
      onTap: () => Navigator.pushNamed(
        context,
        AppRoutes.postDetails,
        arguments: (story['id'] ?? '').toString(),
      ),
      child: Container(
        constraints: const BoxConstraints(minWidth: 200),
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
        decoration: BoxDecoration(
          color: isSent
              ? Colors.white.withValues(alpha: 0.16)
              : AppColors.surfaceTint,
          borderRadius: BorderRadius.circular(10),
          border: Border(
            left: BorderSide(
              color: isSent ? Colors.white : AppColors.primary,
              width: 3,
            ),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: isSent ? Colors.white : AppColors.primary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        like
                            ? Icons.favorite_rounded
                            : (isVideo
                                  ? Icons.videocam_rounded
                                  : Icons.auto_stories_rounded),
                        size: 14,
                        color: like ? const Color(0xFFFF4D6D) : fg,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          like
                              ? 'Liked'.tr
                              : reaction != null
                              ? 'Reacted'.tr
                              : (isVideo ? 'Video'.tr : 'Story'.tr),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: fg),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(width: 40, height: 64, child: thumb),
            ),
          ],
        ),
      ),
    );
  }

  static Widget _placeholder(bool isVideo, Color fg) => Container(
    color: Colors.black.withValues(alpha: 0.12),
    alignment: Alignment.center,
    child: Icon(
      isVideo ? Icons.videocam_rounded : Icons.auto_stories_rounded,
      size: 18,
      color: fg,
    ),
  );
}

class _ReplyQuote extends StatelessWidget {
  final MessageModel message;
  final bool isSent;
  final String? myUid;

  const _ReplyQuote({
    required this.message,
    required this.isSent,
    required this.myUid,
  });

  static IconData? _iconOf(MessageType type) => switch (type) {
    MessageType.text => null,
    MessageType.image => Icons.photo_rounded,
    MessageType.video => Icons.videocam_rounded,
    MessageType.gif => Icons.gif_box_rounded,
    MessageType.sticker => Icons.emoji_emotions_rounded,
    MessageType.audio => Icons.mic_rounded,
    MessageType.file => Icons.description_rounded,
    MessageType.location => Icons.location_on_rounded,
    MessageType.contact => Icons.person_rounded,
    MessageType.poll => Icons.poll_rounded,
  };

  static bool _hasPicture(MessageType type) =>
      type == MessageType.image ||
      type == MessageType.video ||
      type == MessageType.sticker ||
      type == MessageType.gif;

  /// A picture of the quoted message from this phone (its photo, video
  /// frame or sticker), if it is here.
  static Future<String?> _picture(String id) async {
    final repo = ChatRepository.instance;
    final m = await repo.getMessage(id);
    if (m == null || m.isDeleted || m.extra['vo'] == true) return null;
    if (m.type == MessageType.video) return repo.localThumbPath(m);
    return repo.localFilePath(m);
  }

  @override
  Widget build(BuildContext context) {
    final type = message.replyToType ?? MessageType.text;
    final body = message.replyToContent ?? '';
    final fg = isSent
        ? Colors.white.withValues(alpha: 0.88)
        : AppColors.textSecondary;
    final accent = isSent ? Colors.white : AppColors.primary;
    final from = message.replyToSenderId;
    final me = myUid;
    final name = from == null
        ? ''
        : from == me
        ? 'You'.tr
        : (UserCache.instance.peek(from)?.name ?? '');
    final icon = _iconOf(type);
    final label = type == MessageType.text ? body : body.tr;

    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (name.isNotEmpty)
          Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: accent,
            ),
          ),
        Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 15, color: fg),
              const SizedBox(width: 5),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: type == MessageType.text ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: fg, height: 1.25),
              ),
            ),
          ],
        ),
      ],
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      constraints: const BoxConstraints(minHeight: 48),
      decoration: BoxDecoration(
        color: isSent
            ? Colors.white.withValues(alpha: 0.16)
            : AppColors.surfaceTint,
        borderRadius: BorderRadius.circular(10),
        border: Border(left: BorderSide(color: accent, width: 3)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
              child: text,
            ),
          ),
          if (_hasPicture(type) && message.replyToId != null)
            FutureBuilder<String?>(
              future: _picture(message.replyToId!),
              builder: (context, snap) {
                final path = snap.data;
                if (path == null) return const SizedBox.shrink();
                return SizedBox(
                  width: 48,
                  height: 48,
                  child: Image.file(
                    File(path),
                    fit: BoxFit.cover,
                    cacheWidth: 144,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}
