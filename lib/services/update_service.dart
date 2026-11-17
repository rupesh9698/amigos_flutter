import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:amigos/l10n/l10n.dart';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/app_colors.dart';
import '../widgets/common/animations.dart';

/// In-app updates for Android and iOS, with no paid service involved.
///
/// Two layers:
///  1. Android + Google Play: the native Play in-app update flow (downloads in
///     the background, then asks to restart). Only works for Play installs.
///  2. Everywhere (iOS, and Android builds shared as an APK): a tiny Firestore
///     document says which build is current and which is the oldest one still
///     allowed. Create it once in the Firebase console:
///
///       app_config/version
///         androidBuild     (number)  latest Android build number, e.g. 7
///         androidMinBuild  (number)  builds below this MUST update
///         androidUrl       (string)  Play Store page or APK link
///         iosBuild         (number)
///         iosMinBuild      (number)
///         iosUrl           (string)  App Store / TestFlight link
///         notes            (string)  optional "what's new"
///
///     The build number is the part after `+` in pubspec.yaml's `version`.
class UpdateService {
  UpdateService._();

  static bool _checkedThisLaunch = false;

  static Future<void> check(BuildContext context) async {
    if (_checkedThisLaunch || kIsWeb) return;
    _checkedThisLaunch = true;

    if (Platform.isAndroid && await _tryPlayUpdate(context)) return;
    if (!context.mounted) return;
    await _checkRemoteConfig(context);
  }

  // ── Layer 1: Google Play ───────────────────────────────────────────────────

  /// Returns true if Play is handling an update for this install.
  static Future<bool> _tryPlayUpdate(BuildContext context) async {
    try {
      final info = await InAppUpdate.checkForUpdate();
      if (info.updateAvailability != UpdateAvailability.updateAvailable) {
        return false;
      }

      final urgent =
          info.updatePriority >= 4 ||
          (info.clientVersionStalenessDays ?? 0) >= 14;

      if (urgent && info.immediateUpdateAllowed) {
        await InAppUpdate.performImmediateUpdate();
        return true;
      }
      if (info.flexibleUpdateAllowed) {
        final result = await InAppUpdate.startFlexibleUpdate();
        if (result == AppUpdateResult.success && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              duration: const Duration(days: 1),
              content: Text('Update downloaded'.tr),
              action: SnackBarAction(
                label: 'RESTART'.tr,
                textColor: Colors.white,
                onPressed: InAppUpdate.completeFlexibleUpdate,
              ),
            ),
          );
        }
        return true;
      }
      return false;
    } catch (_) {
      // Not installed from Play (debug build / APK) — fall through.
      return false;
    }
  }

  // ── Layer 2: version document ──────────────────────────────────────────────

  /// iOS without any setup: Apple's public lookup service says which version
  /// is live on the App Store for this app.
  static Future<void> _checkAppStore(
    BuildContext context,
    PackageInfo package,
  ) async {
    try {
      final res = await http
          .get(
            Uri.parse(
              'https://itunes.apple.com/lookup?bundleId=${package.packageName}',
            ),
          )
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return;
      final results = (jsonDecode(res.body)['results'] as List?) ?? const [];
      if (results.isEmpty) return;
      final store = results.first as Map<String, dynamic>;
      final latest = (store['version'] ?? '').toString();
      final url = (store['trackViewUrl'] ?? '').toString();
      if (url.isEmpty || !_isNewer(latest, package.version)) return;

      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString('update_dismissed_ios') == latest) return;
      await prefs.setString('update_dismissed_ios', latest);
      if (!context.mounted) return;
      await _showSheet(
        context,
        url: url,
        notes: (store['releaseNotes'] ?? '').toString(),
        forced: false,
      );
    } catch (e) {
      debugPrint('App Store check skipped: $e');
    }
  }

  /// Compares dotted versions ("1.10.0" > "1.9.3").
  static bool _isNewer(String candidate, String current) {
    List<int> parts(String v) =>
        v.split('.').map((p) => int.tryParse(p) ?? 0).toList();
    final a = parts(candidate), b = parts(current);
    for (var i = 0; i < 3; i++) {
      final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }

  static Future<void> _checkRemoteConfig(BuildContext context) async {
    try {
      final package = await PackageInfo.fromPlatform();
      final current = int.tryParse(package.buildNumber) ?? 0;

      final doc = await FirebaseFirestore.instance
          .collection('app_config')
          .doc('version')
          .get();
      final data = doc.data();
      if (data == null) {
        // No version document: on iOS ask the App Store itself.
        if (Platform.isIOS && context.mounted) {
          await _checkAppStore(context, package);
        }
        return;
      }

      final prefix = Platform.isIOS ? 'ios' : 'android';
      final latest = (data['${prefix}Build'] as num?)?.toInt() ?? 0;
      final minimum = (data['${prefix}MinBuild'] as num?)?.toInt() ?? 0;
      final url = (data['${prefix}Url'] ?? '').toString();
      final notes = (data['notes'] ?? '').toString();
      if (url.isEmpty || current >= latest) return;

      final forced = current < minimum;
      if (!forced) {
        // Optional updates are offered once per new build, not every launch.
        final prefs = await SharedPreferences.getInstance();
        if (prefs.getInt('update_dismissed_build') == latest) return;
        await prefs.setInt('update_dismissed_build', latest);
      }
      if (!context.mounted) return;
      await _showSheet(context, url: url, notes: notes, forced: forced);
    } catch (e) {
      debugPrint('update check skipped: $e');
    }
  }

  static Future<void> _showSheet(
    BuildContext context, {
    required String url,
    required String notes,
    required bool forced,
  }) {
    Future<void> open() async {
      final uri = Uri.tryParse(url);
      if (uri != null) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    }

    return showModalBottomSheet<void>(
      context: context,
      isDismissible: !forced,
      enableDrag: !forced,
      builder: (ctx) => PopScope(
        canPop: !forced,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 26, 24, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FadeSlideIn(
                  child: Container(
                    width: 76,
                    height: 76,
                    decoration: const BoxDecoration(
                      gradient: AppColors.brandGradient,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.rocket_launch_rounded,
                      color: Colors.white,
                      size: 36,
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  forced ? 'Update required' : 'A new version is ready',
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  notes.isNotEmpty
                      ? notes
                      : forced
                      ? 'This version of Amigos is no longer supported. '
                            'Please update to keep chatting.'
                      : 'Get the latest features and fixes.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14.5,
                    height: 1.45,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 22),
                ElevatedButton(onPressed: open, child: Text('Update now'.tr)),
                if (!forced)
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text('Later'.tr),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
