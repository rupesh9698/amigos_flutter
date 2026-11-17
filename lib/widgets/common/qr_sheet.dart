import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../../config/app_colors.dart';
import 'animations.dart';

/// A link with its QR code: share it, copy it, or let someone scan it.
Future<void> showQrSheet(
  BuildContext context, {
  required String title,
  required String subtitle,
  required String link,
  List<Widget> extra = const [],
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 22, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
              ),
              child: QrImageView(
                data: link,
                size: 220,
                eyeStyle: const QrEyeStyle(
                  eyeShape: QrEyeShape.circle,
                  color: Color(0xFF4B44CC),
                ),
                dataModuleStyle: const QrDataModuleStyle(
                  dataModuleShape: QrDataModuleShape.circle,
                  color: Color(0xFF1B1B2F),
                ),
              ),
            ),
            const SizedBox(height: 14),
            SelectableText(
              link,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.primary, fontSize: 13),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: link));
                      showAppSnack(ctx, 'Copied'.tr);
                    },
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: Text('Copy'.tr),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => SharePlus.instance.share(
                      ShareParams(text: link, subject: title),
                    ),
                    icon: const Icon(Icons.share_rounded, size: 18),
                    label: Text('Share'.tr),
                  ),
                ),
              ],
            ),
            ...extra,
          ],
        ),
      ),
    ),
  );
}
