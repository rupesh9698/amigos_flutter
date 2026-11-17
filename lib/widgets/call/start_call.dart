import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../../screens/call/active_call_screen.dart';
import '../../services/call_service.dart';
import '../common/animations.dart' show showAppSnack;
import '../common/blocking_loader.dart';

/// Places a call with a "Starting call…" loader, one at a time: extra taps
/// while it runs do nothing (on a slow network each tap used to become
/// another call). Returns null if the call was not placed; the user has
/// been told why.
Future<T?> startCallWithLoader<T>(
  BuildContext context,
  Future<T> Function() start,
) async {
  if (CallService.starting) return null;
  if (ActiveCallScreenState.activeInstance != null) {
    showAppSnack(context, "You're already in a call".tr, error: true);
    return null;
  }
  CallService.starting = true;
  final closeLoader = showBlockingLoader(
    context,
    icon: Icons.call_rounded,
    title: 'Starting call…'.tr,
  );

  try {
    final result = await start();
    closeLoader();
    return result;
  } on CallNotStarted {
    closeLoader();
    if (context.mounted) {
      showAppSnack(
        context,
        'No internet connection. The call was not started.'.tr,
        error: true,
      );
    }
  } catch (_) {
    closeLoader();
    if (context.mounted) {
      showAppSnack(context, 'Could not start the call'.tr, error: true);
    }
  } finally {
    CallService.starting = false;
  }
  return null;
}
