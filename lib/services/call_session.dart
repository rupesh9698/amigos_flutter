import 'dart:async';

import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../screens/call/active_call_screen.dart';
import 'call_service.dart' show CallPrep;
import 'notification_service.dart';
import 'pip_service.dart';

/// The call in progress, which carries on while the user is elsewhere in the
/// app.
///
/// The call screen is not a page: `CallHost` keeps it alive above all pages.
/// While it fills the screen an empty page ([_CallRoute]) sits on top of the
/// app's navigator, so Back and "open another page" work as usual: whatever
/// takes that page away, or covers it, minimizes the call.
class CallSession extends ChangeNotifier {
  CallSession._();
  static final CallSession instance = CallSession._();

  ActiveCallScreen? _screen;
  _CallRoute? _route;
  bool _inPip = false;

  /// The call's own navigator (its dialogs and sheets).
  GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  late final NavigatorObserver observer = _CallObserver(this);
  StreamSubscription<CallWindowEvent>? _windowSub;

  /// The call's screen (null: no call).
  ActiveCallScreen? get screen => _screen;
  bool get active => _screen != null;

  /// The call is drawn full screen (or fills the picture-in-picture window).
  bool get showing => active && (_route != null || _inPip);

  /// The call fills the whole phone screen.
  bool get fullScreen => active && _route != null && !_inPip;

  /// The user is using the app during the call.
  bool get minimized => active && !showing;

  /// Something shown about the call changed (mute, time, picture).
  void changed() => notifyListeners();

  NavigatorState? get _root => NotificationService.navigatorKey.currentState;

  /// Opens the call full screen. With [replace], the ringing or calling page
  /// that [context] is on goes away.
  Future<void> start(
    BuildContext context,
    ActiveCallScreen screen, {
    bool replace = false,
  }) async {
    final here = Navigator.maybeOf(context);
    final page = ModalRoute.of(context);
    final root = _root;
    if (root == null) return;
    if (active) {
      // A second call was answered: the first one is hung up.
      ActiveCallScreenState.activeInstance?.endForAnotherCall();
      _clear();
      notifyListeners();
      // Let its screen close before the new one opens.
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
      CallPrep.warmUp(screen.call.roomName);
    }
    _windowSub ??= PipService.windowEvents.listen(_onWindow);
    _screen = screen;
    navigatorKey = GlobalKey<NavigatorState>();
    _open(root);
    if (replace && here != null && here.mounted && page != null) {
      // Under the call now; its result completes as for a normal pop.
      if (page.isActive) here.removeRoute(page);
    }
  }

  void _open(NavigatorState root) {
    FocusManager.instance.primaryFocus?.unfocus();
    final route = _route = _CallRoute();
    unawaited(root.push(route));
    notifyListeners();
  }

  /// Full screen again.
  void expand() {
    final root = _root;
    if (!active || _route != null || root == null) return;
    _open(root);
  }

  /// Back to the app; the call goes on in the bar (and, for a video call, a
  /// small window).
  void minimize() {
    if (!active || _route == null) return;
    navigatorKey.currentState?.popUntil((r) => r.isFirst);
    _removeRoute();
    notifyListeners();
  }

  /// The Back button on the full-screen call.
  Future<void> back() async {
    if (!active) return;
    final calls = navigatorKey.currentState;
    if (calls != null && calls.canPop()) {
      await calls.maybePop();
      return;
    }
    // A call answered over the lock screen must not uncover the chats.
    if (await PipService.isPhoneLocked()) {
      await PipService.moveToBackground();
      return;
    }
    minimize();
  }

  /// The call is over.
  void end(ActiveCallScreen screen) {
    if (!identical(screen, _screen)) return;
    _clear();
    notifyListeners();
  }

  /// Signed out: no call without an account.
  void close() {
    if (!active) return;
    ActiveCallScreenState.activeInstance?.endForAnotherCall();
    _clear();
    notifyListeners();
    unawaited(PipService.dismissCallNotification());
  }

  void _clear() {
    _screen = null;
    _removeRoute();
  }

  void _removeRoute() {
    final route = _route;
    _route = null;
    if (route != null && route.isActive) {
      route.navigator?.removeRoute(route);
    }
  }

  /// The full-screen page was taken off by the app (a notification opened a
  /// chat, say).
  void _routeGone(Route<dynamic> route) {
    if (!identical(route, _route)) return;
    _route = null;
    if (!active) return;
    scheduleMicrotask(() {
      navigatorKey.currentState?.popUntil((r) => r.isFirst);
      notifyListeners();
    });
  }

  /// Another page opened over the full-screen call.
  void _routeCovered(Route<dynamic> route) {
    if (!identical(route, _route)) return;
    scheduleMicrotask(() {
      if (identical(route, _route)) minimize();
    });
  }

  // ── Picture-in-picture ────────────────────────────────────────────────────

  /// The two sides of "the app was opened while the call was in its small
  /// window" arrive separately, in either order.
  static const Duration _together = Duration(milliseconds: 1500);
  DateTime? _openedAt;
  DateTime? _leftPipAt;

  static bool _recent(DateTime? at) =>
      at != null && DateTime.now().difference(at) < _together;

  void _onWindow(CallWindowEvent event) {
    if (!active) {
      _inPip = false;
      return;
    }
    switch (event) {
      case CallWindowEvent.pipEntered:
        _inPip = true;
        _openedAt = _leftPipAt = null;
        notifyListeners();
      case CallWindowEvent.pipLeft:
        _inPip = false;
        _leftPipAt = DateTime.now();
        if (_recent(_openedAt)) {
          minimize();
        } else {
          // Its full-screen button.
          expand();
        }
        notifyListeners();
      case CallWindowEvent.appOpened:
        _openedAt = DateTime.now();
        // Opened from the launcher or a notification: the app, with the
        // call kept small on top of it.
        if (_inPip || _recent(_leftPipAt)) minimize();
      case CallWindowEvent.callOpened:
        _openedAt = null;
        expand();
    }
  }
}

/// Holds the place of the full-screen call on the app's navigator.
class _CallRoute extends PageRouteBuilder<void> {
  _CallRoute()
    : super(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(CallSession.instance.back());
          },
          child: const ColoredBox(color: AppColors.callBackgroundBottom),
        ),
      );
}

class _CallObserver extends NavigatorObserver {
  final CallSession session;
  _CallObserver(this.session);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) session._routeCovered(previousRoute);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      session._routeGone(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      session._routeGone(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) session._routeGone(oldRoute);
  }
}
