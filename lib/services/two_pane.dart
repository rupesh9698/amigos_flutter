import 'package:flutter/material.dart';

import '../config/app_routes.dart';
import '../screens/chat/chat_screen.dart';
import '../screens/group/group_chat_screen.dart';

/// Tablets, foldables and wide windows: the chat list on the left and the
/// open chat on the right, instead of a new page.
class TwoPane {
  TwoPane._();

  /// Wide enough for two panes (Material's "expanded" width).
  static const double minWidth = 840;

  /// The app's named pages (set in main), for pages opened inside the pane.
  static Map<String, WidgetBuilder> routes = const {};

  /// Set by the Chats tab while it is laid out in two panes.
  static bool active = false;

  /// The chat on the right (a chat or group route with its arguments).
  static final ValueNotifier<RouteSettings?> open = ValueNotifier(null);

  /// Opens a chat: in the right pane when two panes are shown, else as a
  /// page.
  static void openChat(BuildContext context, String route, Object? args) {
    if (active) {
      open.value = RouteSettings(name: route, arguments: args);
    } else {
      Navigator.pushNamed(context, route, arguments: args);
    }
  }
}

/// The right pane: the open chat, with its own page stack (profile, media…).
class ChatPane extends StatelessWidget {
  const ChatPane({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<RouteSettings?>(
      valueListenable: TwoPane.open,
      builder: (context, settings, _) {
        if (settings == null) {
          return ColoredBox(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: Center(
              child: Icon(
                Icons.forum_outlined,
                size: 96,
                color: Theme.of(context).disabledColor.withValues(alpha: 0.3),
              ),
            ),
          );
        }
        return Navigator(
          // A new chat starts a new stack.
          key: ValueKey(settings),
          onGenerateRoute: (s) {
            if (s.name == Navigator.defaultRouteName) {
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => settings.name == AppRoutes.groupChat
                    ? const GroupChatScreen()
                    : const ChatScreen(),
              );
            }
            // Profile, group info… opened from the chat stay in the pane.
            final page = TwoPane.routes[s.name];
            return page == null
                ? null
                : MaterialPageRoute(settings: s, builder: page);
          },
        );
      },
    );
  }
}
