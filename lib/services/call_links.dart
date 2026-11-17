import 'dart:async';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_colors.dart';
import '../models/call_model.dart';
import '../screens/call/active_call_screen.dart';
import '../widgets/common/animations.dart';
import '../widgets/common/qr_sheet.dart';
import 'call_log.dart';
import 'call_service.dart';
import 'deep_links.dart';
import 'notification_service.dart';
import 'permission_service.dart';

/// Call links (create, share, join) and the missed-call badge.
class CallLinks {
  CallLinks._();

  /// Unseen missed calls (the badge on the Calls tab).
  static final ValueNotifier<int> missed = ValueNotifier(0);

  static Future<void> refreshMissed() async {
    final prefs = await SharedPreferences.getInstance();
    final seen = prefs.getInt('calls_seen_at') ?? 0;
    final history = await CallLog.history();
    missed.value = history
        .where(
          (e) =>
              !e.outgoing &&
              e.status == 'missed' &&
              e.time.millisecondsSinceEpoch > seen,
        )
        .length;
  }

  /// The Calls tab was opened: the badge goes.
  static Future<void> markMissedSeen() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('calls_seen_at', DateTime.now().millisecondsSinceEpoch);
    missed.value = 0;
  }

  /// Routes `…/c/<code>` links here.
  static void register() {
    DeepLinks.onCallLink = (code) async {
      final ctx = NotificationService.navigatorKey.currentContext;
      if (ctx == null) return;
      if (ActiveCallScreenState.activeInstance != null) {
        showAppSnack(ctx, "You're already in a call".tr, error: true);
        return;
      }
      try {
        final call = await CallService().joinCallLink(code);
        // Not awaited: the call screen stays open for the whole call.
        if (ctx.mounted) unawaited(join(ctx, call));
      } catch (_) {
        if (ctx.mounted) {
          showAppSnack(ctx, 'This call link no longer works'.tr, error: true);
        }
      }
    };
    CallLog.changes.addListener(refreshMissed);
    refreshMissed();
  }

  static Future<void> join(BuildContext context, CallModel call) async {
    final granted = call.type == CallType.video
        ? await PermissionService.requestCameraAndMicPermission(context)
        : await PermissionService.requestMicrophonePermission(context);
    if (!granted || !context.mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ActiveCallScreen(
          call: call,
          isCaller: false,
          groupName: 'Call link'.tr,
        ),
      ),
    );
  }

  static Future<void> share(BuildContext context, CallModel call) =>
      showQrSheet(
        context,
        title: call.type == CallType.video
            ? 'Video call link'.tr
            : 'Voice call link'.tr,
        subtitle: 'Anyone with this link can join the call for 7 days.'.tr,
        link: DeepLinks.call(call.linkCode),
        extra: [
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () {
                Navigator.pop(context);
                join(context, call);
              },
              icon: const Icon(Icons.call_rounded),
              label: Text('Join now'.tr),
            ),
          ),
        ],
      );

  /// Asks voice or video, creates the link and shows it.
  static Future<void> create(BuildContext context) async {
    final type = await showModalBottomSheet<CallType>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 8),
              child: Text(
                'Create call link'.tr,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.call_rounded, color: AppColors.primary),
              title: Text('Voice call'.tr),
              onTap: () => Navigator.pop(ctx, CallType.voice),
            ),
            ListTile(
              leading: const Icon(
                Icons.videocam_rounded,
                color: AppColors.primary,
              ),
              title: Text('Video call'.tr),
              onTap: () => Navigator.pop(ctx, CallType.video),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (type == null || !context.mounted) return;
    try {
      final call = await CallService().createCallLink(type);
      if (context.mounted) await share(context, call);
    } catch (_) {
      if (context.mounted) {
        showAppSnack(context, 'Could not create the link'.tr, error: true);
      }
    }
  }
}
