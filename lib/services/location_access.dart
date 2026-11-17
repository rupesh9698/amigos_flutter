import 'dart:async';

import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

import '../widgets/common/animations.dart' show showAppSnack;

/// Gets the phone ready to read the location, the way users expect:
///  1. Location (GPS) off → ask to turn it on, open the setting, and carry
///     on by itself once the user comes back with it on;
///  2. then the location permission (and, if it was denied for good, an
///     offer to open the app's settings).
/// Returns true when the location can be read.
class LocationAccess {
  LocationAccess._();

  static Future<bool> ensure(BuildContext context, {String? why}) async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      if (!context.mounted) return false;
      final turnOn = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          icon: const Icon(Icons.location_off_rounded, size: 34),
          title: Text('Turn on location'.tr),
          content: Text(
            why ?? 'Your phone\'s location is off. Turn it on to continue.'.tr,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text('Not now'.tr),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: Text('Turn on'.tr),
            ),
          ],
        ),
      );
      if (turnOn != true) return false;
      if (!await _turnOnAndWait()) {
        if (context.mounted) {
          showAppSnack(context, 'Location is still off'.tr, error: true);
        }
        return false;
      }
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.deniedForever) {
      if (!context.mounted) return false;
      final open = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('Allow location'.tr),
          content: Text(
            'Location permission was turned off for Amigos. Allow it in '
                    'the app settings.'
                .tr,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text('Not now'.tr),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: Text('Open settings'.tr),
            ),
          ],
        ),
      );
      if (open == true) {
        await Geolocator.openAppSettings();
        await _backInApp();
        permission = await Geolocator.checkPermission();
      }
    }
    final ok =
        permission == LocationPermission.always ||
        permission == LocationPermission.whileInUse;
    if (!ok && context.mounted) {
      showAppSnack(context, 'Location permission is needed'.tr, error: true);
    }
    return ok;
  }

  /// Opens the Location setting; true once it is on (checked as soon as the
  /// user is back in the app, or the moment the system reports it).
  static Future<bool> _turnOnAndWait() async {
    final on = Completer<bool>();
    final sub = Geolocator.getServiceStatusStream().listen((status) {
      if (status == ServiceStatus.enabled && !on.isCompleted) {
        on.complete(true);
      }
    }, onError: (_) {});
    await Geolocator.openLocationSettings();
    unawaited(
      _backInApp().then((_) async {
        if (!on.isCompleted) {
          on.complete(await Geolocator.isLocationServiceEnabled());
        }
      }),
    );
    try {
      return await on.future.timeout(
        const Duration(minutes: 3),
        onTimeout: () => false,
      );
    } finally {
      await sub.cancel();
    }
  }

  /// Completes when the app is in the foreground again.
  static Future<void> _backInApp() {
    final back = Completer<void>();
    late final AppLifecycleListener listener;
    listener = AppLifecycleListener(
      onResume: () {
        if (!back.isCompleted) back.complete();
        listener.dispose();
      },
    );
    return back.future.timeout(
      const Duration(minutes: 3),
      onTimeout: listener.dispose,
    );
  }
}
