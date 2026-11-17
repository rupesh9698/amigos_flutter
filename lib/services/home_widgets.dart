import 'dart:async';
import 'dart:io';

import 'package:home_widget/home_widget.dart';

/// The Android home-screen widget: unread messages at a glance. Only counts
/// are shown (never names or message text), since the home screen is
/// visible to anyone holding the phone.
class HomeWidgets {
  HomeWidgets._();

  static const String _android = 'AmigosWidgetProvider';
  static Timer? _debounce;
  static (int, int)? _last;

  static void update({required int unread, required int chats}) {
    if (!Platform.isAndroid) return;
    if (_last == (unread, chats)) return;
    _last = (unread, chats);
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 2), () async {
      try {
        await HomeWidget.saveWidgetData<int>('unread', unread);
        await HomeWidget.saveWidgetData<int>('unread_chats', chats);
        await HomeWidget.updateWidget(androidName: _android);
      } catch (_) {}
    });
  }

  /// Signed out: nothing about the account stays on the home screen.
  static Future<void> clear() async {
    _last = null;
    if (!Platform.isAndroid) return;
    try {
      await HomeWidget.saveWidgetData<int>('unread', 0);
      await HomeWidget.saveWidgetData<int>('unread_chats', 0);
      await HomeWidget.updateWidget(androidName: _android);
    } catch (_) {}
  }
}
