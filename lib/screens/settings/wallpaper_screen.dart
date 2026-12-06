import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../config/app_colors.dart';
import '../../config/chat_themes.dart';
import '../../services/app_settings.dart';
import '../../widgets/chat/chat_wallpaper.dart';

/// Opens the wallpaper settings: for every chat ([convId] null, from
/// Settings) or for one chat or group.
Future<void> openWallpaperScreen(BuildContext context, {String? convId}) {
  return Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => WallpaperScreen(convId: convId)));
}

class WallpaperScreen extends StatelessWidget {
  final String? convId;
  const WallpaperScreen({super.key, this.convId});

  AppSettings get _settings => AppSettings.instance;

  /// The wallpaper this screen sets (not what the chat falls back to).
  ChatWallpaper? get _own => convId == null
      ? _settings.commonWallpaper
      : _settings.chatWallpapers[convId];

  Future<void> _pickPhoto(BuildContext context) async {
    final x = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 2400,
      maxHeight: 2400,
      imageQuality: 88,
    );
    if (x == null || !context.mounted) return;
    await _preview(context, ChatWallpaper.photo(x.path), fresh: true);
  }

  Future<void> _preview(
    BuildContext context,
    ChatWallpaper wp, {
    bool fresh = false,
  }) async {
    final applied = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) =>
            WallpaperPreviewScreen(wallpaper: wp, convId: convId, fresh: fresh),
      ),
    );
    if (applied == true && context.mounted) Navigator.of(context).pop();
  }

  Future<void> _remove(BuildContext context) async {
    if (convId == null) {
      await _settings.setCommonWallpaper(null);
    } else {
      await _settings.setChatWallpaper(convId!, null);
    }
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Wallpaper removed'.tr)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _settings,
      builder: (context, _) {
        final own = _own;
        final shown = convId == null ? own : _settings.wallpaperFor(convId!);
        return Scaffold(
          appBar: AppBar(title: Text('Chat wallpaper'.tr)),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            children: [
              Center(
                child: _PhonePreview(
                  wallpaper: shown,
                  theme: convId == null
                      ? null
                      : ChatTheme.of(_settings.chatThemes[convId]),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                convId == null
                    ? 'Used by every chat and group that has no wallpaper of its own.'
                          .tr
                    : own == null && shown != null
                    ? 'This chat uses the common wallpaper from Settings.'.tr
                    : 'Only for this chat, only on this phone.'.tr,
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
              ),
              const SizedBox(height: 18),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const CircleAvatar(
                  backgroundColor: AppColors.primary,
                  child: Icon(Icons.photo_library_rounded, color: Colors.white),
                ),
                title: Text('My photos'.tr),
                subtitle: Text('Choose a photo from your gallery'.tr),
                onTap: () => _pickPhoto(context),
              ),
              if (own != null && own.isPhoto)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const CircleAvatar(
                    backgroundColor: AppColors.primary,
                    child: Icon(Icons.open_with_rounded, color: Colors.white),
                  ),
                  title: Text('Adjust photo'.tr),
                  subtitle: Text('Move or zoom the current photo'.tr),
                  onTap: () => _preview(context, own),
                ),
              if (own != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundColor: AppColors.error.withValues(alpha: 0.12),
                    child: Icon(
                      Icons.hide_image_outlined,
                      color: AppColors.error,
                    ),
                  ),
                  title: Text(
                    'Remove wallpaper'.tr,
                    style: TextStyle(color: AppColors.error),
                  ),
                  onTap: () => _remove(context),
                ),
              const SizedBox(height: 12),
              Text(
                'Solid colours'.tr,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (var i = 0; i < AppSettings.wallpapers.length; i++)
                    GestureDetector(
                      onTap: () => _preview(context, ChatWallpaper.color(i)),
                      child: Container(
                        width: 64,
                        height: 100,
                        decoration: BoxDecoration(
                          color: AppSettings.wallpaperColor(i),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: own?.color == i
                                ? AppColors.primary
                                : AppColors.divider,
                            width: own?.color == i ? 2.5 : 1,
                          ),
                        ),
                        child: own?.color == i
                            ? const Icon(
                                Icons.check_circle_rounded,
                                color: AppColors.primary,
                              )
                            : null,
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A small phone showing a wallpaper with a received and a sent bubble.
class _PhonePreview extends StatelessWidget {
  final ChatWallpaper? wallpaper;
  final ChatTheme? theme;
  const _PhonePreview({required this.wallpaper, this.theme});

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    const width = 150.0;
    final height = width * screen.height / screen.width;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.divider, width: 3),
      ),
      clipBehavior: Clip.antiAlias,
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox.fromSize(
          size: screen,
          child: Stack(
            fit: StackFit.expand,
            children: [
              WallpaperBackground(
                wallpaper: wallpaper,
                fallback: theme?.background ?? AppSettings.wallpaperColor(0),
              ),
              _SampleBubbles(theme: theme),
            ],
          ),
        ),
      ),
    );
  }
}

/// Two example messages, drawn over a wallpaper preview.
class _SampleBubbles extends StatelessWidget {
  final ChatTheme? theme;
  const _SampleBubbles({this.theme});

  @override
  Widget build(BuildContext context) {
    Widget bubble(String text, bool sent) => Align(
      alignment: sent ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: sent
              ? null
              : (theme?.received ?? AppColors.chatBubbleReceived),
          gradient: sent ? (theme?.gradient ?? AppColors.brandGradient) : null,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 15,
            color: sent ? Colors.white : AppColors.textPrimary,
          ),
        ),
      ),
    );
    return IgnorePointer(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          bubble('Hi! How do you like this wallpaper? 👋'.tr, false),
          bubble('Looks great! 😍'.tr, true),
        ],
      ),
    );
  }
}

/// Full-screen preview before a wallpaper is applied. A photo can be moved
/// and pinched to zoom; it is applied exactly as placed.
class WallpaperPreviewScreen extends StatefulWidget {
  final ChatWallpaper wallpaper;
  final String? convId;

  /// A photo just picked from the gallery (copied into the app on apply).
  final bool fresh;

  const WallpaperPreviewScreen({
    super.key,
    required this.wallpaper,
    this.convId,
    this.fresh = false,
  });

  @override
  State<WallpaperPreviewScreen> createState() => _WallpaperPreviewScreenState();
}

class _WallpaperPreviewScreenState extends State<WallpaperPreviewScreen> {
  final TransformationController _controller = TransformationController();
  bool _placed = false;
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Puts an existing photo back where the user left it.
  void _placeOnce(Size screen) {
    if (_placed) return;
    _placed = true;
    final wp = widget.wallpaper;
    _controller.value = Matrix4.identity()
      ..translateByDouble(wp.dx * screen.width, wp.dy * screen.height, 0, 1)
      ..scaleByDouble(wp.scale, wp.scale, 1, 1);
  }

  Future<void> _apply() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      var wp = widget.wallpaper;
      if (wp.isPhoto) {
        final screen = MediaQuery.sizeOf(context);
        final m = _controller.value;
        var path = wp.path!;
        if (widget.fresh) {
          final dir = Directory(
            p.join(
              (await getApplicationDocumentsDirectory()).path,
              'wallpapers',
            ),
          );
          await dir.create(recursive: true);
          final out = p.join(dir.path, '${const Uuid().v4()}.jpg');
          await File(path).copy(out);
          path = out;
        }
        wp = ChatWallpaper.photo(
          path,
          scale: m.getMaxScaleOnAxis(),
          dx: m.getTranslation().x / screen.width,
          dy: m.getTranslation().y / screen.height,
        );
      }
      final s = AppSettings.instance;
      if (widget.convId == null) {
        await s.setCommonWallpaper(wp);
      } else {
        await s.setChatWallpaper(widget.convId!, wp);
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not set the wallpaper.'.tr)),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final wp = widget.wallpaper;
    final theme = widget.convId == null
        ? null
        : ChatTheme.of(AppSettings.instance.chatThemes[widget.convId]);
    if (wp.isPhoto) _placeOnce(screen);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (wp.isPhoto)
            InteractiveViewer(
              transformationController: _controller,
              minScale: 1,
              maxScale: 4,
              child: SizedBox.fromSize(
                size: screen,
                child: Image.file(File(wp.path!), fit: BoxFit.cover),
              ),
            )
          else
            WallpaperBackground(wallpaper: wp, fallback: Colors.black),
          if (wp.isPhoto && AppColors.dark)
            const IgnorePointer(child: ColoredBox(color: Color(0x66000000))),
          _SampleBubbles(theme: theme),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.black54, Colors.transparent],
                ),
              ),
              child: SafeArea(
                bottom: false,
                child: Row(
                  children: [
                    const BackButton(color: Colors.white),
                    Expanded(
                      child: Text(
                        'Preview'.tr,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [Colors.black54, Colors.transparent],
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (wp.isPhoto)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(
                            'Drag to move, pinch to zoom'.tr,
                            style: const TextStyle(color: Colors.white70),
                          ),
                        ),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          onPressed: _saving ? null : _apply,
                          child: _saving
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : Text('Set wallpaper'.tr),
                        ),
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
}
