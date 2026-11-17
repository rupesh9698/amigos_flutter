import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../main/fragments/chat_fragment.dart';

/// Chats and groups the user moved out of the main lists. They stay archived
/// until unarchived (long-press → Unarchive), like WhatsApp.
class ArchivedChatsScreen extends StatelessWidget {
  const ArchivedChatsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Archived'.tr)),
      body: ChatFragment(archivedOnly: true, onSelectionChanged: (_) {}),
    );
  }
}
