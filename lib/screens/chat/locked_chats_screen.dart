import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../main/fragments/chat_fragment.dart';

/// Chats hidden behind fingerprint / face / PIN. Reached only after the user
/// has authenticated (see `openLockedChats`).
class LockedChatsScreen extends StatefulWidget {
  const LockedChatsScreen({super.key});

  /// True while the (already unlocked) list is open: a chat opened from it
  /// must not ask to unlock a second time.
  static bool get isOpen => _open > 0;
  static int _open = 0;

  @override
  State<LockedChatsScreen> createState() => _LockedChatsScreenState();
}

class _LockedChatsScreenState extends State<LockedChatsScreen> {
  @override
  void initState() {
    super.initState();
    LockedChatsScreen._open++;
  }

  @override
  void dispose() {
    LockedChatsScreen._open--;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Locked chats'.tr)),
      body: ChatFragment(lockedOnly: true, onSelectionChanged: (_) {}),
    );
  }
}
