import 'dart:async';
import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/message_model.dart';
import '../../services/chat_repository.dart';

/// The bubble of a shared album in a group: its title, how many photos it
/// has and the newest few; tapping it opens the album.
class SharedAlbumCard extends StatefulWidget {
  final MessageModel album;
  final bool isSent;
  final Widget footer;
  final Widget? senderLabel;
  final VoidCallback? onOpen;

  const SharedAlbumCard({
    super.key,
    required this.album,
    required this.isSent,
    required this.footer,
    this.senderLabel,
    this.onOpen,
  });

  @override
  State<SharedAlbumCard> createState() => _SharedAlbumCardState();
}

class _SharedAlbumCardState extends State<SharedAlbumCard> {
  final ChatRepository _repo = ChatRepository.instance;
  List<MessageModel> _photos = const [];
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = _repo.watch(widget.album.convId).listen((_) => _load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final photos = await _repo.albumPhotos(
      widget.album.convId,
      widget.album.id,
    );
    if (mounted) setState(() => _photos = photos);
  }

  @override
  Widget build(BuildContext context) {
    final fg = widget.isSent ? Colors.white : AppColors.textPrimary;
    final soft = widget.isSent
        ? Colors.white.withValues(alpha: 0.75)
        : AppColors.textSecondary;
    final tint = widget.isSent
        ? Colors.white.withValues(alpha: 0.18)
        : AppColors.surfaceTint;
    final title = (widget.album.extra['t'] ?? 'Album').toString();
    final shown = [
      for (final m in _photos)
        if ((m.type == MessageType.video
                ? _repo.localThumbPath(m)
                : _repo.localFilePath(m)) !=
            null)
          m,
    ].take(4).toList();

    // Each tile fills its part of the collage, with or without a photo.
    Widget cell(int i) => SizedBox.expand(child: _cell(i, shown, tint, soft));
    return _card(context, cell, title, fg, soft);
  }

  Widget _cell(int i, List<MessageModel> shown, Color tint, Color soft) {
    if (i >= shown.length) {
      return ColoredBox(
        color: tint,
        child: Icon(Icons.photo_outlined, color: soft, size: 22),
      );
    }
    final m = shown[i];
    final path = m.type == MessageType.video
        ? _repo.localThumbPath(m)!
        : _repo.localFilePath(m)!;
    return Image.file(
      File(path),
      fit: BoxFit.cover,
      cacheWidth: 200,
      errorBuilder: (_, _, _) => ColoredBox(color: tint),
    );
  }

  Widget _card(
    BuildContext context,
    Widget Function(int) cell,
    String title,
    Color fg,
    Color soft,
  ) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onOpen,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
        child: SizedBox(
          width: 240,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              ?widget.senderLabel,
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: AspectRatio(
                  aspectRatio: 1.6,
                  child: Row(
                    children: [
                      Expanded(child: cell(0)),
                      const SizedBox(width: 2),
                      Expanded(
                        child: Column(
                          children: [
                            Expanded(child: cell(1)),
                            const SizedBox(height: 2),
                            Expanded(child: cell(2)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.photo_album_rounded, size: 18, color: fg),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: fg,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                _photos.isEmpty
                    ? 'Shared album · tap to add photos'.tr
                    : '${'Shared album'.tr} · ${_photos.length} '
                          '${_photos.length == 1 ? 'photo'.tr : 'photos'.tr}',
                style: TextStyle(fontSize: 12.5, color: soft),
              ),
              const SizedBox(height: 2),
              Align(alignment: Alignment.centerRight, child: widget.footer),
            ],
          ),
        ),
      ),
    );
  }
}
