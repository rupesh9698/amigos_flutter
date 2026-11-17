import 'dart:async';
import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import '../../services/document_opener.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../../config/app_colors.dart';
import '../../models/message_model.dart';
import '../../services/chat_repository.dart';
import '../../services/sticker_service.dart';
import '../../widgets/common/animations.dart' show showAppSnack;
import '../shared/forward_message_screen.dart';

/// Full-screen photos and videos of a chat, like WhatsApp: swipe left and
/// right through them; tap to hide the bars; reply, star, forward, show in
/// chat, share, make a sticker, open in the gallery app, rotate, delete.
/// Files are already on the phone, so there is no download-to-gallery.
class MediaViewerScreen extends StatefulWidget {
  /// Photos and videos of the chat, oldest first.
  final List<MessageModel> items;
  final int initialIndex;

  /// "You" or the sender's name.
  final String Function(MessageModel m) senderOf;

  /// Null when this chat cannot be written to.
  final void Function(MessageModel m)? onReply;

  /// False in private mode: no star, forward, share, gallery or sticker.
  final bool allowSharing;
  final void Function(MessageModel m) onShowInChat;

  /// Asks how to delete; true if the message was deleted.
  final Future<bool> Function(MessageModel m) onDelete;

  const MediaViewerScreen({
    super.key,
    required this.items,
    required this.initialIndex,
    required this.senderOf,
    required this.onShowInChat,
    required this.onDelete,
    this.onReply,
    this.allowSharing = true,
  });

  /// The photos and videos a viewer can page through, oldest first, from a
  /// chat's message list (any order).
  static List<MessageModel> mediaOf(Iterable<MessageModel> messages) =>
      messages
          .where(
            (m) =>
                (m.type == MessageType.image || m.type == MessageType.video) &&
                !m.isDeleted &&
                m.extra['vo'] != true,
          )
          .toList()
        ..sort((a, b) => a.clientTs.compareTo(b.clientTs));

  @override
  State<MediaViewerScreen> createState() => _MediaViewerScreenState();
}

class _MediaViewerScreenState extends State<MediaViewerScreen> {
  late final PageController _pages = PageController(
    initialPage: widget.initialIndex,
  );
  late final List<MessageModel> _items = [...widget.items];
  late int _index = widget.initialIndex;
  bool _chrome = true;
  final Map<String, int> _turns = {};
  late final Set<String> _starred = {
    for (final m in widget.items)
      if (m.isStarred) m.id,
  };

  MessageModel get _current => _items[_index];
  final ChatRepository _repo = ChatRepository.instance;

  @override
  void dispose() {
    _pages.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _toggleChrome() {
    setState(() => _chrome = !_chrome);
    SystemChrome.setEnabledSystemUIMode(
      _chrome ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky,
    );
  }

  String? get _file => _repo.localFilePath(_current);

  Future<void> _toggleStar() async {
    final m = _current;
    final on = !_starred.contains(m.id);
    setState(() => on ? _starred.add(m.id) : _starred.remove(m.id));
    await _repo.setStarred(m, on);
  }

  void _forward() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ForwardMessageScreen(messages: [_current]),
      ),
    );
  }

  Future<void> _share() async {
    final path = _file;
    if (path == null) return _notReady();
    await SharePlus.instance.share(ShareParams(files: [XFile(path)]));
  }

  Future<void> _openInGallery() async {
    final path = _file;
    if (path == null) return _notReady();
    final video = _current.type == MessageType.video;
    await DocumentOpener.openElsewhere(
      context,
      path: path,
      name: p.basename(path).isEmpty
          ? (video ? 'video.mp4' : 'photo.jpg')
          : p.basename(path),
    );
  }

  Future<void> _makeSticker() async {
    final path = _file;
    if (path == null) return _notReady();
    showAppSnack(context, 'Making a sticker…'.tr);
    try {
      await StickerService.instance.create(File(path));
      if (mounted) showAppSnack(context, 'Added to your stickers'.tr);
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Could not make a sticker'.tr, error: true);
      }
    }
  }

  void _rotate() => setState(
    () => _turns[_current.id] = ((_turns[_current.id] ?? 0) + 1) % 4,
  );

  Future<void> _delete() async {
    final m = _current;
    if (!await widget.onDelete(m) || !mounted) return;
    if (_items.length == 1) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _items.removeAt(_index);
      if (_index >= _items.length) _index = _items.length - 1;
    });
  }

  void _notReady() =>
      showAppSnack(context, 'Wait for it to finish downloading'.tr);

  @override
  Widget build(BuildContext context) {
    final m = _current;
    final isImage = m.type == MessageType.image;
    final when = DateFormat('d MMM yyyy, h:mm a').format(m.timestamp);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          PageView.builder(
            controller: _pages,
            itemCount: _items.length,
            onPageChanged: (i) => setState(() => _index = i),
            itemBuilder: (context, i) => _MediaPage(
              key: ValueKey(_items[i].id),
              message: _items[i],
              active: i == _index,
              quarterTurns: _turns[_items[i].id] ?? 0,
              onTap: _toggleChrome,
            ),
          ),

          // ── Top bar ────────────────────────────────────────────────────
          AnimatedPositioned(
            duration: const Duration(milliseconds: 200),
            top: _chrome ? 0 : -120,
            left: 0,
            right: 0,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.black87, Colors.transparent],
                ),
              ),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 14),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back_rounded),
                        color: Colors.white,
                        onPressed: () => Navigator.pop(context),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              widget.senderOf(m),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              when,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (widget.allowSharing)
                        IconButton(
                          tooltip: _starred.contains(m.id)
                              ? 'Unstar'.tr
                              : 'Star'.tr,
                          icon: Icon(
                            _starred.contains(m.id)
                                ? Icons.star_rounded
                                : Icons.star_outline_rounded,
                            color: _starred.contains(m.id)
                                ? Colors.amber
                                : Colors.white,
                          ),
                          onPressed: _toggleStar,
                        ),
                      if (widget.allowSharing)
                        IconButton(
                          tooltip: 'Forward'.tr,
                          icon: const Icon(Icons.shortcut_rounded),
                          color: Colors.white,
                          onPressed: _forward,
                        ),
                      PopupMenuButton<String>(
                        icon: const Icon(
                          Icons.more_vert_rounded,
                          color: Colors.white,
                        ),
                        onSelected: (v) {
                          switch (v) {
                            case 'chat':
                              Navigator.pop(context);
                              widget.onShowInChat(m);
                            case 'share':
                              _share();
                            case 'gallery':
                              _openInGallery();
                            case 'sticker':
                              _makeSticker();
                            case 'rotate':
                              _rotate();
                            case 'delete':
                              _delete();
                          }
                        },
                        itemBuilder: (_) => [
                          _item('chat', Icons.chat_outlined, 'Show in chat'),
                          if (widget.allowSharing) ...[
                            _item('share', Icons.share_outlined, 'Share'),
                            _item(
                              'gallery',
                              Icons.photo_library_outlined,
                              'View in gallery',
                            ),
                          ],
                          if (isImage && widget.allowSharing)
                            _item(
                              'sticker',
                              Icons.emoji_emotions_outlined,
                              'Create sticker',
                            ),
                          _item(
                            'rotate',
                            Icons.rotate_90_degrees_cw_outlined,
                            'Rotate',
                          ),
                          _item(
                            'delete',
                            Icons.delete_outline_rounded,
                            'Delete',
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // ── Bottom bar ─────────────────────────────────────────────────
          AnimatedPositioned(
            duration: const Duration(milliseconds: 200),
            bottom: _chrome ? 0 : -120,
            left: 0,
            right: 0,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [Colors.black87, Colors.transparent],
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (m.content.trim().isNotEmpty)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 140),
                          child: SingleChildScrollView(
                            child: Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Text(
                                m.content.trim(),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ),
                        ),
                      Row(
                        children: [
                          Text(
                            '${_index + 1} / ${_items.length}',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          if (widget.onReply != null)
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.white.withValues(
                                  alpha: 0.16,
                                ),
                                foregroundColor: Colors.white,
                              ),
                              onPressed: () {
                                Navigator.pop(context);
                                widget.onReply!(m);
                              },
                              icon: const Icon(Icons.reply_rounded),
                              label: Text('Reply'.tr),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  PopupMenuItem<String> _item(String value, IconData icon, String label) =>
      PopupMenuItem(
        value: value,
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: value == 'delete' ? AppColors.error : null,
            ),
            const SizedBox(width: 12),
            Text(label.tr),
          ],
        ),
      );
}

/// One photo or video. Fetches (and decrypts) it if it is not on the phone
/// yet; a video plays only while its page is the one on screen.
class _MediaPage extends StatefulWidget {
  final MessageModel message;
  final bool active;
  final int quarterTurns;
  final VoidCallback onTap;

  const _MediaPage({
    super.key,
    required this.message,
    required this.active,
    required this.quarterTurns,
    required this.onTap,
  });

  @override
  State<_MediaPage> createState() => _MediaPageState();
}

class _MediaPageState extends State<_MediaPage> {
  final ChatRepository _repo = ChatRepository.instance;
  String? _path;
  bool _failed = false;
  VideoPlayerController? _video;

  bool get _isVideo => widget.message.type == MessageType.video;

  @override
  void initState() {
    super.initState();
    _path = _repo.localFilePath(widget.message);
    if (_path == null) {
      _fetch();
    } else if (_isVideo) {
      _initVideo();
    }
  }

  Future<void> _fetch() async {
    setState(() => _failed = false);
    final path = await _repo.downloadMedia(widget.message);
    if (!mounted) return;
    setState(() {
      _path = path;
      _failed = path == null;
    });
    if (path != null && _isVideo) _initVideo();
  }

  Future<void> _initVideo() async {
    final controller = VideoPlayerController.file(File(_path!));
    _video = controller;
    await controller.initialize();
    controller.addListener(_onVideo);
    if (!mounted) return;
    if (widget.active) await controller.play();
    setState(() {});
  }

  void _onVideo() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(_MediaPage old) {
    super.didUpdateWidget(old);
    // Swiped away: stop playing.
    if (old.active && !widget.active) _video?.pause();
  }

  @override
  void dispose() {
    _video?.removeListener(_onVideo);
    _video?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final path = _path;
    Widget child;
    if (path == null) {
      child = _failed
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.broken_image_outlined,
                  color: Colors.white54,
                  size: 48,
                ),
                const SizedBox(height: 10),
                TextButton(onPressed: _fetch, child: Text('Try again'.tr)),
              ],
            )
          : const CircularProgressIndicator(color: Colors.white);
      return GestureDetector(
        onTap: widget.onTap,
        child: Container(
          color: Colors.black,
          child: Center(child: child),
        ),
      );
    }

    if (_isVideo) {
      final v = _video;
      final ready = v != null && v.value.isInitialized;
      child = ready
          ? Stack(
              alignment: Alignment.center,
              children: [
                AspectRatio(
                  aspectRatio: v.value.aspectRatio,
                  child: VideoPlayer(v),
                ),
                GestureDetector(
                  onTap: () => v.value.isPlaying ? v.pause() : v.play(),
                  child: AnimatedOpacity(
                    opacity: v.value.isPlaying ? 0 : 1,
                    duration: const Duration(milliseconds: 200),
                    child: Container(
                      width: 64,
                      height: 64,
                      decoration: const BoxDecoration(
                        color: Colors.black54,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 38,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 90,
                  child: VideoProgressIndicator(
                    v,
                    allowScrubbing: true,
                    colors: const VideoProgressColors(
                      playedColor: AppColors.primary,
                      bufferedColor: Colors.white24,
                      backgroundColor: Colors.white12,
                    ),
                  ),
                ),
              ],
            )
          : const CircularProgressIndicator(color: Colors.white);
    } else {
      child = InteractiveViewer(
        minScale: 1,
        maxScale: 5,
        child: Image.file(
          File(path),
          fit: BoxFit.contain,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => const Icon(
            Icons.broken_image_outlined,
            color: Colors.white54,
            size: 48,
          ),
        ),
      );
    }
    return GestureDetector(
      onTap: widget.onTap,
      child: Container(
        color: Colors.black,
        alignment: Alignment.center,
        child: RotatedBox(quarterTurns: widget.quarterTurns, child: child),
      ),
    );
  }
}
