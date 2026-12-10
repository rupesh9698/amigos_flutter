import 'dart:async';
import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/call_messages.dart';
import '../../services/notification_service.dart';
import '../common/animations.dart';

/// A message that came in during a call: it slides down over the call for a
/// few seconds. Tap it to open the chat, reply right there, or swipe it up.
class CallMessageBanner extends StatefulWidget {
  /// Who wrote, but not what: this phone's screen is being shared.
  final bool hideText;

  /// Not drawn now (picture-in-picture), but not forgotten either.
  final bool hidden;

  const CallMessageBanner({
    super.key,
    this.hideText = false,
    this.hidden = false,
  });

  /// How long it stays.
  static const Duration stays = Duration(seconds: 6);

  @override
  State<CallMessageBanner> createState() => _CallMessageBannerState();
}

enum _Reply { none, writing, sending, sent, waiting, failed }

class _CallMessageBannerState extends State<CallMessageBanner> {
  final TextEditingController _text = TextEditingController();
  late final StreamSubscription<CallMessage> _sub;
  Timer? _away;

  CallMessage? _message;

  /// Came while a reply to another chat was being written: shown after it.
  CallMessage? _next;
  _Reply _reply = _Reply.none;

  /// A reply is being written: nothing takes the banner away.
  bool get _busy =>
      const {_Reply.writing, _Reply.sending, _Reply.failed}.contains(_reply);

  @override
  void initState() {
    super.initState();
    _sub = CallMessages.arrivals.listen(_arrived);
  }

  @override
  void dispose() {
    _sub.cancel();
    _away?.cancel();
    _text.dispose();
    super.dispose();
  }

  void _arrived(CallMessage message) {
    if (!mounted) return;
    if (_busy && message.convId != _message?.convId) {
      _next = message;
      return;
    }
    setState(() {
      _message = message;
      if (!_busy) _reply = _Reply.none;
    });
    if (!_busy) _leaveIn(CallMessageBanner.stays);
  }

  void _leaveIn(Duration wait) {
    _away?.cancel();
    _away = Timer(wait, _close);
  }

  void _close() {
    _away?.cancel();
    if (!mounted) return;
    final next = _next;
    _next = null;
    _text.clear();
    setState(() {
      _message = null;
      _reply = _Reply.none;
    });
    if (next != null) _arrived(next);
  }

  void _open() {
    final message = _message;
    if (message == null) return;
    _close();
    unawaited(NotificationService.instance.openChat(message.data));
  }

  void _write() {
    _away?.cancel();
    setState(() => _reply = _Reply.writing);
  }

  Future<void> _send() async {
    final message = _message;
    final text = _text.text.trim();
    if (message == null || text.isEmpty || _reply == _Reply.sending) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _reply = _Reply.sending);
    final service = NotificationService.instance;
    final result = await service.reply(message.data, text);
    if (result == ReplyResult.sent) {
      unawaited(service.clearConversationNotifications(message.convId));
    }
    if (!mounted || _message?.convId != message.convId) return;
    switch (result) {
      case ReplyResult.sent:
        _text.clear();
        setState(() => _reply = _Reply.sent);
        _leaveIn(const Duration(milliseconds: 1600));
      case ReplyResult.waiting:
        _text.clear();
        setState(() => _reply = _Reply.waiting);
        _leaveIn(const Duration(seconds: 4));
      case ReplyResult.failed:
        setState(() => _reply = _Reply.failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final message = _message;
    return Offstage(
      offstage: widget.hidden,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, animation) => SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, -1.4),
                end: Offset.zero,
              ).animate(animation),
              child: FadeTransition(opacity: animation, child: child),
            ),
            child: message == null
                ? const SizedBox.shrink()
                : Dismissible(
                    // One chat after another slides in anew; more from the
                    // same one only changes the words.
                    key: ValueKey(message.convId),
                    direction: DismissDirection.up,
                    resizeDuration: null,
                    onDismissed: (_) => _close(),
                    child: _card(message),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _card(CallMessage m) {
    final picture = widget.hideText ? null : m.picture;
    final text = widget.hideText ? 'New message'.tr : m.text;
    final avatar = m.avatar;
    return Semantics(
      liveRegion: true,
      child: Material(
        color: AppColors.callPanel,
        elevation: 10,
        shadowColor: Colors.black,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: Colors.white12),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              onTap: _open,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
                child: Row(
                  children: [
                    if (avatar != null)
                      ClipOval(
                        child: Image.file(
                          File(avatar),
                          width: 42,
                          height: 42,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => _noPhoto(m),
                        ),
                      )
                    else
                      _noPhoto(m),
                    const SizedBox(width: 12),
                    Expanded(child: _words(m, text)),
                    if (picture != null) ...[
                      const SizedBox(width: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.file(
                          File(picture),
                          width: 44,
                          height: 44,
                          cacheWidth: 132,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                      ),
                    ],
                    const SizedBox(width: 4),
                    _action(),
                  ],
                ),
              ),
            ),
            if (_busy) _replyField(),
            if (_reply == _Reply.waiting)
              _note(
                'Not sent yet. It goes out when you are online.'.tr,
                Colors.white70,
              ),
          ],
        ),
      ),
    );
  }

  Widget _words(CallMessage m, String text) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        m.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 15,
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 2),
      Text.rich(
        TextSpan(
          children: [
            if (m.sender.isNotEmpty)
              TextSpan(
                text: '${m.sender}: ',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            TextSpan(text: text),
          ],
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white70,
          fontSize: 14,
          height: 1.25,
        ),
      ),
    ],
  );

  Widget _action() => switch (_reply) {
    _Reply.none => TextButton(
      onPressed: _write,
      style: TextButton.styleFrom(
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 12),
      ),
      child: Text(
        'Reply'.tr,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    _Reply.sent => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Icon(
        Icons.check_circle_rounded,
        color: AppColors.callAccept,
        semanticLabel: 'Sent'.tr,
      ),
    ),
    _Reply.waiting => const Padding(
      padding: EdgeInsets.symmetric(horizontal: 10),
      child: Icon(Icons.schedule_rounded, color: Colors.white70),
    ),
    _ => IconButton(
      onPressed: _reply == _Reply.sending ? null : _close,
      tooltip: 'Close'.tr,
      icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 20),
    ),
  };

  Widget _noPhoto(CallMessage m) => AppAvatar(
    imageUrl: null,
    name: m.title,
    radius: 21,
    fallbackIcon: m.isGroup ? Icons.groups_rounded : null,
  );

  Widget _note(String text, Color color) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
    child: Text(text, style: TextStyle(color: color, fontSize: 13)),
  );

  Widget _replyField() {
    final sending = _reply == _Reply.sending;
    final round = OutlineInputBorder(
      borderRadius: BorderRadius.circular(20),
      borderSide: BorderSide.none,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 6, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _text,
                  autofocus: true,
                  enabled: !sending,
                  minLines: 1,
                  maxLines: 3,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  cursorColor: Colors.white,
                  style: const TextStyle(color: Colors.white, fontSize: 15),
                  decoration: InputDecoration(
                    hintText: 'Message'.tr,
                    hintStyle: const TextStyle(color: Colors.white54),
                    isDense: true,
                    filled: true,
                    fillColor: Colors.white10,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    border: round,
                    enabledBorder: round,
                    focusedBorder: round,
                    disabledBorder: round,
                  ),
                ),
              ),
              SizedBox.square(
                dimension: 48,
                child: sending
                    ? const Padding(
                        padding: EdgeInsets.all(14),
                        child: CircularProgressIndicator(
                          strokeWidth: 2.4,
                          color: Colors.white,
                        ),
                      )
                    : IconButton(
                        onPressed: _send,
                        tooltip: 'Send'.tr,
                        icon: const Icon(
                          Icons.send_rounded,
                          color: Colors.white,
                          size: 22,
                        ),
                      ),
              ),
            ],
          ),
          if (_reply == _Reply.failed)
            _note('Not sent. Try again.'.tr, const Color(0xFFFF9B9B)),
        ],
      ),
    );
  }
}

/// Opens the chat of the people on the call; shows how many of their
/// messages are still unread.
class CallChatButton extends StatelessWidget {
  final int unread;
  final VoidCallback onTap;
  const CallChatButton({super.key, required this.unread, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onTap,
      tooltip: 'Chat'.tr,
      icon: Badge(
        isLabelVisible: unread > 0,
        label: Text(unread > 99 ? '99+' : '$unread'),
        backgroundColor: AppColors.callDecline,
        textColor: Colors.white,
        child: const Icon(
          Icons.chat_bubble_outline_rounded,
          color: Colors.white,
          size: 23,
          shadows: [Shadow(blurRadius: 8, color: Colors.black54)],
        ),
      ),
    );
  }
}
