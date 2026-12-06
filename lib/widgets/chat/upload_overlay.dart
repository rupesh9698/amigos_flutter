import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../../services/chat_repository.dart';

/// Shown over a media bubble while its file is being prepared and uploaded
/// (a ring with the percentage), or after it failed (a retry button).
class UploadOverlay extends StatelessWidget {
  final String messageId;
  final bool failed;
  final VoidCallback? onRetry;

  /// Smaller version for voice notes and documents.
  final bool compact;

  /// Where the ring sits in the bubble (documents: at the end, clear of the
  /// file name and size).
  final AlignmentGeometry alignment;

  const UploadOverlay({
    super.key,
    required this.messageId,
    required this.failed,
    this.onRetry,
    this.compact = false,
    this.alignment = Alignment.center,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Map<String, double>>(
      valueListenable: ChatRepository.instance.uploads,
      builder: (context, uploads, _) {
        final progress = uploads[messageId];
        if (progress == null && !failed) return const SizedBox.shrink();
        final size = compact ? 44.0 : 64.0;

        final Widget inner;
        if (progress == null) {
          // Failed: tap to try again (it resumes from the saved file).
          inner = Tooltip(
            message: 'Retry'.tr,
            child: Icon(
              Icons.refresh_rounded,
              color: Colors.white,
              size: compact ? 24 : 32,
            ),
          );
        } else {
          inner = Stack(
            alignment: Alignment.center,
            children: [
              SizedBox(
                width: size - 10,
                height: size - 10,
                child: CircularProgressIndicator(
                  // Below zero: still preparing (compressing / encrypting).
                  value: progress < 0 ? null : progress.clamp(0.02, 1.0),
                  strokeWidth: 3,
                  color: Colors.white,
                  backgroundColor: Colors.white24,
                ),
              ),
              if (progress >= 0)
                Text(
                  '${(progress * 100).round()}%',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: compact ? 10.5 : 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
            ],
          );
        }

        return Align(
          alignment: alignment,
          child: GestureDetector(
            onTap: progress == null ? onRetry : null,
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.55),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: inner,
            ),
          ),
        );
      },
    );
  }
}
