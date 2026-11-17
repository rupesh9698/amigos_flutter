import 'dart:async';
import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';

import '../../config/app_colors.dart';
import '../../services/gif_service.dart';
import '../../services/sticker_service.dart';
import '../common/animations.dart';

/// What the user picked in the GIF / sticker sheet.
class PickedMedia {
  final File file;
  final bool isGif;
  const PickedMedia(this.file, {required this.isGif});
}

/// Bottom sheet with two tabs: GIF search (KLIPY) and the user's own
/// stickers (with "Create" to make one from a photo).
Future<PickedMedia?> showGifStickerSheet(
  BuildContext context, {
  bool startWithStickers = false,
}) {
  return showModalBottomSheet<PickedMedia>(
    context: context,
    isScrollControlled: true,
    builder: (_) => SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.72,
      child: DefaultTabController(
        length: 2,
        initialIndex: startWithStickers ? 1 : 0,
        child: Column(
          children: [
            const SizedBox(height: 8),
            TabBar(
              labelColor: AppColors.primary,
              unselectedLabelColor: AppColors.textSecondary,
              indicatorColor: AppColors.primary,
              tabs: [
                Tab(text: 'GIFs'.tr),
                Tab(text: 'Stickers'.tr),
              ],
            ),
            const Expanded(
              child: TabBarView(children: [_GifTab(), _StickerTab()]),
            ),
          ],
        ),
      ),
    ),
  );
}

class _GifTab extends StatefulWidget {
  const _GifTab();

  @override
  State<_GifTab> createState() => _GifTabState();
}

class _GifTabState extends State<_GifTab> {
  final TextEditingController _query = TextEditingController();
  Timer? _debounce;
  List<GifResult>? _results;
  bool? _available;
  String? _sending;

  @override
  void initState() {
    super.initState();
    GifService.instance.available.then((ok) {
      if (!mounted) return;
      setState(() => _available = ok);
      if (ok) _search('');
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    final results = await GifService.instance
        .search(q)
        .catchError((_) => const <GifResult>[]);
    if (mounted && _query.text.trim() == q.trim()) {
      setState(() => _results = results);
    }
  }

  Future<void> _pick(GifResult gif) async {
    setState(() => _sending = gif.id);
    final file = await GifService.instance
        .download(gif)
        .catchError((_) => null);
    if (!mounted) return;
    if (file == null) {
      setState(() => _sending = null);
      showAppSnack(context, 'Could not send that'.tr, error: true);
      return;
    }
    Navigator.pop(context, PickedMedia(file, isGif: true));
  }

  @override
  Widget build(BuildContext context) {
    if (_available == false) {
      return EmptyState(
        icon: Icons.gif_box_outlined,
        title: 'GIF search is not set up yet'.tr,
        message: 'GIFs will be available soon.'.tr,
      );
    }
    final results = _results;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: TextField(
            controller: _query,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Search GIFs'.tr,
              prefixIcon: const Icon(Icons.search_rounded),
              contentPadding: const EdgeInsets.symmetric(vertical: 0),
            ),
            onChanged: (v) {
              _debounce?.cancel();
              _debounce = Timer(
                const Duration(milliseconds: 350),
                () => _search(v),
              );
            },
          ),
        ),
        Expanded(
          child: results == null
              ? const Center(child: CircularProgressIndicator())
              : results.isEmpty
              ? EmptyState(
                  icon: Icons.search_off_rounded,
                  title: 'Nothing found'.tr,
                  message: 'Try a different word.'.tr,
                )
              : GridView.builder(
                  padding: const EdgeInsets.all(8),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 6,
                    crossAxisSpacing: 6,
                  ),
                  itemCount: results.length,
                  itemBuilder: (_, i) {
                    final gif = results[i];
                    return GestureDetector(
                      onTap: _sending == null ? () => _pick(gif) : null,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            CachedNetworkImage(
                              imageUrl: gif.previewUrl,
                              fit: BoxFit.cover,
                              placeholder: (_, _) =>
                                  ColoredBox(color: AppColors.surfaceTint),
                            ),
                            if (_sending == gif.id)
                              const ColoredBox(
                                color: Colors.black38,
                                child: Center(
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        Padding(
          // Clear of the gesture bar.
          padding: EdgeInsets.only(
            top: 4,
            bottom: MediaQuery.paddingOf(context).bottom + 6,
          ),
          child: Text(
            'Powered by KLIPY',
            style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
          ),
        ),
      ],
    );
  }
}

class _StickerTab extends StatefulWidget {
  const _StickerTab();

  @override
  State<_StickerTab> createState() => _StickerTabState();
}

class _StickerTabState extends State<_StickerTab> {
  List<File>? _stickers;
  bool _creating = false;

  @override
  void initState() {
    super.initState();
    _load();
    StickerService.instance.changes.addListener(_load);
  }

  @override
  void dispose() {
    StickerService.instance.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final list = await StickerService.instance.mine();
    if (mounted) setState(() => _stickers = list);
  }

  Future<void> _create() async {
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    final cropped = await ImageCropper().cropImage(
      sourcePath: picked.path,
      aspectRatio: const CropAspectRatio(ratioX: 1, ratioY: 1),
      uiSettings: [
        AndroidUiSettings(
          toolbarTitle: 'Make a sticker'.tr,
          toolbarColor: AppColors.primary,
          toolbarWidgetColor: Colors.white,
          lockAspectRatio: true,
        ),
        IOSUiSettings(title: 'Make a sticker'.tr, aspectRatioLockEnabled: true),
      ],
    );
    if (cropped == null || !mounted) return;
    setState(() => _creating = true);
    try {
      await StickerService.instance.create(File(cropped.path));
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Could not make the sticker'.tr, error: true);
      }
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _confirmDelete(File sticker) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete sticker?'.tr),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete'.tr, style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (ok == true) await StickerService.instance.delete(sticker);
  }

  @override
  Widget build(BuildContext context) {
    final stickers = _stickers;
    if (stickers == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return GridView.builder(
      padding: const EdgeInsets.all(10),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 4,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
      ),
      itemCount: stickers.length + 1,
      itemBuilder: (_, i) {
        if (i == 0) {
          return InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: _creating ? null : _create,
            child: Container(
              decoration: BoxDecoration(
                color: AppColors.surfaceTint,
                borderRadius: BorderRadius.circular(14),
              ),
              child: _creating
                  ? const Center(child: CircularProgressIndicator())
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.add_photo_alternate_outlined,
                          color: AppColors.primary,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Create'.tr,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary,
                          ),
                        ),
                      ],
                    ),
            ),
          );
        }
        final sticker = stickers[i - 1];
        return GestureDetector(
          onTap: () =>
              Navigator.pop(context, PickedMedia(sticker, isGif: false)),
          onLongPress: () => _confirmDelete(sticker),
          child: Image.file(sticker, fit: BoxFit.contain, cacheWidth: 256),
        );
      },
    );
  }
}
