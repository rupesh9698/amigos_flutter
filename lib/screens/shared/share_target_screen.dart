import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:amigos_native/amigos_native.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/notification_service.dart';
import '../../models/group_model.dart';
import '../../models/message_model.dart';
import '../../models/user_model.dart';
import '../../services/chat_repository.dart';
import '../../services/firestore_service.dart';
import '../../services/storage_service.dart';
import '../../widgets/common/animations.dart';
import '../../widgets/common/list_card.dart';
import '../post/add_post_screen.dart';

/// One file another app shared with Amigos (already copied into our cache).
class SharedFile {
  final String path;
  final String name;
  final String mime;

  const SharedFile(this.path, this.name, this.mime);

  bool get isImage => mime.startsWith('image/');
  bool get isVideo => mime.startsWith('video/');
}

/// What another app shared: text / a link and / or files.
class SharedContent {
  final String text;
  final List<SharedFile> files;

  const SharedContent({required this.text, required this.files});

  bool get isEmpty => text.trim().isEmpty && files.isEmpty;

  /// A single photo or video can also go to the story.
  bool get fitsStory =>
      files.length == 1 && (files.first.isImage || files.first.isVideo);

  static SharedContent? fromJson(String raw) {
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final subject = (map['subject'] ?? '').toString().trim();
      var text = (map['text'] ?? '').toString().trim();
      // Many apps put the page title in the subject and the link in text.
      if (subject.isNotEmpty && !text.contains(subject)) {
        text = text.isEmpty ? subject : '$subject\n$text';
      }
      final files = [
        for (final f in (map['files'] as List? ?? const []))
          if (f is Map && File('${f['path']}').existsSync())
            SharedFile(
              '${f['path']}',
              '${f['name'] ?? 'file'}',
              '${f['mime'] ?? 'application/octet-stream'}',
            ),
      ];
      final content = SharedContent(text: text, files: files);
      return content.isEmpty ? null : content;
    } catch (_) {
      return null;
    }
  }
}

/// Picks up "Share → Amigos" from other apps: checked when the home screen
/// opens and whenever the app comes back to the front.
class ShareIntake {
  ShareIntake._();

  static bool _open = false;

  static Future<void> check() async {
    if (_open || FirebaseAuth.instance.currentUser == null) return;
    final raw = await AmigosNative.takeShare();
    if (raw == null) return;
    final content = SharedContent.fromJson(raw);
    final nav = NotificationService.navigatorKey.currentState;
    if (content == null || nav == null) return;
    _open = true;
    try {
      await nav.push(
        MaterialPageRoute(builder: (_) => ShareTargetScreen(content: content)),
      );
    } finally {
      _open = false;
    }
  }
}

/// Choose the chats, groups or story to send shared content to.
class ShareTargetScreen extends StatefulWidget {
  final SharedContent content;

  const ShareTargetScreen({super.key, required this.content});

  @override
  State<ShareTargetScreen> createState() => _ShareTargetScreenState();
}

class _ShareTargetScreenState extends State<ShareTargetScreen> {
  static const int _maxTargets = 10;

  final FirestoreService _firestore = FirestoreService();
  final StorageService _storage = StorageService();
  final String _me = FirebaseAuth.instance.currentUser!.uid;
  final TextEditingController _message = TextEditingController();

  List<UserModel> _friends = [];
  List<GroupModel> _groups = [];

  /// `u:uid` or `g:groupId`.
  final Set<String> _selected = {};
  bool _loading = true;
  bool _sending = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _message.text = widget.content.text;
    _load();
  }

  @override
  void dispose() {
    _friendsSub?.cancel();
    _groupsSub?.cancel();
    _message.dispose();
    super.dispose();
  }

  StreamSubscription<List<UserModel>>? _friendsSub;
  StreamSubscription<List<GroupModel>>? _groupsSub;
  bool _friendsIn = false;
  bool _groupsIn = false;

  /// Friends and groups load side by side and appear as each arrives,
  /// keeping up to date afterwards. A one-off read of both, one after the
  /// other, could leave the screen on a spinner when either was slow.
  void _load() {
    _friendsSub = _firestore.streamFriends(_me).listen((friends) {
      if (!mounted) return;
      setState(() {
        _friends = friends;
        _friendsIn = true;
        _loading = !(_friendsIn && _groupsIn) && _friends.isEmpty;
      });
    }, onError: (_) => _arrived(friends: true));
    _groupsSub = _firestore.streamUserGroups(_me).listen((groups) {
      if (!mounted) return;
      setState(() {
        _groups = groups;
        _groupsIn = true;
        _loading = !(_friendsIn && _groupsIn) && _friends.isEmpty;
      });
    }, onError: (_) => _arrived(groups: true));
    // Friends saved on the phone show at once; this only caps the spinner
    // when the network is very slow (6 s said "No chats found" while the
    // friends were still on their way after a cold start).
    Future<void>.delayed(const Duration(seconds: 20), () {
      if (mounted && _loading) setState(() => _loading = false);
    });
  }

  void _arrived({bool friends = false, bool groups = false}) {
    if (!mounted) return;
    setState(() {
      _friendsIn |= friends;
      _groupsIn |= groups;
      if (_friendsIn && _groupsIn) _loading = false;
    });
  }

  void _toggle(String key) {
    setState(() {
      if (!_selected.remove(key)) {
        if (_selected.length >= _maxTargets) {
          showAppSnack(
            context,
            'You can share with up to 10 chats'.tr,
            error: true,
          );
          return;
        }
        _selected.add(key);
      }
    });
  }

  Future<void> _toStory() async {
    final f = widget.content.files.first;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) =>
            AddPostScreen(initialFile: File(f.path), initialIsVideo: f.isVideo),
      ),
    );
  }

  Future<void> _send() async {
    if (_selected.isEmpty || _sending) return;
    setState(() => _sending = true);
    final repo = ChatRepository.instance;
    final text = _message.text.trim();
    final files = widget.content.files;
    var failed = 0;
    try {
      // Video covers are made once, not per chat.
      final covers = <String, dynamic>{};
      for (final f in files.where((f) => f.isVideo)) {
        covers[f.path] = await _storage.videoThumbnailBytes(f.path);
      }
      for (final key in _selected) {
        final isGroup = key.startsWith('g:');
        final id = key.substring(2);
        final convId = isGroup ? id : ChatRepository.chatIdFor(_me, id);
        final List<String> recipients;
        if (isGroup) {
          final group = _groups.where((g) => g.id == id).firstOrNull;
          if (group == null) continue;
          recipients = group.members.where((u) => u != _me).toList();
        } else {
          recipients = [id];
        }
        // The text rides as the caption of the first photo / video; a link
        // or anything else goes as its own message.
        var captionUsed = false;
        for (final f in files) {
          try {
            final type = f.isImage
                ? MessageType.image
                : f.isVideo
                ? MessageType.video
                : MessageType.file;
            final caption =
                !captionUsed && (f.isImage || f.isVideo) && files.length == 1
                ? text
                : '';
            if (caption.isNotEmpty) captionUsed = true;
            final file = File(f.path);
            await repo.send(
              convId: convId,
              isGroup: isGroup,
              recipients: recipients,
              type: type,
              text: type == MessageType.file ? f.name : caption,
              localFile: file,
              localThumbnail: f.isVideo ? covers[f.path] : null,
              extra: type == MessageType.file
                  ? {'name': f.name, 'size': await file.length()}
                  : const {},
            );
          } catch (_) {
            failed++;
          }
        }
        if (text.isNotEmpty && !captionUsed) {
          await repo.send(
            convId: convId,
            isGroup: isGroup,
            recipients: recipients,
            type: MessageType.text,
            text: text,
          );
        }
      }
      if (!mounted) return;
      Navigator.of(context).pop();
      showAppSnack(
        context,
        failed > 0 ? 'Some items could not be sent'.tr : 'Sent'.tr,
        error: failed > 0,
      );
    } catch (_) {
      if (mounted) {
        setState(() => _sending = false);
        showAppSnack(context, 'Could not send. Try again.'.tr, error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.toLowerCase();
    final friends = _friends
        .where(
          (f) =>
              f.name.toLowerCase().contains(q) ||
              f.username.toLowerCase().contains(q),
        )
        .toList();
    final groups = _groups
        .where((g) => g.name.toLowerCase().contains(q))
        .toList();

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(
          _selected.isEmpty
              ? 'Send to'.tr
              : '${_selected.length} ${'selected'.tr}',
        ),
      ),
      body: Column(
        children: [
          _preview(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: TextField(
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                hintText: 'Search chats...'.tr,
                prefixIcon: Icon(Icons.search, color: AppColors.textSecondary),
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : ListView(
                    padding: const EdgeInsets.only(bottom: 16),
                    children: [
                      if (widget.content.fitsStory && q.isEmpty)
                        ListCard(
                          child: ListTile(
                            onTap: _sending ? null : _toStory,
                            leading: CircleAvatar(
                              radius: 24,
                              backgroundColor: AppColors.primary.withValues(
                                alpha: 0.15,
                              ),
                              child: Icon(
                                Icons.auto_awesome_rounded,
                                color: AppColors.primary,
                              ),
                            ),
                            title: Text(
                              'My story'.tr,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text('Share to your story'.tr),
                            trailing: const Icon(Icons.chevron_right_rounded),
                          ),
                        ),
                      if (friends.isNotEmpty) _header('Friends'.tr),
                      for (final f in friends)
                        _tile(
                          name: f.name,
                          subtitle: f.handle,
                          image: f.profilePic,
                          selected: _selected.contains('u:${f.uid}'),
                          onTap: () => _toggle('u:${f.uid}'),
                        ),
                      if (groups.isNotEmpty) _header('Groups'.tr),
                      for (final g in groups)
                        _tile(
                          name: g.name,
                          subtitle: '${g.members.length} ${'members'.tr}',
                          image: g.image,
                          group: true,
                          selected: _selected.contains('g:${g.id}'),
                          onTap: () => _toggle('g:${g.id}'),
                        ),
                      if (friends.isEmpty && groups.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(32),
                          child: Center(
                            child: Text(
                              'No chats found.'.tr,
                              style: TextStyle(color: AppColors.textSecondary),
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ],
      ),
      floatingActionButton: _selected.isEmpty
          ? null
          : FloatingActionButton(
              onPressed: _sending ? null : _send,
              backgroundColor: AppColors.primary,
              child: _sending
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.send_rounded, color: Colors.white),
            ),
    );
  }

  Widget _preview() {
    final files = widget.content.files;
    final media = files.where((f) => f.isImage).take(4).toList();
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (files.isNotEmpty)
            Row(
              children: [
                for (final f in media)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.file(
                        File(f.path),
                        width: 56,
                        height: 56,
                        fit: BoxFit.cover,
                        cacheWidth: 168,
                        errorBuilder: (_, _, _) => _fileIcon(f),
                      ),
                    ),
                  ),
                if (media.isEmpty) _fileIcon(files.first),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    files.length == 1
                        ? files.first.name
                        : '${files.length} ${'files'.tr}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          if (files.isNotEmpty) const SizedBox(height: 8),
          TextField(
            controller: _message,
            minLines: 1,
            maxLines: 4,
            decoration: InputDecoration(
              hintText: files.isEmpty
                  ? 'Message'.tr
                  : 'Add a message (optional)'.tr,
              isDense: true,
            ),
          ),
        ],
      ),
    );
  }

  Widget _fileIcon(SharedFile f) => Container(
    width: 56,
    height: 56,
    decoration: BoxDecoration(
      color: AppColors.primary.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Icon(
      f.isVideo
          ? Icons.videocam_rounded
          : f.mime.startsWith('audio/')
          ? Icons.audiotrack_rounded
          : Icons.insert_drive_file_rounded,
      color: AppColors.primary,
    ),
  );

  Widget _header(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: AppColors.textSecondary,
      ),
    ),
  );

  Widget _tile({
    required String name,
    required String subtitle,
    required String image,
    required bool selected,
    required VoidCallback onTap,
    bool group = false,
  }) {
    return ListCard(
      child: ListTile(
        onTap: _sending ? null : onTap,
        leading: AppAvatar(
          imageUrl: image,
          name: name,
          radius: 24,
          fallbackIcon: group ? Icons.group : null,
        ),
        title: Text(name, style: const TextStyle(fontWeight: FontWeight.w500)),
        subtitle: Text(
          subtitle,
          style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
        ),
        trailing: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: selected ? AppColors.primary : Colors.transparent,
            border: Border.all(
              color: selected ? AppColors.primary : AppColors.divider,
              width: 2,
            ),
          ),
          child: selected
              ? const Icon(Icons.check, color: Colors.white, size: 16)
              : null,
        ),
      ),
    );
  }
}
