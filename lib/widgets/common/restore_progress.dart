import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/restore_task.dart';

/// Progress of a background restore: a bar plus what is being restored.
/// Shows nothing while no restore has been started.
class RestoreProgress extends StatelessWidget {
  /// Compact strip for the top of the home screen (can be dismissed when
  /// done) instead of the roomier card used on the sign-up screen.
  final bool banner;

  const RestoreProgress({super.key, this.banner = false});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<RestoreState?>(
      valueListenable: RestoreTask.instance.state,
      builder: (context, state, _) {
        if (state == null) return const SizedBox.shrink();
        if (state.needsPassword) {
          // The sign-up screen asks by itself; on the home screen the
          // banner offers it (the restore may need it after leaving there).
          if (!banner) return const SizedBox.shrink();
          return Material(
            color: AppColors.surfaceTint,
            child: InkWell(
              onTap: () => resumeRestoreWithPassword(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.lock_outline_rounded,
                      size: 18,
                      color: AppColors.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Your backup is protected. Tap to enter its password.'
                            .tr,
                        style: TextStyle(
                          fontSize: 13,
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    InkWell(
                      onTap: RestoreTask.instance.dismiss,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        final failed = state.error != null;
        final text = failed
            ? state.error!.tr
            : state.finished
            ? (state.added == 0
                  ? 'Everything in the backup is already on this phone'.tr
                  : 'Restored ${state.added} messages')
            : state.status.tr;

        final body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  failed
                      ? Icons.error_outline_rounded
                      : state.finished
                      ? Icons.check_circle_outline_rounded
                      : Icons.cloud_download_outlined,
                  size: 18,
                  color: failed
                      ? AppColors.error
                      : state.finished
                      ? AppColors.success
                      : AppColors.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (banner && !state.running)
                  InkWell(
                    onTap: RestoreTask.instance.dismiss,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
            if (state.running) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: state.progress,
                  minHeight: 4,
                  backgroundColor: AppColors.divider,
                ),
              ),
            ],
          ],
        );

        return Container(
          width: double.infinity,
          padding: EdgeInsets.symmetric(
            horizontal: banner ? 16 : 14,
            vertical: banner ? 10 : 12,
          ),
          decoration: BoxDecoration(
            color: AppColors.surfaceTint,
            borderRadius: banner ? null : BorderRadius.circular(14),
          ),
          child: body,
        );
      },
    );
  }
}

/// Asks for the backup's password (or 64-digit key) and carries on with
/// the restore that needed it. Cancel stops the restore.
Future<void> resumeRestoreWithPassword(BuildContext context) async {
  final task = RestoreTask.instance;
  final wrong = task.state.value?.wrongPassword == true;
  final password = await askBackupPassword(context, wrong: wrong);
  if (password == null || password.isEmpty) {
    task.dismiss();
    return;
  }
  await (task.fromPhone
      ? task.startFromPhone(password: password)
      : task.start(password: password));
}

/// The password (or key) of a protected backup. Null = cancelled.
Future<String?> askBackupPassword(BuildContext context, {bool wrong = false}) {
  final controller = TextEditingController();
  var hidden = true;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text('Backup password'.tr),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'This backup is protected. Enter the password or 64-digit key '
                      'you set for it.'
                  .tr,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: hidden,
              autofocus: true,
              decoration: InputDecoration(
                hintText: 'Password or key'.tr,
                errorText: wrong ? 'Wrong password. Try again.'.tr : null,
                suffixIcon: IconButton(
                  icon: Icon(
                    hidden
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () => setLocal(() => hidden = !hidden),
                ),
              ),
              onSubmitted: (v) => Navigator.pop(ctx, v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel'.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: Text('Restore'.tr),
          ),
        ],
      ),
    ),
  );
}
