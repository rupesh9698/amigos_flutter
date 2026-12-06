import 'dart:async';
import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/message_model.dart';
import '../../services/chat_repository.dart';
import '../../services/user_cache.dart';
import '../../widgets/chat/image_preview_dialog.dart';
import '../../widgets/common/animations.dart';

/// One shared album of a group: every photo the members added to it, from
/// this phone (each photo also appears in the chat when it is added).
class SharedAlbumScreen extends StatefulWidget {
  final String convId;
  final MessageModel album;

  /// Opens the picker and sends the chosen photos into the album; null when
  /// this user cannot post in the group.
  final Future<void> Function()? onAdd;

  /// Shows a photo's message in the chat.
  final ValueChanged<String>? onShowInChat;

  const SharedAlbumScreen({
    super.key,
    required this.convId,
    required this.album,
    this.onAdd,
    this.onShowInChat,
  });

  @override
  State<SharedAlbumScreen> createState() => _SharedAlbumScreenState();
}

class _SharedAlbumScreenState extends State<SharedAlbumScreen> {
  final ChatRepository _repo = ChatRepository.instance;
  List<MessageModel>? _photos;
  StreamSubscription<void>? _sub;
  final Set<String> _fetching = {};

  String get _title => (widget.album.extra['t'] ?? 'Album').toString();

  @override
  void initState() {
    super.initState();
    _load();
    _sub = _repo.watch(widget.convId).listen((_) => _load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final photos = await _repo.albumPhotos(widget.convId, widget.album.id);
    if (!mounted) return;
    setState(() => _photos = photos);
    // Opening the album means wanting to see it: fetch what is missing.
    for (final m in photos) {
      if (_repo.localFilePath(m) == null && _fetching.add(m.id)) {
        unawaited(
          (m.type == MessageType.video
                  ? _repo.downloadThumbnail(m)
                  : _repo.downloadMedia(m))
              .whenComplete(() {
                if (mounted) setState(() {});
              }),
        );
      }
    }
  }

  void _open(MessageModel m) {
    final file = _repo.localFilePath(m);
    if (m.type == MessageType.image && file != null) {
      Navigator.of(context).push(
        PageRouteBuilder(
          opaque: true,
          barrierColor: Colors.black,
          pageBuilder: (_, _, _) => ImagePreviewDialog(
            imageUrl: m.imageUrl ?? '',
            isGif: false,
            localPath: file,
          ),
          transitionsBuilder: (_, a, _, child) =>
              FadeTransition(opacity: a, child: child),
        ),
      );
    } else if (widget.onShowInChat != null) {
      // Videos play in the chat.
      Navigator.pop(context);
      widget.onShowInChat!(m.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final photos = _photos;
    final creator =
        UserCache.instance.peek(widget.album.senderId)?.name ?? '';
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_title, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(
              photos == null
                  ? ''
                  : '${photos.length} ${photos.length == 1 ? 'photo'.tr : 'photos'.tr}'
                        '${creator.isEmpty ? '' : ' · ${'by'.tr} $creator'}',
              style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
      floatingActionButton: widget.onAdd == null
          ? null
          : FloatingActionButton.extended(
              onPressed: widget.onAdd,
              icon: const Icon(Icons.add_photo_alternate_rounded),
              label: Text('Add photos'.tr),
            ),
      body: photos == null
          ? const Center(child: CircularProgressIndicator())
          : photos.isEmpty
          ? EmptyState(
              icon: Icons.photo_album_outlined,
              title: 'No photos yet'.tr,
              message: 'Everyone in the group can add photos to this album.'
                  .tr,
            )
          : GridView.builder(
              padding: const EdgeInsets.fromLTRB(2, 2, 2, 90),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 2,
                crossAxisSpacing: 2,
              ),
              itemCount: photos.length,
              itemBuilder: (context, i) {
                final m = photos[i];
                final isVideo = m.type == MessageType.video;
                final local = isVideo
                    ? _repo.localThumbPath(m)
                    : _repo.localFilePath(m);
                return GestureDetector(
                  onTap: () => _open(m),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      local == null
                          ? ColoredBox(
                              color: AppColors.surfaceTint,
                              child: const Center(
                                child: SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              ),
                            )
                          : Image.file(
                              File(local),
                              fit: BoxFit.cover,
                              cacheWidth: 300,
                              errorBuilder: (_, _, _) =>
                                  ColoredBox(color: AppColors.surfaceTint),
                            ),
                      if (isVideo)
                        const Positioned(
                          left: 6,
                          bottom: 6,
                          child: Icon(
                            Icons.play_circle_fill_rounded,
                            color: Colors.white,
                            size: 22,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}
