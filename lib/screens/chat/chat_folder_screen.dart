import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/app_settings.dart';
import '../../services/user_cache.dart';
import '../../widgets/common/animations.dart';

/// A chat or group that can be put in a folder.
class FolderChoice {
  final String id;
  final bool isGroup;

  /// The other person (1:1 chats).
  final String? peerUid;

  /// Group name / picture (groups).
  final String? name;
  final String? image;

  const FolderChoice({
    required this.id,
    required this.isGroup,
    this.peerUid,
    this.name,
    this.image,
  });
}

/// Makes a new chat folder, or edits / deletes [folder].
Future<void> editChatFolder(
  BuildContext context, {
  ChatFolder? folder,
  required List<FolderChoice> choices,
}) {
  final settings = AppSettings.instance;
  if (folder == null && settings.folders.length >= AppSettings.maxFolders) {
    showAppSnack(
      context,
      '${'You can make up to'.tr} ${AppSettings.maxFolders} ${'folders'.tr}',
    );
    return Future.value();
  }
  return Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => ChatFolderScreen(folder: folder, choices: choices),
    ),
  );
}

class ChatFolderScreen extends StatefulWidget {
  final ChatFolder? folder;
  final List<FolderChoice> choices;

  const ChatFolderScreen({super.key, this.folder, required this.choices});

  @override
  State<ChatFolderScreen> createState() => _ChatFolderScreenState();
}

class _ChatFolderScreenState extends State<ChatFolderScreen> {
  late final TextEditingController _name = TextEditingController(
    text: widget.folder?.name ?? '',
  );
  late final Set<String> _chats = {...?widget.folder?.chats};

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool get _canSave => _name.text.trim().isNotEmpty;

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    await AppSettings.instance.saveFolder(
      ChatFolder(
        id:
            widget.folder?.id ??
            DateTime.now().microsecondsSinceEpoch.toRadixString(36),
        name: name.length > 24 ? name.substring(0, 24) : name,
        chats: _chats,
      ),
    );
    if (mounted) Navigator.pop(context);
  }

  Future<void> _delete() async {
    final folder = widget.folder;
    if (folder == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete this folder?'.tr),
        content: Text(
          'The chats stay in your chat list; only the folder goes.'.tr,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete'.tr),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await AppSettings.instance.deleteFolder(folder.id);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.folder == null ? 'New folder'.tr : 'Edit folder'.tr),
        actions: [
          if (widget.folder != null)
            IconButton(
              tooltip: 'Delete folder'.tr,
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: _delete,
            ),
          TextButton(
            onPressed: _canSave ? _save : null,
            child: Text('Save'.tr),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _name,
              autofocus: widget.folder == null,
              maxLength: 24,
              textCapitalization: TextCapitalization.sentences,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Folder name'.tr,
                hintText: 'Family, Work…'.tr,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Text(
              '${'Chats in this folder'.tr} (${_chats.length})',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          if (widget.choices.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'No chats yet'.tr,
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textSecondary),
              ),
            ),
          for (final c in widget.choices)
            _ChoiceRow(
              choice: c,
              selected: _chats.contains(c.id),
              onChanged: (on) =>
                  setState(() => on ? _chats.add(c.id) : _chats.remove(c.id)),
            ),
        ],
      ),
    );
  }
}

class _ChoiceRow extends StatelessWidget {
  final FolderChoice choice;
  final bool selected;
  final ValueChanged<bool> onChanged;

  const _ChoiceRow({
    required this.choice,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    Widget row(String name, String? image) => CheckboxListTile(
      value: selected,
      onChanged: (v) => onChanged(v ?? false),
      secondary: AppAvatar(
        imageUrl: image,
        name: name,
        radius: 20,
        fallbackIcon: choice.isGroup ? Icons.groups_rounded : null,
      ),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
    );

    if (choice.isGroup) return row(choice.name ?? '', choice.image);
    final uid = choice.peerUid ?? '';
    return StreamBuilder(
      stream: UserCache.instance.watch(uid),
      initialData: UserCache.instance.peek(uid),
      builder: (context, snap) =>
          row(snap.data?.name ?? '…', snap.data?.profilePic),
    );
  }
}
