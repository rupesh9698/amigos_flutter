import 'dart:async';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/update_service.dart';
import 'animations.dart';

/// The app update, from download to "Amigos is updated", at the top of the
/// main screen. It stays until it is done: a message that goes away left
/// people thinking the update had finished by itself.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<UpdateStage>(
      valueListenable: UpdateService.stage,
      builder: (context, stage, _) => AnimatedSize(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        alignment: Alignment.topCenter,
        child: switch (stage) {
          UpdateStage.none => const SizedBox(width: double.infinity),
          UpdateStage.downloading => _Strip(
            icon: Icons.downloading_rounded,
            title: 'Downloading update…'.tr,
            text: "You can keep using Amigos. It isn't installed yet.".tr,
            busy: true,
          ),
          UpdateStage.ready => _Strip(
            icon: Icons.system_update_rounded,
            title: 'Update ready'.tr,
            text: 'Restart Amigos to finish.'.tr,
            action: 'Restart now'.tr,
            onAction: () {
              final why = UpdateService.restart();
              if (why != null) showAppSnack(context, why.tr);
            },
          ),
          UpdateStage.installing => _Strip(
            icon: Icons.system_update_rounded,
            title: 'Installing update…'.tr,
            text: 'Amigos will close and open again.'.tr,
            busy: true,
          ),
          UpdateStage.failed => _Strip(
            icon: Icons.error_outline_rounded,
            color: AppColors.error,
            title: 'Update failed'.tr,
            text: 'Check your internet connection.'.tr,
            action: 'Try again'.tr,
            onAction: () => unawaited(UpdateService.retry()),
            onClose: UpdateService.dismiss,
          ),
          UpdateStage.updated => _Strip(
            icon: Icons.check_circle_outline_rounded,
            color: AppColors.success,
            title: '${'Amigos is updated to'.tr} ${UpdateService.version}',
            action: UpdateService.whatsNew.isEmpty ? null : "What's new".tr,
            onAction: () {
              unawaited(_showWhatsNew(context));
              UpdateService.dismiss();
            },
            onClose: UpdateService.dismiss,
          ),
        },
      ),
    );
  }

  static Future<void> _showWhatsNew(BuildContext context) {
    final lines = UpdateService.whatsNew;
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 26, 24, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${"What's new in".tr} ${UpdateService.version}',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 16),
              for (final line in lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.check_rounded,
                        size: 20,
                        color: AppColors.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          line.tr,
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.35,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text('OK'.tr),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Strip extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String? text;
  final bool busy;
  final String? action;
  final VoidCallback? onAction;
  final VoidCallback? onClose;

  const _Strip({
    required this.icon,
    required this.title,
    this.color = AppColors.primary,
    this.text,
    this.busy = false,
    this.action,
    this.onAction,
    this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final text = this.text;
    final action = this.action;
    return Material(
      color: AppColors.surfaceTint,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
            child: Row(
              children: [
                Icon(icon, size: 22, color: color),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      if (text != null)
                        Text(
                          text,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.3,
                            color: AppColors.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (action != null)
                  TextButton(
                    onPressed: onAction,
                    child: Text(
                      action,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                if (onClose != null)
                  IconButton(
                    onPressed: onClose,
                    tooltip: 'Close'.tr,
                    icon: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: AppColors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          if (busy)
            const LinearProgressIndicator(
              minHeight: 3,
              color: AppColors.primary,
              backgroundColor: Colors.transparent,
            ),
        ],
      ),
    );
  }
}
