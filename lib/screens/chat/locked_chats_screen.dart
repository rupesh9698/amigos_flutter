import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../main/fragments/chat_fragment.dart';

/// Chats hidden behind fingerprint / face / PIN. Reached only after the user
/// has authenticated (see `openLockedChats`).
class LockedChatsScreen extends StatelessWidget {
  const LockedChatsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Locked chats'.tr)),
      body: ChatFragment(lockedOnly: true, onSelectionChanged: (_) {}),
    );
  }
}
