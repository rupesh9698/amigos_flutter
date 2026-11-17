import 'dart:io';

import 'package:image_cropper/image_cropper.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';
import 'package:video_player/video_player.dart';

import '../../config/app_colors.dart';
import '../../models/post_model.dart';
import '../../services/app_settings.dart';
import '../../services/storage_service.dart';
import '../../services/story_service.dart';
import '../../services/telemetry.dart';
import 'friend_picker_screen.dart';

/// Creates a story: a photo, a video or text on a colour, with a caption,
/// stickers (poll, question, location, mention), who sees it (all friends or
/// close friends) and whether it stays on the profile after 24 hours.
class AddPostScreen extends StatefulWidget {
  const AddPostScreen({super.key});

  @override
  State<AddPostScreen> createState() => _AddPostScreenState();
}

class _AddPostScreenState extends State<AddPostScreen> {
  final _caption = TextEditingController();
  final _text = TextEditingController();
  final _picker = ImagePicker();

  /// Text story until a photo or video is picked.
  File? _file;
  bool _isVideo = false;
  VideoPlayerController? _video;

  int _bg = 0;
  int _font = 0;
  bool _keep = false;
  bool _close = false;
  final List<StorySticker> _stickers = [];

  bool _busy = false;
  double _progress = -1;

  bool get _isText => _file == null;

  @override
  void dispose() {
    _caption.dispose();
    _text.dispose();
    _video?.dispose();
    super.dispose();
  }

  // ── Media ──────────────────────────────────────────────────────────────────

  Future<void> _pick({required bool video, required ImageSource source}) async {
    try {
      final picked = video
          ? await _picker.pickVideo(
              source: source,
              maxDuration: const Duration(minutes: 1),
            )
          : await _picker.pickImage(
              source: source,
              maxWidth: 1920,
              maxHeight: 1920,
              imageQuality: 88,
            );
      if (picked == null) return;
      final file = File(picked.path);
      await _video?.dispose();
      _video = null;
      if (video) {
        final controller = VideoPlayerController.file(file);
        await controller.initialize();
        await controller.setLooping(true);
        await controller.play();
        _video = controller;
      }
      setState(() {
        _file = file;
        _isVideo = video;
      });
    } catch (_) {
      _snack('Could not open that file.'.tr);
    }
  }

  /// Crop and rotate the story photo.
  Future<void> _editPhoto() async {
    final file = _file;
    if (file == null || _isVideo) return;
    try {
      final edited = await ImageCropper().cropImage(
        sourcePath: file.path,
        uiSettings: [
          AndroidUiSettings(
            toolbarTitle: 'Crop & rotate'.tr,
            toolbarColor: Colors.black,
            toolbarWidgetColor: Colors.white,
            statusBarLight: false,
            backgroundColor: Colors.black,
            activeControlsWidgetColor: AppColors.primary,
            lockAspectRatio: false,
            aspectRatioPresets: const [
              CropAspectRatioPreset.original,
              CropAspectRatioPreset.ratio16x9,
              CropAspectRatioPreset.ratio4x3,
              CropAspectRatioPreset.square,
            ],
          ),
          IOSUiSettings(title: 'Crop & rotate'.tr),
        ],
      );
      if (edited == null || !mounted) return;
      setState(() => _file = File(edited.path));
    } catch (_) {
      _snack('Could not edit the photo.'.tr);
    }
  }

  void _backToText() async {
    await _video?.dispose();
    setState(() {
      _video = null;
      _file = null;
      _isVideo = false;
    });
  }

  void _mediaSheet() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final o in [
              (
                Icons.photo_camera_rounded,
                'Take a photo'.tr,
                false,
                ImageSource.camera,
              ),
              (
                Icons.videocam_rounded,
                'Record a video'.tr,
                true,
                ImageSource.camera,
              ),
              (
                Icons.photo_library_rounded,
                'Photo from gallery'.tr,
                false,
                ImageSource.gallery,
              ),
              (
                Icons.video_library_rounded,
                'Video from gallery'.tr,
                true,
                ImageSource.gallery,
              ),
            ])
              ListTile(
                leading: CircleAvatar(
                  backgroundColor: AppColors.primary.withValues(alpha: 0.12),
                  child: Icon(o.$1, color: AppColors.primary),
                ),
                title: Text(o.$2),
                onTap: () {
                  Navigator.pop(sheet);
                  _pick(video: o.$3, source: o.$4);
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  // ── Stickers ───────────────────────────────────────────────────────────────

  Future<String?> _ask(String title, String hint, {String initial = ''}) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          autofocus: true,
          maxLength: 80,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text('Cancel'.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, c.text.trim()),
            child: Text('Add'.tr),
          ),
        ],
      ),
    );
  }

  Future<void> _addPoll() async {
    final q = TextEditingController();
    final a = TextEditingController(text: 'Yes'.tr);
    final b = TextEditingController(text: 'No'.tr);
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Poll'.tr),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: q,
              autofocus: true,
              maxLength: 80,
              decoration: InputDecoration(hintText: 'Ask a question'.tr),
            ),
            TextField(
              controller: a,
              maxLength: 24,
              decoration: InputDecoration(labelText: 'Option 1'.tr),
            ),
            TextField(
              controller: b,
              maxLength: 24,
              decoration: InputDecoration(labelText: 'Option 2'.tr),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text('Cancel'.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text('Add'.tr),
          ),
        ],
      ),
    );
    final question = q.text.trim();
    final options = [a.text.trim(), b.text.trim()].where((o) => o.isNotEmpty);
    if (ok != true || question.isEmpty || options.length < 2) return;
    setState(() {
      _stickers.removeWhere((s) => s['t'] == 'poll');
      _stickers.add({'t': 'poll', 'q': question, 'o': options.toList()});
    });
  }

  Future<void> _addQuestion() async {
    // "Ask me anything" is the hint, and the question if left empty.
    final typed = await _ask('Question'.tr, 'Ask me anything'.tr);
    if (typed == null) return;
    final q = typed.isEmpty ? 'Ask me anything'.tr : typed;
    setState(() {
      _stickers.removeWhere((s) => s['t'] == 'question');
      _stickers.add({'t': 'question', 'q': q});
    });
  }

  Future<void> _addLocation() async {
    final n = await _ask('Location'.tr, 'Place name'.tr);
    if (n == null || n.isEmpty) return;
    setState(() {
      _stickers.removeWhere((s) => s['t'] == 'location');
      _stickers.add({'t': 'location', 'n': n});
    });
  }

  Future<void> _addMention() async {
    final user = await FriendPickerScreen.pickOne(
      context,
      'Mention a friend'.tr,
    );
    if (user == null || _stickers.any((s) => s['u'] == user.uid)) return;
    setState(
      () => _stickers.add({
        't': 'mention',
        'u': user.uid,
        'n': '@${user.username}',
      }),
    );
  }

  void _stickerSheet() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final o in [
              (Icons.poll_rounded, 'Poll'.tr, _addPoll),
              (Icons.help_outline_rounded, 'Question'.tr, _addQuestion),
              (Icons.location_on_rounded, 'Location'.tr, _addLocation),
              (Icons.alternate_email_rounded, 'Mention'.tr, _addMention),
            ])
              ListTile(
                leading: Icon(o.$1, color: AppColors.primary),
                title: Text(o.$2),
                onTap: () {
                  Navigator.pop(sheet);
                  o.$3();
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  String _stickerLabel(StorySticker s) => switch (s['t']) {
    'poll' => '${'Poll'.tr}: ${s['q']}',
    'question' => '${'Question'.tr}: ${s['q']}',
    'location' => '📍 ${s['n']}',
    _ => '${s['n']}',
  };

  // ── Share ──────────────────────────────────────────────────────────────────

  Future<void> _share() async {
    if (_isText && _text.text.trim().isEmpty) {
      _snack('Write something or add a photo or video.'.tr);
      return;
    }
    final closeFriends = AppSettings.instance.closeFriends;
    if (_close && closeFriends.isEmpty) {
      _snack('Your close friends list is empty.'.tr);
      return;
    }
    setState(() {
      _busy = true;
      _progress = -1;
    });
    try {
      final uid = FirebaseAuth.instance.currentUser!.uid;
      var mediaUrl = '';
      String? thumbnailUrl;
      final file = _file;
      if (file != null && _isVideo) {
        thumbnailUrl = await StorageService().generateVideoThumbnail(
          videoPath: file.path,
          folder: 'story_images',
          chatId: uid,
        );
        mediaUrl = await StorageService().uploadChatVideo(
          videoFile: file,
          folder: 'story_images',
          chatId: uid,
          onProgress: (p) {
            if (mounted) setState(() => _progress = p);
          },
        );
      } else if (file != null) {
        final ref = FirebaseStorage.instance.ref(
          'story_images/$uid/${const Uuid().v4()}.jpg',
        );
        final task = ref.putFile(
          file,
          SettableMetadata(contentType: 'image/jpeg'),
        );
        task.snapshotEvents.listen((s) {
          if (s.totalBytes > 0 && mounted) {
            setState(() => _progress = s.bytesTransferred / s.totalBytes);
          }
        }, onError: (_) {});
        await task;
        mediaUrl = await ref.getDownloadURL();
      }

      await StoryService.instance.create(
        mediaUrl: mediaUrl,
        description: _isText ? '' : _caption.text,
        isVideo: _isVideo,
        thumbnailUrl: thumbnailUrl,
        keep: _keep,
        text: _isText ? _text.text : '',
        bg: _bg,
        font: _font,
        closeFriends: _close,
        allowed: _close ? closeFriends.toList() : const [],
        stickers: _stickers,
      );
      Telemetry.event('story_shared', {
        'kind': _isText ? 'text' : (_isVideo ? 'video' : 'photo'),
        'close_friends': _close ? 1 : 0,
        'stickers': _stickers.length,
      });
      if (!mounted) return;
      _snack('Story shared!'.tr);
      Navigator.pop(context);
    } catch (_) {
      _snack('Could not share your story. Please try again.'.tr);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  static TextStyle fontStyle(int font) => switch (font) {
    1 => const TextStyle(fontFamily: 'serif', fontWeight: FontWeight.w600),
    2 => const TextStyle(fontFamily: 'cursive', fontWeight: FontWeight.w600),
    3 => const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w700),
    _ => const TextStyle(fontWeight: FontWeight.w800),
  };

  // ── UI ─────────────────────────────────────────────────────────────────────

  Widget _canvas() {
    final file = _file;
    if (file == null) {
      return Container(
        color: Color(PostModel.textBackgrounds[_bg]),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(28),
        child: TextField(
          controller: _text,
          maxLines: null,
          maxLength: 400,
          textAlign: TextAlign.center,
          cursorColor: Colors.white,
          style: fontStyle(
            _font,
          ).copyWith(color: Colors.white, fontSize: 30, height: 1.3),
          decoration: InputDecoration(
            // Plain text on the colour: none of the app's input box styling.
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            contentPadding: EdgeInsets.zero,
            counterText: '',
            hintText: 'Type a status'.tr,
            hintStyle: fontStyle(
              _font,
            ).copyWith(color: Colors.white60, fontSize: 30),
          ),
        ),
      );
    }
    final video = _video;
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      child: _isVideo
          ? (video == null
                ? const CircularProgressIndicator(color: Colors.white)
                : AspectRatio(
                    aspectRatio: video.value.aspectRatio,
                    child: VideoPlayer(video),
                  ))
          : Image.file(file, fit: BoxFit.contain),
    );
  }

  Widget _roundButton(IconData icon, String tip, VoidCallback onTap) => Padding(
    padding: const EdgeInsets.only(left: 6),
    child: IconButton.filledTonal(
      tooltip: tip,
      style: IconButton.styleFrom(backgroundColor: Colors.black38),
      icon: Icon(icon, color: Colors.white),
      onPressed: _busy ? null : onTap,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return Scaffold(
      backgroundColor: Colors.black,
      resizeToAvoidBottomInset: true,
      body: Column(
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                _canvas(),
                // Top tools.
                Positioned(
                  top: top + 6,
                  left: 6,
                  right: 8,
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white,
                        ),
                        onPressed: () => Navigator.maybePop(context),
                      ),
                      const Spacer(),
                      if (_isText) ...[
                        _roundButton(
                          Icons.palette_outlined,
                          'Background'.tr,
                          () => setState(
                            () => _bg =
                                (_bg + 1) % PostModel.textBackgrounds.length,
                          ),
                        ),
                        _roundButton(
                          Icons.text_fields_rounded,
                          'Font'.tr,
                          () => setState(
                            () => _font = (_font + 1) % PostModel.fontCount,
                          ),
                        ),
                      ] else ...[
                        if (!_isVideo)
                          _roundButton(
                            Icons.crop_rotate_rounded,
                            'Crop & rotate'.tr,
                            _editPhoto,
                          ),
                        _roundButton(
                          Icons.text_format_rounded,
                          'Text story'.tr,
                          _backToText,
                        ),
                      ],
                      _roundButton(
                        Icons.add_reaction_outlined,
                        'Stickers'.tr,
                        _stickerSheet,
                      ),
                      _roundButton(
                        Icons.photo_library_outlined,
                        'Photo or video'.tr,
                        _mediaSheet,
                      ),
                    ],
                  ),
                ),
                // Stickers added so far.
                if (_stickers.isNotEmpty)
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 12,
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final s in _stickers)
                          InputChip(
                            label: Text(
                              _stickerLabel(s),
                              overflow: TextOverflow.ellipsis,
                            ),
                            onDeleted: () =>
                                setState(() => _stickers.remove(s)),
                          ),
                      ],
                    ),
                  ),
                if (_busy)
                  Container(
                    color: Colors.black54,
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(
                          color: Colors.white,
                          value: _progress >= 0 ? _progress : null,
                        ),
                        if (_progress >= 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: Text(
                              '${(_progress * 100).round()}%',
                              style: const TextStyle(color: Colors.white),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          // Bottom: caption, audience, keep, share.
          Container(
            color: const Color(0xFF111118),
            padding: EdgeInsets.fromLTRB(
              12,
              10,
              12,
              MediaQuery.paddingOf(context).bottom + 10,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!_isText)
                  TextField(
                    controller: _caption,
                    maxLength: 300,
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      hintText: 'Add a caption…'.tr,
                      hintStyle: const TextStyle(color: Colors.white54),
                      counterText: '',
                      filled: true,
                      fillColor: Colors.white12,
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide.none,
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    ChoiceChip(
                      label: Text('Friends'.tr),
                      selected: !_close,
                      onSelected: _busy
                          ? null
                          : (_) => setState(() => _close = false),
                    ),
                    const SizedBox(width: 6),
                    ChoiceChip(
                      avatar: const Icon(
                        Icons.star_rounded,
                        size: 18,
                        color: Color(0xFF2ECC71),
                      ),
                      label: Text('Close friends'.tr),
                      selected: _close,
                      onSelected: _busy
                          ? null
                          : (_) => setState(() => _close = true),
                    ),
                    IconButton(
                      tooltip: 'Edit close friends'.tr,
                      icon: const Icon(
                        Icons.edit_outlined,
                        color: Colors.white70,
                        size: 20,
                      ),
                      onPressed: _busy
                          ? null
                          : () async {
                              await FriendPickerScreen.editCloseFriends(
                                context,
                              );
                              if (mounted) setState(() {});
                            },
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: _busy
                            ? null
                            : () => setState(() => _keep = !_keep),
                        child: Row(
                          children: [
                            Switch(
                              value: _keep,
                              onChanged: _busy
                                  ? null
                                  : (v) => setState(() => _keep = v),
                            ),
                            Flexible(
                              child: Text(
                                'Keep on my profile after 24 hours'.tr,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _busy ? null : _share,
                      icon: const Icon(Icons.send_rounded),
                      label: Text('Share'.tr),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
