import 'dart:convert';
import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:amigos_native/amigos_native.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../config/app_colors.dart';
import '../../services/document_opener.dart';

/// Reads a PDF inside Amigos (rendered by Android's built-in PDF engine),
/// so it opens on every phone, PDF app or not. Pinch to zoom; Share and
/// "Open with" in the bar.
class PdfViewerScreen extends StatefulWidget {
  final String path;
  final String name;

  const PdfViewerScreen({super.key, required this.path, required this.name});

  @override
  State<PdfViewerScreen> createState() => _PdfViewerScreenState();
}

class _PdfViewerScreenState extends State<PdfViewerScreen> {
  List<double>? _ratios;
  bool _failed = false;
  int _page = 0;
  final ScrollController _scroll = ScrollController();
  final Map<int, Future<String?>> _renders = {};
  late final Future<Directory> _dir = _cacheDir();

  @override
  void initState() {
    super.initState();
    _load();
    _scroll.addListener(_trackPage);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<Directory> _cacheDir() async {
    final key = sha1
        .convert(
          utf8.encode('${widget.path}:${File(widget.path).lengthSync()}'),
        )
        .toString()
        .substring(0, 16);
    final dir = Directory(
      p.join((await getTemporaryDirectory()).path, 'pdf', key),
    );
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  Future<void> _load() async {
    final info = await AmigosNative.pdfInfo(widget.path);
    if (!mounted) return;
    if (info == null || info.pages == 0) {
      setState(() => _failed = true);
      return;
    }
    setState(() => _ratios = info.ratios);
  }

  Future<String?> _render(int index, int width) =>
      _renders[index] ??= () async {
        final out = p.join((await _dir).path, '${index}_$width.png');
        if (File(out).existsSync()) return out;
        return AmigosNative.pdfPage(widget.path, index, width, out);
      }();

  void _trackPage() {
    final ratios = _ratios;
    if (ratios == null || !_scroll.hasClients) return;
    final width = MediaQuery.sizeOf(context).width - 16;
    var y = 0.0;
    var page = 0;
    for (var i = 0; i < ratios.length; i++) {
      final h = width * ratios[i] + 8;
      if (y + h / 2 > _scroll.offset) {
        page = i;
        break;
      }
      y += h;
      page = i;
    }
    if (page != _page) setState(() => _page = page);
  }

  @override
  Widget build(BuildContext context) {
    final ratios = _ratios;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final width = MediaQuery.sizeOf(context).width - 16;
    final pixels = (width * dpr).clamp(600, 1800).round();

    return Scaffold(
      backgroundColor: const Color(0xFF2B2B33),
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            if (ratios != null)
              Text(
                '${'Page'.tr} ${_page + 1} / ${ratios.length}',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Share'.tr,
            icon: const Icon(Icons.share_outlined),
            onPressed: () => DocumentOpener.shareFile(widget.path, widget.name),
          ),
          IconButton(
            tooltip: 'Open with'.tr,
            icon: const Icon(Icons.open_in_new_rounded),
            onPressed: () => DocumentOpener.openElsewhere(
              context,
              path: widget.path,
              name: widget.name,
            ),
          ),
        ],
      ),
      body: _failed
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.lock_outline_rounded,
                      size: 48,
                      color: Colors.white54,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'This PDF cannot be shown here (it may be '
                              'password-protected).'
                          .tr,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: () => DocumentOpener.openElsewhere(
                        context,
                        path: widget.path,
                        name: widget.name,
                      ),
                      icon: const Icon(Icons.open_in_new_rounded),
                      label: Text('Open with'.tr),
                    ),
                  ],
                ),
              ),
            )
          : ratios == null
          ? const Center(child: CircularProgressIndicator())
          : InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              child: ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.all(8),
                itemCount: ratios.length,
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: AspectRatio(
                    aspectRatio: 1 / ratios[i],
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        boxShadow: [
                          BoxShadow(color: Colors.black38, blurRadius: 6),
                        ],
                      ),
                      child: FutureBuilder<String?>(
                        future: _render(i, pixels),
                        builder: (context, snap) {
                          final file = snap.data;
                          if (file == null) {
                            return snap.connectionState == ConnectionState.done
                                ? const Icon(Icons.broken_image_outlined)
                                : const Center(
                                    child: SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.4,
                                      ),
                                    ),
                                  );
                          }
                          return Image.file(
                            File(file),
                            fit: BoxFit.fill,
                            gaplessPlayback: true,
                            filterQuality: FilterQuality.medium,
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
