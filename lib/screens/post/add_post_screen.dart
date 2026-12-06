import '../../services/secure_media.dart';
import 'dart:io';

import '../../screens/shared/image_crop_screen.dart';
import '../../screens/shared/video_editor_screen.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:firebase_auth/firebase_auth.dart';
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
import 'story_music.dart';

/// Creates a story: a photo, a video or text on a colour, with a caption,
/// stickers (poll, question, location, mention), who sees it (all friends or
/// close friends) and whether it stays on the profile after 24 hours.
class AddPostScreen extends StatefulWidget {
  /// A photo or video to start with (shared from another app).
  final File? initialFile;
  final bool initialIsVideo;

  const AddPostScreen({
    super.key,
    this.initialFile,
    this.initialIsVideo = false,
  });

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

  /// Music for a photo or text story (videos keep their own sound).
  StoryMusic? _music;

  bool _busy = false;
  double _progress = -1;

  bool get _isText => _file == null;

  /// False while the start screen (gallery / camera / video / text) shows.
  bool _chosen = false;

  /// Stories keep videos short.
  static const Duration _maxVideo = Duration(seconds: 60);

  @override
  void initState() {
    super.initState();
    final f = widget.initialFile;
    if (f != null) {
      _chosen = true;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _useFile(f, widget.initialIsVideo),
      );
    }
  }

  @override
  void dispose() {
    _caption.dispose();
    _text.dispose();
    _video?.dispose();
    super.dispose();
  }

  // ── Media ──────────────────────────────────────────────────────────────────

  /// Gallery: a photo or a video, whichever the user taps.
  Future<void> _pickFromGallery() async {
    try {
      final picked = await _picker.pickMedia(
        maxWidth: 1920,
        maxHeight: 1920,
        imageQuality: 88,
      );
      if (picked == null || !mounted) return;
      final mime = picked.mimeType ?? '';
      final ext = picked.path.split('.').last.toLowerCase();
      final video =
          mime.startsWith('video/') ||
          const [
            'mp4',
            'mov',
            '3gp',
            'mkv',
            'webm',
            'avi',
            'm4v',
          ].contains(ext);
      await _accept(File(picked.path), video);
    } catch (_) {
      _snack('Could not open that file.'.tr);
    }
  }

  Future<void> _pick({required bool video, required ImageSource source}) async {
    try {
      final picked = video
          ? await _picker.pickVideo(source: source, maxDuration: _maxVideo)
          : await _picker.pickImage(
              source: source,
              maxWidth: 1920,
              maxHeight: 1920,
              imageQuality: 88,
            );
      if (picked == null || !mounted) return;
      await _accept(File(picked.path), video);
    } catch (_) {
      _snack('Could not open that file.'.tr);
    }
  }

  /// A picked video goes through the editor first (trim to a minute, crop,
  /// rotate, mute); a photo is shown straight away.
  Future<void> _accept(File file, bool video) async {
    if (video) {
      final edited = await editVideo(
        context,
        path: file.path,
        maxDuration: _maxVideo,
      );
      if (edited == null || !mounted) return;
      file = edited;
    }
    await _useFile(file, video);
  }

  Future<void> _useFile(File file, bool video) async {
    try {
      await _video?.dispose();
      _video = null;
      if (video) {
        final controller = VideoPlayerController.file(file);
        await controller.initialize();
        await controller.setLooping(true);
        await controller.play();
        _video = controller;
      }
      if (!mounted) return;
      setState(() {
        _file = file;
        _isVideo = video;
        _chosen = true;
      });
    } catch (_) {
      _snack('Could not open that file.'.tr);
    }
  }

  /// Crop / rotate the photo, or trim / crop the video.
  Future<void> _editMedia() async {
    final file = _file;
    if (file == null) return;
    if (!_isVideo) {
      try {
        final edited = await cropImage(
          context,
          path: file.path,
          title: 'Crop & rotate'.tr,
        );
        if (edited == null || !mounted) return;
        setState(() => _file = File(edited.path));
      } catch (_) {
        _snack('Could not edit the photo.'.tr);
      }
      return;
    }
    await _video?.pause();
    if (!mounted) return;
    final edited = await editVideo(
      context,
      path: file.path,
      maxDuration: _maxVideo,
    );
    if (!mounted) return;
    if (edited == null || edited.path == file.path) {
      await _video?.play();
      return;
    }
    await _useFile(edited, true);
  }

  /// Back to the start screen to pick something else.
  Future<void> _startOver() async {
    await _video?.dispose();
    if (!mounted) return;
    setState(() {
      _video = null;
      _file = null;
      _isVideo = false;
      _chosen = false;
      _music = null;
    });
  }

  // ── Music ──────────────────────────────────────────────────────────────────

  /// A song from the phone, and which 15 seconds of it play.
  Future<void> _pickMusic() async {
    final picked = await StoryMusic.pick(context, current: _music);
    if (picked != null && mounted) setState(() => _music = picked);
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
      // Photos and videos are encrypted before they leave the phone; the
      // key is stored with the story (see SecureMedia).
      final id = const Uuid().v4();
      void progress(double p) {
        if (mounted) setState(() => _progress = p);
      }

      if (file != null && _isVideo) {
        final storage = StorageService();
        final cover = await storage.videoThumbnailBytes(file.path);
        if (cover != null) {
          thumbnailUrl = await SecureMedia.upload(
            cover,
            'story_images/$uid/${id}_t.enc',
          );
        }
        final small = await storage.compressVideoForChat(file);
        mediaUrl = await SecureMedia.uploadFile(
          small,
          'story_images/$uid/$id.enc',
          onProgress: progress,
        );
      } else if (file != null) {
        // Same size as chat photos: the original from the gallery can be
        // many MB, slow to upload and for every friend to download.
        final small = await StorageService().compressImageForChat(file);
        mediaUrl = await SecureMedia.uploadFile(
          small,
          'story_images/$uid/$id.enc',
          onProgress: progress,
        );
      }

      var music = '';
      final chosenMusic = _isVideo ? null : _music;
      if (chosenMusic != null) {
        final clip = await chosenMusic.cut();
        if (clip == null) throw StateError('music clip failed');
        music = await SecureMedia.uploadFile(
          clip,
          'story_images/$uid/${id}_m.enc',
        );
        try {
          await clip.delete();
        } catch (_) {}
      }

      await StoryService.instance.create(
        music: music,
        musicName: chosenMusic?.name ?? '',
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

  /// First screen: four big, labelled choices instead of a text story with
  /// the photo button hidden in a corner.
  Widget _startView() {
    Widget tile(
      IconData icon,
      String title,
      String subtitle,
      Gradient gradient,
      VoidCallback onTap,
    ) => Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(22),
        child: Ink(
          decoration: BoxDecoration(
            gradient: gradient,
            borderRadius: BorderRadius.circular(22),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, color: Colors.white, size: 34),
                const Spacer(),
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    LinearGradient g(int a, int b) => LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(a), Color(b)],
    );
    // Follows the app theme (the editor itself stays dark, like a camera).
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconButton(
                    icon: Icon(Icons.close_rounded, color: onSurface),
                    onPressed: () => Navigator.maybePop(context),
                  ),
                  Text(
                    'Create story'.tr,
                    style: TextStyle(
                      color: onSurface,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: GridView.count(
                    crossAxisCount: 2,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 14,
                    childAspectRatio: 0.95,
                    children: [
                      tile(
                        Icons.photo_library_rounded,
                        'Gallery'.tr,
                        'Photo or video'.tr,
                        g(0xFF7B73FF, 0xFF5A52E0),
                        _pickFromGallery,
                      ),
                      tile(
                        Icons.photo_camera_rounded,
                        'Camera'.tr,
                        'Take a photo'.tr,
                        g(0xFF2F9BE8, 0xFF1C6FD1),
                        () => _pick(video: false, source: ImageSource.camera),
                      ),
                      tile(
                        Icons.videocam_rounded,
                        'Video'.tr,
                        'Record a video'.tr,
                        g(0xFFFF7AA2, 0xFFE0457A),
                        () => _pick(video: true, source: ImageSource.camera),
                      ),
                      tile(
                        Icons.text_fields_rounded,
                        'Text'.tr,
                        'Words on a colour'.tr,
                        g(0xFFFF9A4D, 0xFFF0603C),
                        () => setState(() => _chosen = true),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_chosen) return _startView();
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
                      ] else
                        _roundButton(
                          _isVideo
                              ? Icons.content_cut_rounded
                              : Icons.crop_rotate_rounded,
                          _isVideo ? 'Edit video'.tr : 'Crop & rotate'.tr,
                          _editMedia,
                        ),
                      if (!_isVideo)
                        _roundButton(
                          Icons.music_note_rounded,
                          'Music'.tr,
                          _pickMusic,
                        ),
                      _roundButton(
                        Icons.add_reaction_outlined,
                        'Stickers'.tr,
                        _stickerSheet,
                      ),
                      _roundButton(
                        Icons.swap_horiz_rounded,
                        'Change'.tr,
                        _startOver,
                      ),
                    ],
                  ),
                ),
                // The song chosen.
                if (_music != null && !_isVideo)
                  Positioned(
                    top: top + 62,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: InputChip(
                        avatar: const Icon(Icons.music_note_rounded, size: 18),
                        label: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 220),
                          child: Text(
                            _music!.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        onPressed: _pickMusic,
                        onDeleted: () => setState(() => _music = null),
                      ),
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
