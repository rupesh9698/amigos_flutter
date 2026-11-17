import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import '../chat/conversation_screen.dart';

/// Route entry for a group chat.
///
/// Arguments: the group id as a `String`, or a map
/// `{'groupId': ..., 'scrollToMessageId': ...}`.
class GroupChatScreen extends StatelessWidget {
  const GroupChatScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final args = ModalRoute.of(context)?.settings.arguments;
    String? groupId;
    String? scrollTo;
    var recordVoice = false;

    if (args is Map) {
      groupId = args['groupId'] as String?;
      scrollTo = args['scrollToMessageId'] as String?;
      recordVoice = args['recordVoice'] == true;
    } else if (args is String) {
      groupId = args;
    }

    if (groupId == null || groupId.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text('Group Chat'.tr)),
        body: Center(child: Text('Group not found.'.tr)),
      );
    }

    return ConversationScreen(
      key: ValueKey('group_$groupId'),
      groupId: groupId,
      scrollToMessageId: scrollTo,
      recordVoice: recordVoice,
    );
  }
}
