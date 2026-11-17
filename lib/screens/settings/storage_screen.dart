import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../config/app_colors.dart';
import '../../models/message_model.dart';
import '../../services/chat_repository.dart';
import '../../services/firestore_service.dart';
import '../../services/user_cache.dart';
import '../../widgets/common/animations.dart';
import '../../widgets/common/list_card.dart';

/// Kinds of files shown in Manage storage.
enum _Kind { photos, videos, voice, documents, stickers }

extension on _Kind {
  String get label => switch (this) {
    _Kind.photos => 'Photos'.tr,
    _Kind.videos => 'Videos'.tr,
    _Kind.voice => 'Voice messages'.tr,
    _Kind.documents => 'Documents'.tr,
    _Kind.stickers => 'Stickers and GIFs'.tr,
  };

  IconData get icon => switch (this) {
    _Kind.photos => Icons.image_rounded,
    _Kind.videos => Icons.videocam_rounded,
    _Kind.voice => Icons.mic_rounded,
    _Kind.documents => Icons.description_rounded,
    _Kind.stickers => Icons.emoji_emotions_rounded,
  };

  Color get color => switch (this) {
    _Kind.photos => const Color(0xFF6C63FF),
    _Kind.videos => const Color(0xFFFF6B8B),
    _Kind.voice => const Color(0xFF22B07D),
    _Kind.documents => const Color(0xFFFFA63D),
    _Kind.stickers => const Color(0xFF2FA4E7),
  };

  bool get visual =>
      this == _Kind.photos || this == _Kind.videos || this == _Kind.stickers;
}

_Kind _kindOf(MessageType t) => switch (t) {
  MessageType.image => _Kind.photos,
  MessageType.video => _Kind.videos,
  MessageType.audio => _Kind.voice,
  MessageType.gif || MessageType.sticker => _Kind.stickers,
  _ => _Kind.documents,
};

String _size(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

int _sum(Iterable<StoredFile> files) =>
    files.fold<int>(0, (total, f) => total + f.bytes);

/// Settings → Manage storage: what Amigos keeps on this phone, by kind and
/// by chat, with ways to review and free space.
class StorageScreen extends StatefulWidget {
  const StorageScreen({super.key});

  @override
  State<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends State<StorageScreen> {
  static const int _largeBytes = 5 * 1024 * 1024;

  final ChatRepository _repo = ChatRepository.instance;
  List<StoredFile>? _files;
  ({int database, int thumbnails, int stories})? _other;
  final Map<String, String> _titles = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final results = await Future.wait([
      _repo.storedFiles(),
      _repo.otherUsage(),
    ]);
    if (!mounted) return;
    setState(() {
      _files = results[0] as List<StoredFile>;
      _other = results[1] as ({int database, int thumbnails, int stories});
    });
    _loadTitles();
  }

  Future<void> _loadTitles() async {
    final me = _repo.uid;
    for (final convId in {for (final f in _files ?? <StoredFile>[]) f.convId}) {
      if (_titles.containsKey(convId)) continue;
      final f = _files!.firstWhere((x) => x.convId == convId);
      String title;
      if (f.isGroup) {
        title = (await FirestoreService().getGroup(convId))?.name ?? 'Group';
      } else {
        final other = convId
            .split('_')
            .firstWhere((x) => x != me, orElse: () => '');
        title = (await UserCache.instance.get(other))?.name ?? 'Chat'.tr;
      }
      if (mounted) setState(() => _titles[convId] = title);
    }
  }

  Future<void> _review(String title, List<StoredFile> files) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            _ReviewScreen(title: title, files: files, titles: _titles),
      ),
    );
    if (changed == true) await _load();
  }

  Future<void> _clearStories() async {
    await _repo.clearStoryCache();
    await _load();
    if (mounted) showAppSnack(context, 'Story cache cleared'.tr, success: true);
  }

  @override
  Widget build(BuildContext context) {
    final files = _files;
    final other = _other;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text('Manage storage'.tr)),
      body: files == null || other == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(onRefresh: _load, child: _body(files, other)),
    );
  }

  Widget _body(
    List<StoredFile> files,
    ({int database, int thumbnails, int stories}) other,
  ) {
    final byKind = <_Kind, List<StoredFile>>{
      for (final k in _Kind.values) k: [],
    };
    for (final f in files) {
      byKind[_kindOf(f.type)]!.add(f);
    }
    final media = _sum(files);
    final extra = other.database + other.thumbnails + other.stories;
    final total = media + extra;
    final large = files.where((f) => f.bytes >= _largeBytes).toList();

    final byChat = <String, List<StoredFile>>{};
    for (final f in files) {
      byChat.putIfAbsent(f.convId, () => []).add(f);
    }
    final chats = byChat.entries.toList()
      ..sort((a, b) => _sum(b.value).compareTo(_sum(a.value)));

    // Segments of the bar: each kind, then everything else.
    final segments = <(Color, int)>[
      for (final k in _Kind.values) (k.color, _sum(byKind[k]!)),
      (AppColors.textSecondary.withValues(alpha: 0.45), extra),
    ];

    return ListView(
      padding: EdgeInsets.fromLTRB(
        0,
        8,
        0,
        MediaQuery.paddingOf(context).bottom + 24,
      ),
      children: [
        // ── Total ────────────────────────────────────────────────────────
        Container(
          margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: AppColors.divider),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Used by Amigos on this phone'.tr,
                style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
              ),
              const SizedBox(height: 4),
              Text(
                _size(total),
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 14),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  height: 12,
                  child: total == 0
                      ? ColoredBox(color: AppColors.divider)
                      : Row(
                          children: [
                            for (final (color, bytes) in segments)
                              if (bytes > 0)
                                Expanded(
                                  flex: (bytes * 1000 ~/ total).clamp(1, 1000),
                                  child: ColoredBox(color: color),
                                ),
                          ],
                        ),
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 14,
                runSpacing: 8,
                children: [
                  for (final k in _Kind.values)
                    _legend(k.color, k.label, _sum(byKind[k]!)),
                  _legend(
                    AppColors.textSecondary.withValues(alpha: 0.45),
                    'Chats and cache'.tr,
                    extra,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '${files.length} ${'files kept on this phone'.tr}',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
              ),
            ],
          ),
        ),

        // ── Review ───────────────────────────────────────────────────────
        _header('Review and delete'.tr),
        ListCard(
          child: ListTile(
            leading: _badge(Icons.sd_card_alert_rounded, AppColors.error),
            title: Text('Larger than 5 MB'.tr),
            subtitle: Text('${large.length} · ${_size(_sum(large))}'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: large.isEmpty
                ? null
                : () => _review('Larger than 5 MB'.tr, large),
          ),
        ),
        for (final k in _Kind.values)
          ListCard(
            child: ListTile(
              leading: _badge(k.icon, k.color),
              title: Text(k.label),
              subtitle: Text(
                '${byKind[k]!.length} · ${_size(_sum(byKind[k]!))}',
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: byKind[k]!.isEmpty
                  ? null
                  : () => _review(k.label, byKind[k]!),
            ),
          ),

        // ── Other ────────────────────────────────────────────────────────
        _header('Other'.tr),
        ListCard(
          child: ListTile(
            leading: _badge(Icons.storage_rounded, AppColors.primary),
            title: Text('Chat history'.tr),
            subtitle: Text(
              '${_size(other.database)} · ${'messages are kept here, encrypted backups are separate'.tr}',
            ),
          ),
        ),
        ListCard(
          child: ListTile(
            leading: _badge(Icons.auto_stories_rounded, AppColors.primary),
            title: Text('Story cache'.tr),
            subtitle: Text(_size(other.stories)),
            trailing: other.stories == 0
                ? null
                : TextButton(onPressed: _clearStories, child: Text('Clear'.tr)),
          ),
        ),
        ListCard(
          child: ListTile(
            leading: _badge(
              Icons.photo_size_select_small_rounded,
              AppColors.primary,
            ),
            title: Text('Video thumbnails'.tr),
            subtitle: Text(_size(other.thumbnails)),
          ),
        ),

        // ── Chats ────────────────────────────────────────────────────────
        if (chats.isNotEmpty) _header('Chats'.tr),
        for (final (i, entry) in chats.indexed)
          FadeSlideIn(
            index: i,
            child: _chatRow(entry.key, entry.value, _sum(chats.first.value)),
          ),
      ],
    );
  }

  Widget _chatRow(String convId, List<StoredFile> files, int largest) {
    final bytes = _sum(files);
    final kinds = <_Kind, int>{};
    for (final f in files) {
      final k = _kindOf(f.type);
      kinds[k] = (kinds[k] ?? 0) + 1;
    }
    final title = _titles[convId] ?? '…';
    return ListCard(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: AppColors.surfaceTint,
          child: Icon(
            files.first.isGroup ? Icons.groups_rounded : Icons.person_rounded,
            color: AppColors.primary,
          ),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            Text(
              _size(bytes),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: largest == 0 ? 0 : bytes / largest,
                minHeight: 5,
                backgroundColor: AppColors.divider,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 10,
              children: [
                for (final e in kinds.entries)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(e.key.icon, size: 13, color: e.key.color),
                      const SizedBox(width: 3),
                      Text('${e.value}', style: const TextStyle(fontSize: 12)),
                    ],
                  ),
              ],
            ),
          ],
        ),
        onTap: () => _review(title, files),
      ),
    );
  }

  Widget _legend(Color color, String label, int bytes) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 5),
      Text(
        '$label  ${_size(bytes)}',
        style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
      ),
    ],
  );

  Widget _badge(IconData icon, Color color) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.13),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Icon(icon, color: color, size: 22),
  );

  Widget _header(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(22, 16, 22, 6),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: AppColors.primary,
      ),
    ),
  );
}

/// A set of files, largest first, to select and delete.
class _ReviewScreen extends StatefulWidget {
  final String title;
  final List<StoredFile> files;
  final Map<String, String> titles;

  const _ReviewScreen({
    required this.title,
    required this.files,
    required this.titles,
  });

  @override
  State<_ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<_ReviewScreen> {
  late List<StoredFile> _files = [...widget.files];
  final Set<String> _selected = {};
  bool _newestFirst = false;
  bool _changed = false;

  List<StoredFile> get _sorted => [..._files]
    ..sort(
      (a, b) =>
          _newestFirst ? b.time.compareTo(a.time) : b.bytes.compareTo(a.bytes),
    );

  void _toggle(StoredFile f) => setState(() {
    if (!_selected.remove(f.id)) _selected.add(f.id);
  });

  Future<void> _delete() async {
    final picked = _files.where((f) => _selected.contains(f.id)).toList();
    if (picked.isEmpty) return;
    final starred = picked.where((f) => f.starred).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(
          '${'Delete'.tr} ${picked.length} ${picked.length == 1 ? 'item'.tr : 'items'.tr}?',
        ),
        content: Text(
          '${'Frees'.tr} ${_size(_sum(picked))}. ${'The messages stay in the chat; the files are removed from this phone.'.tr}'
          '${starred > 0 ? '\n\n$starred ${'of them are starred.'.tr}' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: Text('Cancel'.tr),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(d, true),
            child: Text('Delete'.tr),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ChatRepository.instance.freeFiles(picked);
    if (!mounted) return;
    setState(() {
      _files = _files.where((f) => !_selected.contains(f.id)).toList();
      _selected.clear();
      _changed = true;
    });
    showAppSnack(context, 'Space freed'.tr, success: true);
  }

  @override
  Widget build(BuildContext context) {
    final files = _sorted;
    final all = files.isNotEmpty && _selected.length == files.length;
    final visual = files.every((f) => _kindOf(f.type).visual);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          title: Text(_selected.isEmpty ? widget.title : '${_selected.length}'),
          actions: [
            PopupMenuButton<String>(
              icon: const Icon(Icons.sort_rounded),
              onSelected: (v) => setState(() => _newestFirst = v == 'new'),
              itemBuilder: (_) => [
                CheckedPopupMenuItem(
                  value: 'size',
                  checked: !_newestFirst,
                  child: Text('Largest first'.tr),
                ),
                CheckedPopupMenuItem(
                  value: 'new',
                  checked: _newestFirst,
                  child: Text('Newest first'.tr),
                ),
              ],
            ),
            IconButton(
              tooltip: all ? 'Select none'.tr : 'Select all'.tr,
              icon: Icon(
                all ? Icons.deselect_rounded : Icons.select_all_rounded,
              ),
              onPressed: () => setState(() {
                if (all) {
                  _selected.clear();
                } else {
                  _selected.addAll(files.map((f) => f.id));
                }
              }),
            ),
          ],
        ),
        body: files.isEmpty
            ? EmptyState(
                icon: Icons.check_circle_outline_rounded,
                title: 'Nothing left here'.tr,
                message: 'All of these files have been removed.'.tr,
              )
            : visual
            ? GridView.builder(
                padding: const EdgeInsets.all(4),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 4,
                  crossAxisSpacing: 4,
                ),
                itemCount: files.length,
                itemBuilder: (_, i) => _tile(files[i]),
              )
            : ListView.builder(
                itemCount: files.length,
                itemBuilder: (_, i) => _row(files[i]),
              ),
        bottomNavigationBar: _selected.isEmpty
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: SizedBox(
                    height: 50,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.error,
                      ),
                      onPressed: _delete,
                      icon: const Icon(Icons.delete_outline_rounded),
                      label: Text(
                        '${'Delete'.tr} · ${_size(_sum(_files.where((f) => _selected.contains(f.id))))}',
                      ),
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _tile(StoredFile f) {
    final on = _selected.contains(f.id);
    final isVideo = f.type == MessageType.video;
    final thumb = isVideo
        ? ChatRepository.instance.localThumbPath(
            MessageModel(
              id: f.id,
              convId: f.convId,
              senderId: '',
              content: '',
              type: f.type,
              timestamp: f.time,
            ),
          )
        : f.path;
    return GestureDetector(
      onTap: () => _toggle(f),
      child: Stack(
        fit: StackFit.expand,
        children: [
          thumb == null
              ? ColoredBox(
                  color: AppColors.surfaceTint,
                  child: Icon(
                    _kindOf(f.type).icon,
                    color: AppColors.textSecondary,
                  ),
                )
              : Image.file(
                  File(thumb),
                  fit: BoxFit.cover,
                  cacheWidth: 240,
                  errorBuilder: (_, _, _) => ColoredBox(
                    color: AppColors.surfaceTint,
                    child: Icon(
                      _kindOf(f.type).icon,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
          // Size (and a play mark on videos) along the bottom.
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(6, 10, 6, 4),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black54],
                ),
              ),
              child: Row(
                children: [
                  if (isVideo)
                    const Icon(
                      Icons.play_arrow_rounded,
                      size: 14,
                      color: Colors.white,
                    ),
                  if (f.starred)
                    const Icon(
                      Icons.star_rounded,
                      size: 13,
                      color: Colors.amber,
                    ),
                  const Spacer(),
                  Text(
                    _size(f.bytes),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (on) Container(color: AppColors.primary.withValues(alpha: 0.35)),
          Positioned(
            top: 6,
            right: 6,
            child: Icon(
              on ? Icons.check_circle_rounded : Icons.circle_outlined,
              color: Colors.white,
              size: 22,
              shadows: const [Shadow(blurRadius: 4, color: Colors.black45)],
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(StoredFile f) {
    final on = _selected.contains(f.id);
    final kind = _kindOf(f.type);
    return ListCard(
      selected: on,
      child: ListTile(
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: kind.color.withValues(alpha: 0.13),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(kind.icon, color: kind.color),
        ),
        title: Text(
          widget.titles[f.convId] ?? kind.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          '${_size(f.bytes)} · ${DateFormat.yMMMd().format(f.time)}'
          '${f.starred ? ' · ★' : ''}',
        ),
        trailing: Checkbox(
          value: on,
          activeColor: AppColors.primary,
          onChanged: (_) => _toggle(f),
        ),
        onTap: () => _toggle(f),
      ),
    );
  }
}
