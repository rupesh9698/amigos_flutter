import '../../models/message_model.dart';
import 'package:amigos/l10n/l10n.dart';
import 'package:flutter/material.dart';

import 'conversation_screen.dart';

/// Route entry for a 1:1 chat.
///
/// Arguments: the other user's uid as a `String`, or a map
/// `{'otherUid': ..., 'scrollToMessageId': ...}`.
class ChatScreen extends StatelessWidget {
  const ChatScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final args = ModalRoute.of(context)?.settings.arguments;
    String? otherUid;
    String? scrollTo;
    MessageModel? replyTo;
    String? startCall;
    var recordVoice = false;

    if (args is Map) {
      otherUid = args['otherUid'] as String?;
      scrollTo = args['scrollToMessageId'] as String?;
      final quote = args['replyTo'];
      if (quote is MessageModel) replyTo = quote;
      startCall = args['startCall'] as String?;
      recordVoice = args['recordVoice'] == true;
    } else if (args is String) {
      otherUid = args;
    }

    if (otherUid == null || otherUid.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text('Chat'.tr)),
        body: Center(child: Text('User not found.'.tr)),
      );
    }

    return ConversationScreen(
      key: ValueKey('chat_$otherUid'),
      peerUid: otherUid,
      scrollToMessageId: scrollTo,
      privateReplyTo: replyTo,
      startCall: startCall,
      recordVoice: recordVoice,
    );
  }
}
