import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../config/app_colors.dart';
import '../../models/message_model.dart';
import '../../services/chat_repository.dart';
import '../../services/link_preview.dart';
import '../../widgets/chat/image_preview_dialog.dart';
import '../../widgets/common/animations.dart';

/// Everything shared in one chat, from this phone: photos and videos,
/// documents, links and voice messages. Tapping an item that is not a photo
/// returns its message id so the chat can scroll to it.
class ChatMediaScreen extends StatefulWidget {
  final String convId;
  final String title;

  const ChatMediaScreen({super.key, required this.convId, required this.title});

  @override
  State<ChatMediaScreen> createState() => _ChatMediaScreenState();
}

class _ChatMediaScreenState extends State<ChatMediaScreen> {
  final ChatRepository _repo = ChatRepository.instance;
  List<MessageModel>? _media, _docs, _links, _voice;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final results = await Future.wait([
      _repo.mediaOf(widget.convId, {
        MessageType.image,
        MessageType.video,
        MessageType.gif,
      }),
      _repo.mediaOf(widget.convId, {MessageType.file}),
      _repo.linksOf(widget.convId),
      _repo.mediaOf(widget.convId, {MessageType.audio}),
    ]);
    if (!mounted) return;
    setState(() {
      // View-once media never shows up here.
      _media = results[0].where((m) => m.extra['vo'] != true).toList();
      _docs = results[1];
      _links = results[2];
      _voice = results[3];
    });
  }

  static String _size(num? bytes) {
    if (bytes == null) return '';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).ceil()} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  Widget _empty(IconData icon, String text) => EmptyState(
    icon: icon,
    title: text,
    message: 'Items shared in this chat show here.'.tr,
  );

  Widget _mediaGrid() {
    final items = _media;
    if (items == null) return const Center(child: CircularProgressIndicator());
    if (items.isEmpty) {
      return _empty(Icons.photo_library_outlined, 'No photos or videos'.tr);
    }
    return GridView.builder(
      padding: const EdgeInsets.all(2),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 2,
        crossAxisSpacing: 2,
      ),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final m = items[i];
        final isVideo = m.type == MessageType.video;
        final local = isVideo
            ? _repo.localThumbPath(m)
            : _repo.localFilePath(m);
        return GestureDetector(
          onTap: () {
            final file = _repo.localFilePath(m);
            if (!isVideo && file != null) {
              Navigator.of(context).push(
                PageRouteBuilder(
                  opaque: true,
                  barrierColor: Colors.black,
                  pageBuilder: (_, _, _) => ImagePreviewDialog(
                    imageUrl: m.imageUrl ?? '',
                    isGif: m.type == MessageType.gif,
                    localPath: file,
                  ),
                  transitionsBuilder: (_, a, _, child) =>
                      FadeTransition(opacity: a, child: child),
                ),
              );
            } else {
              Navigator.pop(context, m.id);
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              local == null
                  ? ColoredBox(
                      color: AppColors.surfaceTint,
                      child: Icon(
                        isVideo ? Icons.videocam_rounded : Icons.image_rounded,
                        color: AppColors.textSecondary,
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
    );
  }

  Widget _list(
    List<MessageModel>? items,
    IconData icon,
    String emptyText,
    Widget Function(MessageModel m) tile,
  ) {
    if (items == null) return const Center(child: CircularProgressIndicator());
    if (items.isEmpty) return _empty(icon, emptyText);
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: items.length,
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 72),
      itemBuilder: (_, i) => tile(items[i]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final date = DateFormat('d MMM yyyy');
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title),
          bottom: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelColor: AppColors.primary,
            unselectedLabelColor: AppColors.textSecondary,
            indicatorColor: AppColors.primary,
            tabs: [
              Tab(text: 'Media'.tr),
              Tab(text: 'Docs'.tr),
              Tab(text: 'Links'.tr),
              Tab(text: 'Voice'.tr),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _mediaGrid(),
            _list(
              _docs,
              Icons.description_outlined,
              'No documents'.tr,
              (m) => ListTile(
                leading: const CircleAvatar(
                  child: Icon(Icons.insert_drive_file_rounded),
                ),
                title: Text(
                  (m.extra['name'] ?? m.content).toString(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${_size(m.extra['size'] as num?)} · ${date.format(m.timestamp)}',
                ),
                onTap: () => Navigator.pop(context, m.id),
              ),
            ),
            _list(_links, Icons.link_rounded, 'No links'.tr, (m) {
              final url = LinkPreview.firstUrl(m.content) ?? m.content;
              return ListTile(
                leading: const CircleAvatar(child: Icon(Icons.link_rounded)),
                title: Text(
                  url,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.primary),
                ),
                subtitle: Text(
                  m.content,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => launchUrl(
                  Uri.parse(url),
                  mode: LaunchMode.externalApplication,
                ),
                onLongPress: () => Navigator.pop(context, m.id),
              );
            }),
            _list(_voice, Icons.mic_none_rounded, 'No voice messages'.tr, (m) {
              final ms = (m.extra['d'] as num?)?.toInt() ?? 0;
              final d = Duration(milliseconds: ms);
              return ListTile(
                leading: const CircleAvatar(child: Icon(Icons.mic_rounded)),
                title: Text(
                  '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}',
                ),
                subtitle: Text(date.format(m.timestamp)),
                onTap: () => Navigator.pop(context, m.id),
              );
            }),
          ],
        ),
      ),
    );
  }
}
