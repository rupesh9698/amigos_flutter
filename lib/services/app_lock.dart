import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';

import '../config/app_colors.dart';
import 'app_settings.dart';

/// Fingerprint / face / screen-lock check, used for the app lock and for
/// locked chats.
class AppLock {
  AppLock._();

  static final LocalAuthentication _auth = LocalAuthentication();
  static bool _busy = false;

  /// Whether this phone has any screen lock we can ask for.
  static Future<bool> isAvailable() async {
    try {
      return await _auth.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  /// Locked chats open with the phone's fingerprint, face or PIN. Without
  /// any screen lock on the phone that prompt cannot appear, so say why
  /// instead of doing nothing. True if a screen lock is there.
  static Future<bool> requireScreenLock(BuildContext context) async {
    if (await isAvailable()) return true;
    if (!context.mounted) return false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.lock_outline_rounded),
        title: Text('Screen lock needed'.tr),
        content: Text(
          'Locked chats open with your fingerprint, face or phone PIN, but '
                  'this phone has no screen lock. Set one up in your phone settings '
                  'under Security, then try again.'
              .tr,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text('OK'.tr)),
        ],
      ),
    );
    return false;
  }

  /// Asks the user to prove it is them. Falls back to the phone's PIN /
  /// pattern when biometrics are not set up.
  static Future<bool> authenticate(String reason) async {
    if (_busy) return false;
    _busy = true;
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        biometricOnly: false,
        persistAcrossBackgrounding: true,
      );
    } catch (e) {
      debugPrint('authentication failed: $e');
      return false;
    } finally {
      _busy = false;
    }
  }

  /// True while the system prompt is on screen (the app briefly goes
  /// "inactive" for it, which must not count as leaving the app).
  static bool get prompting => _busy;
}

/// Wraps the whole app: when "App lock" is on, covers everything with a lock
/// screen at launch and whenever the app comes back after being away.
class AppLockGate extends StatefulWidget {
  final Widget child;
  const AppLockGate({super.key, required this.child});

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  /// Away for less than this → no need to unlock again.
  static const Duration _grace = Duration(seconds: 30);

  late bool _locked = AppSettings.instance.appLock;
  DateTime? _leftAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_locked) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _unlock());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!AppSettings.instance.appLock || AppLock.prompting) return;
    if (state == AppLifecycleState.paused) {
      _leftAt ??= DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final left = _leftAt;
      _leftAt = null;
      if (!_locked &&
          left != null &&
          DateTime.now().difference(left) > _grace) {
        setState(() => _locked = true);
        _unlock();
      }
    }
  }

  Future<void> _unlock() async {
    final ok = await AppLock.authenticate('Unlock Amigos');
    if (ok && mounted) setState(() => _locked = false);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      textDirection: TextDirection.ltr,
      children: [
        widget.child,
        if (_locked && AppSettings.instance.appLock)
          Positioned.fill(
            child: Material(
              color: AppColors.callBackgroundBottom,
              child: SafeArea(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Image.asset(
                      'assets/icon/logo.png',
                      width: 110,
                      height: 110,
                      cacheWidth: 330,
                    ),
                    const SizedBox(height: 22),
                    Text(
                      'Amigos is locked'.tr,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Unlock to see your chats'.tr,
                      style: TextStyle(color: Colors.white70),
                    ),
                    const SizedBox(height: 28),
                    FilledButton.icon(
                      onPressed: _unlock,
                      icon: const Icon(Icons.fingerprint_rounded),
                      label: Text('Unlock'.tr),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 26,
                          vertical: 14,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
