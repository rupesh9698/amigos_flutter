import 'dart:async';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:amigos/l10n/l10n.dart';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/app_colors.dart';
import '../config/whats_new.dart';
import '../widgets/common/animations.dart';
import 'backup_service.dart';
import 'call_service.dart';
import 'call_session.dart';
import 'chat_repository.dart';
import 'live_location_service.dart';
import 'local_db.dart';
import 'notification_service.dart';
import 'pip_service.dart';
import 'restore_task.dart';
import 'two_pane.dart';
import 'voice_player.dart';
import 'voice_room_service.dart';

enum UpdateStage {
  none,

  /// Google Play is downloading it; the old version is still running.
  downloading,

  /// Downloaded, waiting for a restart.
  ready,
  installing,
  failed,

  /// This is the first start after an update.
  updated,
}

/// In-app updates for Android and iOS, with no paid service involved.
///
/// Two layers:
///  1. Android + Google Play: the native Play in-app update flow. Play asks and
///     downloads in the background; the banner on the main screen
///     (`UpdateBanner`) says how far it is and offers the restart. Only works
///     for Play installs.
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

  /// What the update banner shows.
  static final ValueNotifier<UpdateStage> stage = ValueNotifier(
    UpdateStage.none,
  );

  /// The version just installed, and what is new in it (for
  /// [UpdateStage.updated]).
  static String version = '';
  static List<String> whatsNew = const [];

  static bool _checkedThisLaunch = false;

  static Future<void> check(BuildContext context) async {
    if (_checkedThisLaunch || kIsWeb) return;
    _checkedThisLaunch = true;

    await _noteVersion();
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addObserver(_observer);
      if (await _tryPlayUpdate()) return;
    }
    if (!context.mounted) return;
    await _checkRemoteConfig(context);
  }

  /// The banner was closed.
  static void dismiss() => stage.value = UpdateStage.none;

  // ── "Amigos is updated" ────────────────────────────────────────────────────

  static const String _buildKey = 'last_build';

  static Future<void> _noteVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final build = int.tryParse(info.buildNumber) ?? 0;
      final prefs = await SharedPreferences.getInstance();
      final last = prefs.getInt(_buildKey);
      if (last == build) return;
      await prefs.setInt(_buildKey, build);
      // Versions up to 1.5.0 (8) did not write it down.
      final before = last ?? (_updatedInPlace(info) ? 8 : build);
      if (build <= before) return;
      version = info.version;
      whatsNew = whatsNewSince(before);
      stage.value = UpdateStage.updated;
    } catch (e) {
      debugPrint('version note skipped: $e');
    }
  }

  /// Not a fresh install.
  static bool _updatedInPlace(PackageInfo info) {
    final installed = info.installTime, updated = info.updateTime;
    return installed != null &&
        updated != null &&
        updated.difference(installed) > const Duration(minutes: 1);
  }

  // ── Layer 1: Google Play ───────────────────────────────────────────────────

  static final _UpdateObserver _observer = _UpdateObserver();
  static StreamSubscription<InstallStatus>? _events;
  static Timer? _poll;
  static Timer? _leftTimer;

  /// "No thanks" to Play's prompt: not asked again for this version until
  /// then (it used to ask at every start).
  static const Duration _askAgainAfter = Duration(days: 3);
  static const String _laterKey = 'update_later';

  /// Returns true if Play is handling an update for this install.
  static Future<bool> _tryPlayUpdate({bool retry = false}) async {
    try {
      final info = await InAppUpdate.checkForUpdate();
      // One accepted earlier, before the app was closed.
      if (_adopt(info.installStatus)) return true;
      if (info.updateAvailability != UpdateAvailability.updateAvailable) {
        return false;
      }

      final urgent =
          info.updatePriority >= 4 ||
          (info.clientVersionStalenessDays ?? 0) >= 14;

      if (urgent && info.immediateUpdateAllowed && !_inCall) {
        await InAppUpdate.performImmediateUpdate();
        return true;
      }
      if (!info.flexibleUpdateAllowed) return false;
      final code = info.availableVersionCode ?? 0;
      if (!retry && !urgent && await _saidLater(code)) return true;
      await _download(code, retry: retry);
      return true;
    } catch (_) {
      // Not installed from Play (debug build / APK) — fall through.
      return false;
    }
  }

  /// Play's own "Update" prompt, then the download. Returns when it is
  /// downloaded, refused or failed.
  static Future<void> _download(int code, {required bool retry}) async {
    _events ??= InAppUpdate.installUpdateListener.listen(
      _onStatus,
      onError: (_) {},
    );
    try {
      switch (await InAppUpdate.startFlexibleUpdate()) {
        case AppUpdateResult.success:
          stage.value = UpdateStage.ready;
        case AppUpdateResult.userDeniedUpdate:
          if (retry) stage.value = UpdateStage.none;
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(
            _laterKey,
            '$code:${DateTime.now().millisecondsSinceEpoch}',
          );
        case AppUpdateResult.inAppUpdateFailed:
          _failed(retry);
      }
    } catch (e) {
      debugPrint('update download: $e');
      _failed(retry);
    }
  }

  /// Said only if the user knows an update was under way.
  static void _failed(bool retry) {
    if (retry || stage.value == UpdateStage.downloading) {
      stage.value = UpdateStage.failed;
    }
  }

  static Future<bool> _saidLater(int code) async {
    final prefs = await SharedPreferences.getInstance();
    final parts = (prefs.getString(_laterKey) ?? '').split(':');
    if (parts.length != 2 || parts[0] != '$code') return false;
    final at = int.tryParse(parts[1]) ?? 0;
    return DateTime.now().millisecondsSinceEpoch - at <
        _askAgainAfter.inMilliseconds;
  }

  static void _onStatus(InstallStatus status) {
    switch (status) {
      case InstallStatus.pending:
      case InstallStatus.downloading:
        stage.value = UpdateStage.downloading;
      case InstallStatus.downloaded:
        stage.value = UpdateStage.ready;
      case InstallStatus.installing:
        stage.value = UpdateStage.installing;
      case InstallStatus.failed:
        stage.value = UpdateStage.failed;
      case InstallStatus.canceled:
        stage.value = UpdateStage.none;
      case InstallStatus.installed:
      case InstallStatus.unknown:
        break;
    }
  }

  /// Carries on with an update that is already under way.
  static bool _adopt(InstallStatus status) {
    final underWay = const {
      InstallStatus.pending,
      InstallStatus.downloading,
      InstallStatus.downloaded,
      InstallStatus.installing,
    }.contains(status);
    if (!underWay) return false;
    _onStatus(status);
    if (stage.value == UpdateStage.downloading) _startPolling();
    return true;
  }

  /// A download started before the app was closed reports nothing by
  /// itself: asked about now and then, for up to 20 minutes.
  static void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 15), (t) async {
      if (stage.value != UpdateStage.downloading) return t.cancel();
      if (t.tick > 80) {
        t.cancel();
        stage.value = UpdateStage.none;
        return;
      }
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      await _refresh();
    });
  }

  static Future<void> _refresh() async {
    try {
      final status = (await InAppUpdate.checkForUpdate()).installStatus;
      if (status == InstallStatus.unknown) {
        stage.value = UpdateStage.none;
      } else {
        _onStatus(status);
      }
    } catch (_) {}
  }

  static Future<void> retry() async {
    if (!await _tryPlayUpdate(retry: true)) stage.value = UpdateStage.failed;
  }

  static bool get _inCall =>
      CallSession.instance.active ||
      CallService.starting ||
      VoiceRoomService.instance.active ||
      VoiceRoomService.instance.connecting;

  /// Installs the downloaded update; the app closes and opens again.
  /// Returns why not, if it can't right now.
  static String? restart() {
    if (_inCall) return 'Finish your call first';
    if (RestoreTask.instance.running) {
      return 'Wait until your chats are restored';
    }
    _install();
    return null;
  }

  static void _install() {
    stage.value = UpdateStage.installing;
    // Never answers when it works: the app is closed by then.
    unawaited(
      InAppUpdate.completeFlexibleUpdate().catchError((Object e) {
        debugPrint('update install: $e');
        stage.value = UpdateStage.failed;
      }),
    );
    // Still here: offer it again.
    Timer(const Duration(seconds: 90), () {
      if (stage.value == UpdateStage.installing) unawaited(_refresh());
    });
  }

  /// The app went to the background with an update ready. Android installs
  /// it unseen then, but it closes the app: only if nothing is lost by that.
  static Future<void> _installWhileAway() async {
    if (stage.value != UpdateStage.ready || !_away) return;
    final nav = NotificationService.navigatorKey.currentState;
    // Something is open (a chat, a story being made): it would be gone.
    if (nav == null || nav.canPop() || TwoPane.active) return;
    if (_inCall ||
        RestoreTask.instance.running ||
        BackupService.instance.autoRunning ||
        ChatRepository.instance.downloadingAny ||
        VoicePlayer.instance.state.value.playing ||
        LiveLocationService.instance.active.value.isNotEmpty) {
      return;
    }
    // The photo picker or camera is open over the app.
    if (await PipService.isPicking()) return;
    try {
      final me = FirebaseAuth.instance.currentUser?.uid;
      if (me != null) {
        final pending = await LocalDb.instance.pendingOutgoing(me);
        if (pending.any((m) => m.extra['sched'] == null)) return;
      }
    } catch (_) {
      return;
    }
    if (stage.value == UpdateStage.ready && _away) _install();
  }

  static bool get _away {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden;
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

class _UpdateObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      UpdateService._leftTimer?.cancel();
      if (UpdateService.stage.value == UpdateStage.installing) {
        unawaited(UpdateService._refresh());
      }
    } else if (state == AppLifecycleState.paused) {
      UpdateService._leftTimer?.cancel();
      // Not for a quick look at another app.
      UpdateService._leftTimer = Timer(
        const Duration(seconds: 5),
        UpdateService._installWhileAway,
      );
    }
  }
}
