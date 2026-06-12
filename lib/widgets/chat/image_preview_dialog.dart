import 'package:amigos/config/app_colors.dart';
import 'package:amigos/config/cache_config.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:gal/gal.dart';

class ImagePreviewDialog extends StatefulWidget {
  final String imageUrl;
  final bool isGif;

  const ImagePreviewDialog({
    super.key,
    required this.imageUrl,
    required this.isGif,
  });

  @override
  State<ImagePreviewDialog> createState() => ImagePreviewDialogState();
}

class ImagePreviewDialogState extends State<ImagePreviewDialog> {
  bool _isSaving = false;
  String? _saveMessage;

  Future<void> _handleSave() async {
    if (_isSaving) return;

    setState(() {
      _isSaving = true;
      _saveMessage = null;
    });

    try {
      final url = widget.imageUrl;
      if (url.isEmpty) throw Exception("Invalid URL");

      final response = await http.get(Uri.parse(url));

      await Gal.putImageBytes(response.bodyBytes);

      if (mounted) {
        setState(() => _saveMessage = 'Image saved to gallery ✅');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saveMessage = 'Failed to save image');
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);

      await Future.delayed(const Duration(seconds: 2));
      if (mounted) setState(() => _saveMessage = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      // Full screen — no AppBar, no status bar intrusion
      body: Stack(
        fit: StackFit.expand, // ← KEY: fills entire screen including zoom area
        children: [
          // ── Zoomable image — takes FULL screen ──────────────────────────
          InteractiveViewer(
            panEnabled: true,
            minScale: 0.5,
            maxScale: 5.0,
            child: SizedBox.expand(
              // ← forces full screen bounds
              child: widget.isGif
                  ? Image.network(
                      widget.imageUrl,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                    )
                  : CachedNetworkImage(
                      imageUrl: widget.imageUrl,
                      cacheManager: AmigosImageCacheManager.instance,
                      fit: BoxFit.contain,
                    ),
            ),
          ),

          // ── Back button ─────────────────────────────────────────────────
          Positioned(
            top: MediaQuery.of(context).padding.top + 8,
            left: 8,
            child: IconButton(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.arrow_back, color: Colors.white, size: 26),
              style: IconButton.styleFrom(backgroundColor: Colors.black45),
            ),
          ),

          // ── Download button ─────────────────────────────────────────────
          Positioned(
            bottom: MediaQuery.of(context).padding.bottom + 16,
            right: 16,
            child: FloatingActionButton.small(
              heroTag: 'preview_download',
              onPressed: _isSaving ? null : _handleSave,
              backgroundColor: AppColors.primary,
              child: _isSaving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    )
                  : const Icon(Icons.download, color: Colors.white),
            ),
          ),

          // ── Save feedback toast ─────────────────────────────────────────
          if (_saveMessage != null)
            Positioned(
              bottom: MediaQuery.of(context).padding.bottom + 80,
              left: 24,
              right: 24,
              child: AnimatedOpacity(
                opacity: 1.0,
                duration: const Duration(milliseconds: 300),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _saveMessage!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
