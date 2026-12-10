import 'dart:io';

import 'package:amigos/l10n/l10n.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../config/app_colors.dart';
import '../config/app_routes.dart';
import '../providers/auth_provider.dart' as ap;
import '../widgets/common/animations.dart';
import 'accounts_service.dart';
import 'local_db.dart';
import 'two_step_service.dart';

/// Settings → Delete account: removes the account and everything the
/// server keeps about it (the `deleteAccount` function), then this phone's
/// copy of its chats, and signs out.
class AccountDeletion {
  AccountDeletion._();

  static Future<void> start(BuildContext context) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final auth = context.read<ap.AuthProvider>();
    final navigator = Navigator.of(context);

    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded, color: AppColors.error),
        title: Text('Delete your account?'.tr),
        content: Text(
          'This permanently deletes your profile, username, friends, stories '
                  'and group memberships, and signs you out. Chats on this '
                  'phone are deleted too. Messages you already sent stay on '
                  'the phones of the people who got them. This cannot be '
                  'undone.'
              .tr,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: Text('Cancel'.tr),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(d, true),
            child: Text('Delete account'.tr),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;

    // The two-step PIN, when it is on, is checked by the server.
    String? pin;
    try {
      if ((await TwoStepService.instance.status()).enabled) {
        if (!context.mounted) return;
        pin = await _askPin(context);
        if (pin == null) return;
      }
    } catch (_) {
      if (context.mounted) {
        _snack(context, 'Check your connection and try again.');
      }
      return;
    }
    if (!context.mounted) return;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          PopScope(canPop: false, child: const DeletingAccountDialog()),
    );
    try {
      await FirebaseFunctions.instance
          .httpsCallable(
            'deleteAccount',
            options: HttpsCallableOptions(timeout: const Duration(minutes: 5)),
          )
          .call({'pin': ?pin});
    } on FirebaseFunctionsException catch (e) {
      navigator.pop();
      if (context.mounted) {
        _snack(
          context,
          e.code == 'permission-denied'
              ? 'Wrong PIN. Try again.'
              : 'Could not delete your account. Try again.',
        );
      }
      return;
    } catch (_) {
      navigator.pop();
      if (context.mounted) {
        _snack(context, 'Could not delete your account. Try again.');
      }
      return;
    }

    // Gone on the server: clear this phone too.
    await AccountsService.instance.forget(uid);
    await auth.logout(replaced: true);
    try {
      final db = File(await LocalDb.pathFor(uid));
      for (final f in [db, File('${db.path}-wal'), File('${db.path}-shm')]) {
        if (f.existsSync()) f.deleteSync();
      }
    } catch (_) {}
    navigator.pushNamedAndRemoveUntil(AppRoutes.login, (r) => false);
  }

  static Future<String?> _askPin(BuildContext context) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Enter your two-step PIN'.tr),
        content: TextField(
          controller: controller,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          maxLength: 6,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 22, letterSpacing: 8),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text('Cancel'.tr),
          ),
          FilledButton(
            onPressed: () {
              if (controller.text.length == 6) {
                Navigator.pop(d, controller.text);
              }
            },
            child: Text('Continue'.tr),
          ),
        ],
      ),
    );
  }

  static void _snack(BuildContext context, String text) =>
      showAppSnack(context, text.tr, error: true);
}

/// Shown while the account is being deleted.
class DeletingAccountDialog extends StatelessWidget {
  const DeletingAccountDialog({super.key});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      // The same above and below: by itself there is more below, for buttons.
      contentPadding: const EdgeInsets.all(24),
      content: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const SizedBox.square(
            dimension: 28,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
          const SizedBox(width: 18),
          Flexible(child: Text('Deleting your account…'.tr)),
        ],
      ),
    );
  }
}
