import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_compress/video_compress.dart';
import 'package:video_player/video_player.dart';

import '../../config/app_colors.dart';
import '../../config/system_bars.dart';
import '../../widgets/media/zoomable_image.dart';
import 'image_crop_screen.dart';
import 'video_editor_screen.dart';

/// One photo or video waiting to be sent.
class ComposerItem {
  final File file;
  final bool isVideo;
  const ComposerItem(this.file, {this.isVideo = false});
}

/// What the user chose on [MediaComposerScreen].
class ComposerResult {
  final List<ComposerItem> items;
  final String caption;
  final bool hd;
  final bool viewOnce;
  const ComposerResult({
    required this.items,
    required this.caption,
    required this.hd,
    required this.viewOnce,
  });
}

/// Preview, edit (crop / rotate a photo, trim / crop a video), caption,
/// quality and "view once", all on one screen. Null = cancelled.
Future<ComposerResult?> composeMedia(
  BuildContext context, {
  required List<ComposerItem> items,
  String? sendTo,
  Duration? maxVideo,
}) {
  if (items.isEmpty) return Future.value(null);
  return Navigator.of(context).push<ComposerResult>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) =>
          MediaComposerScreen(items: items, sendTo: sendTo, maxVideo: maxVideo),
    ),
  );
}

class MediaComposerScreen extends StatefulWidget {
  final List<ComposerItem> items;

  /// Shown above the caption ("To Vijaya").
  final String? sendTo;
  final Duration? maxVideo;

  const MediaComposerScreen({
    super.key,
    required this.items,
    this.sendTo,
    this.maxVideo,
  });

  @override
  State<MediaComposerScreen> createState() => _MediaComposerScreenState();
}

class _MediaComposerScreenState extends State<MediaComposerScreen> {
  late final List<ComposerItem> _items = [...widget.items];
  final PageController _pages = PageController();
  final TextEditingController _caption = TextEditingController();
  int _index = 0;
  bool _hd = false;
  bool _viewOnce = false;
  bool _busy = false;

  /// Bumped on every edit so the preview of that item is rebuilt.
  final Map<int, int> _versions = {};

  ComposerItem get _current => _items[_index];
  bool get _single => _items.length == 1;

  @override
  void dispose() {
    _pages.dispose();
    _caption.dispose();
    super.dispose();
  }

  Future<void> _edit() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final item = _current;
      final File? edited = item.isVideo
          ? await editVideo(
              context,
              path: item.file.path,
              maxDuration: widget.maxVideo,
            )
          : await cropImage(
              context,
              path: item.file.path,
              title: 'Edit photo'.tr,
            );
      if (edited != null && mounted) {
        setState(() {
          _items[_index] = ComposerItem(edited, isVideo: item.isVideo);
          _versions[_index] = (_versions[_index] ?? 0) + 1;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _remove() {
    if (_single) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _items.removeAt(_index);
      _versions.clear();
      _index = _index.clamp(0, _items.length - 1);
    });
    _pages.jumpToPage(_index);
  }

  void _send() {
    HapticFeedback.lightImpact();
    Navigator.pop(
      context,
      ComposerResult(
        items: List.unmodifiable(_items),
        caption: _caption.text.trim(),
        hd: _hd,
        viewOnce: _single && _viewOnce,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemBars.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        resizeToAvoidBottomInset: true,
        body: Stack(
          children: [
            // ── Preview ─────────────────────────────────────────────────
            Positioned.fill(
              child: PageView.builder(
                controller: _pages,
                itemCount: _items.length,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (_, i) {
                  final item = _items[i];
                  final key = ValueKey('${item.file.path}#${_versions[i]}');
                  return item.isVideo
                      ? _VideoPreview(key: key, file: item.file)
                      : ZoomableImage(
                          key: key,
                          child: Center(
                            child: Image.file(item.file, fit: BoxFit.contain),
                          ),
                        );
                },
              ),
            ),

            // ── Top bar: close, edit, remove ────────────────────────────
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _Scrim(
                top: true,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(6, 4, 6, 18),
                    child: Row(
                      children: [
                        _RoundIcon(
                          icon: Icons.close_rounded,
                          tooltip: 'Cancel'.tr,
                          onTap: () => Navigator.pop(context),
                        ),
                        const Spacer(),
                        _RoundIcon(
                          icon: _current.isVideo
                              ? Icons.content_cut_rounded
                              : Icons.crop_rotate_rounded,
                          tooltip: _current.isVideo
                              ? 'Edit video'.tr
                              : 'Crop'.tr,
                          onTap: _edit,
                        ),
                        const SizedBox(width: 6),
                        _RoundIcon(
                          icon: Icons.delete_outline_rounded,
                          tooltip: 'Remove'.tr,
                          onTap: _remove,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // ── Bottom: thumbnails, options, caption + send ─────────────
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _Scrim(
                top: false,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 26, 12, 10),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!_single) _thumbnails(),
                        _options(),
                        const SizedBox(height: 10),
                        _captionRow(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (_busy)
              const Positioned.fill(
                child: ColoredBox(
                  color: Colors.black45,
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _thumbnails() {
    return SizedBox(
      height: 58,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final item = _items[i];
          final selected = i == _index;
          return GestureDetector(
            onTap: () => _pages.animateToPage(
              i,
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: 50,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: selected ? Colors.white : Colors.transparent,
                  width: 2,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: item.isVideo
                  ? const ColoredBox(
                      color: Color(0xFF1E2029),
                      child: Icon(
                        Icons.play_arrow_rounded,
                        color: Colors.white70,
                      ),
                    )
                  : Image.file(
                      item.file,
                      key: ValueKey('${item.file.path}#${_versions[i]}'),
                      fit: BoxFit.cover,
                      cacheWidth: 120,
                    ),
            ),
          );
        },
      ),
    ).padBottom(12);
  }

  Widget _options() {
    return Row(
      children: [
        _Toggle(
          icon: _hd ? Icons.hd_rounded : Icons.sd_rounded,
          label: _hd ? 'HD quality'.tr : 'Standard quality'.tr,
          on: _hd,
          onTap: () => setState(() => _hd = !_hd),
        ),
        if (_single) ...[
          const SizedBox(width: 8),
          _Toggle(
            icon: _viewOnce
                ? Icons.looks_one_rounded
                : Icons.looks_one_outlined,
            label: 'View once'.tr,
            on: _viewOnce,
            onTap: () => setState(() => _viewOnce = !_viewOnce),
          ),
        ],
        const Spacer(),
        if (widget.sendTo != null)
          Flexible(
            child: Text(
              widget.sendTo!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ),
      ],
    );
  }

  Widget _captionRow() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(26),
              border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
            ),
            child: TextField(
              controller: _caption,
              minLines: 1,
              maxLines: 4,
              maxLength: 1024,
              textCapitalization: TextCapitalization.sentences,
              keyboardType: TextInputType.multiline,
              style: const TextStyle(color: Colors.white, fontSize: 15.5),
              cursorColor: Colors.white,
              decoration: InputDecoration(
                hintText: 'Add a caption…'.tr,
                hintStyle: const TextStyle(color: Colors.white54),
                counterText: '',
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 13,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Material(
          color: AppColors.primary,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: _send,
            child: SizedBox(
              width: 52,
              height: 52,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  const Icon(Icons.send_rounded, color: Colors.white),
                  if (!_single)
                    Positioned(
                      right: 4,
                      top: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '${_items.length}',
                          style: TextStyle(
                            color: AppColors.primary,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

extension on Widget {
  Widget padBottom(double v) => Padding(
    padding: EdgeInsets.only(bottom: v),
    child: this,
  );
}

/// Soft dark fade behind the bars so white controls read on any picture.
class _Scrim extends StatelessWidget {
  final bool top;
  final Widget child;
  const _Scrim({required this.top, required this.child});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: top ? Alignment.topCenter : Alignment.bottomCenter,
          end: top ? Alignment.bottomCenter : Alignment.topCenter,
          colors: const [Color(0xB3000000), Color(0x00000000)],
        ),
      ),
      child: child,
    );
  }
}

class _RoundIcon extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  const _RoundIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      icon: Icon(icon, color: Colors.white, size: 24),
      style: IconButton.styleFrom(
        backgroundColor: Colors.black.withValues(alpha: 0.32),
        fixedSize: const Size(44, 44),
      ),
    );
  }
}

class _Toggle extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool on;
  final VoidCallback onTap;
  const _Toggle({
    required this.icon,
    required this.label,
    required this.on,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: on ? Colors.white : Colors.white.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: on ? AppColors.ink : Colors.white),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: on ? AppColors.ink : Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VideoPreview extends StatefulWidget {
  final File file;
  const _VideoPreview({super.key, required this.file});

  @override
  State<_VideoPreview> createState() => _VideoPreviewState();
}

class _VideoPreviewState extends State<_VideoPreview> {
  late final VideoPlayerController _c = VideoPlayerController.file(widget.file);
  bool _ready = false;

  /// The phone could not play the file here (some camera recordings, or a
  /// decoder that is busy): a still frame is shown instead, and the video
  /// is still sent as it is.
  bool _failed = false;
  Uint8List? _frame;

  @override
  void initState() {
    super.initState();
    _c.setLooping(true);
    _c
        .initialize()
        .timeout(const Duration(seconds: 6))
        .then((_) {
          if (!mounted) return;
          if (_c.value.hasError || _c.value.size == Size.zero) {
            _showFrame();
            return;
          }
          setState(() => _ready = true);
          _c.play();
        })
        .catchError((Object e) {
          debugPrint('video preview: $e');
          _showFrame();
        });
    _c.addListener(_tick);
  }

  Future<void> _showFrame() async {
    if (!mounted || _failed) return;
    setState(() => _failed = true);
    try {
      final frame = await VideoCompress.getByteThumbnail(
        widget.file.path,
        quality: 80,
      );
      if (mounted) setState(() => _frame = frame);
    } catch (_) {}
  }

  void _tick() {
    if (!mounted) return;
    // Failed while playing (decoder error): fall back to the still frame.
    if (_c.value.hasError && !_failed) {
      _showFrame();
      return;
    }
    setState(() {});
  }

  @override
  void dispose() {
    _c.removeListener(_tick);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Stack(
        alignment: Alignment.center,
        children: [
          if (_frame != null)
            Center(child: Image.memory(_frame!, fit: BoxFit.contain))
          else
            const Icon(Icons.videocam_rounded, color: Colors.white38, size: 64),
          Positioned(
            top: MediaQuery.paddingOf(context).top + 64,
            left: 24,
            right: 24,
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  'Preview not available. The video will be sent as recorded.'
                      .tr,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 12.5),
                ),
              ),
            ),
          ),
        ],
      );
    }
    if (!_ready) {
      return const Center(child: CircularProgressIndicator());
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _c.value.isPlaying ? _c.pause() : _c.play(),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Center(
            child: AspectRatio(
              aspectRatio: _c.value.aspectRatio,
              child: VideoPlayer(_c),
            ),
          ),
          AnimatedOpacity(
            opacity: _c.value.isPlaying ? 0 : 1,
            duration: const Duration(milliseconds: 160),
            child: Container(
              width: 66,
              height: 66,
              decoration: const BoxDecoration(
                color: Colors.black45,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.play_arrow_rounded,
                color: Colors.white,
                size: 40,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
