import 'dart:io';

import 'package:amigos/config/cache_config.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../services/secure_screen.dart';

class ImagePreviewDialog extends StatefulWidget {
  final String imageUrl;
  final bool isGif;

  /// A copy already saved on this device — shown instead of downloading.
  final String? localPath;

  /// A profile (or group) photo: it cannot be saved, screenshots and screen
  /// recordings show black, and it is only cached privately.
  final bool protected;

  const ImagePreviewDialog({
    super.key,
    required this.imageUrl,
    required this.isGif,
    this.localPath,
    this.protected = false,
  });

  @override
  State<ImagePreviewDialog> createState() => ImagePreviewDialogState();
}

class ImagePreviewDialogState extends State<ImagePreviewDialog> {
  @override
  void initState() {
    super.initState();
    if (widget.protected) SecureScreen.enable();
  }

  @override
  void dispose() {
    if (widget.protected) SecureScreen.disable();
    super.dispose();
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
              child: widget.localPath != null
                  ? Image.file(
                      File(widget.localPath!),
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                    )
                  : widget.isGif
                  ? Image.network(
                      widget.imageUrl,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                    )
                  : CachedNetworkImage(
                      imageUrl: widget.imageUrl,
                      cacheManager: widget.protected
                          ? ProfileCacheManager.instance
                          : AmigosImageCacheManager.instance,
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
        ],
      ),
    );
  }
}
