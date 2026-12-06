import 'dart:async';

import '../widgets/common/blocking_loader.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';

import '../config/app_routes.dart';
import '../screens/group/join_group_screen.dart';
import '../screens/post/user_stories_screen.dart';
import 'notification_service.dart';

/// Links that open Amigos:
///
///   https://amigos-2378.web.app/g/<code>      join a group
///   https://amigos-2378.web.app/c/<code>      join a call
///   https://amigos-2378.web.app/u/`<username>`  someone's profile
///
/// (and the same paths with the `amigos://` scheme, which work even before
/// the website is set up).
class DeepLinks {
  DeepLinks._();

  static const String webBase = 'https://amigos-2378.web.app';

  static String group(String code) => '$webBase/g/$code';
  static String call(String code) => '$webBase/c/$code';
  static String profile(String username) => '$webBase/u/$username';

  static final AppLinks _links = AppLinks();
  static StreamSubscription<Uri>? _sub;

  static Future<void> _withLoader(
    String title,
    IconData icon,
    Future<void> Function() job,
  ) async {
    final ctx = NotificationService.navigatorKey.currentContext;
    final close = ctx == null
        ? null
        : showBlockingLoader(ctx, title: title, icon: icon);
    try {
      await job().timeout(const Duration(seconds: 30));
    } catch (_) {
    } finally {
      close?.call();
    }
  }

  /// Handlers for call and profile links (set by the parts that own them).
  static Future<void> Function(String code)? onCallLink;
  static Future<void> Function(String username)? onProfileLink;

  /// Call once the signed-in home screen is up.
  static Future<void> start() async {
    _sub ??= _links.uriLinkStream.listen(handle, onError: (_) {});
    try {
      final first = await _links.getInitialLink();
      if (first != null) await handle(first);
    } catch (_) {}
  }

  static void stop() {
    _sub?.cancel();
    _sub = null;
  }

  /// Whether [uri] is one of ours.
  static bool isOurs(Uri uri) =>
      uri.scheme == 'amigos' || uri.toString().startsWith(webBase);

  /// A link is being opened: further taps wait (a slow network used to
  /// open the same call 3-4 times).
  static bool _busy = false;

  /// True if [uri] was an Amigos link (and has been acted on).
  static Future<bool> handle(Uri uri) async {
    if (!isOurs(uri)) return false;
    if (_busy) return true;
    _busy = true;
    try {
      return await _open(uri);
    } finally {
      _busy = false;
    }
  }

  static Future<bool> _open(Uri uri) async {
    final parts = uri.scheme == 'amigos'
        ? [uri.host, ...uri.pathSegments]
        : uri.pathSegments;
    if (parts.length < 2) return false;
    final kind = parts[0];
    final value = parts[1];
    final nav = NotificationService.navigatorKey.currentState;
    debugPrint('deep link: $kind');
    switch (kind) {
      case 'g':
        await nav?.push(
          MaterialPageRoute(builder: (_) => JoinGroupScreen(code: value)),
        );
        return true;
      case 'c':
        await _withLoader(
          'Opening call…'.tr,
          Icons.call_rounded,
          () async => onCallLink?.call(value),
        );
        return true;
      // From the home-screen widgets.
      case 'chat':
        await nav?.pushNamed(AppRoutes.chat, arguments: {'otherUid': value});
        return true;
      case 'story':
        await nav?.push(
          MaterialPageRoute(builder: (_) => UserStoriesScreen(uid: value)),
        );
        return true;
      case 'u':
        await _withLoader(
          'Opening profile…'.tr,
          Icons.person_rounded,
          () async => onProfileLink?.call(value),
        );
        return true;
    }
    return false;
  }
}
