import 'package:amigos/models/message_model.dart';
import 'package:amigos/widgets/chat/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The text bubble measures its widest part so quote cards can stretch to
/// it: make sure that works with a story quote, a reply and a link.
void main() {
  Future<void> pump(WidgetTester tester, MessageModel m) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Align(
              alignment: Alignment.centerRight,
              child: MessageBubble(
                message: m,
                isSent: true,
                bubbleContext: context,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('story quote stretches to the bubble, no layout errors', (
    tester,
  ) async {
    await pump(
      tester,
      MessageModel(
        id: 'a',
        senderId: 'me',
        content: 'Yess, and here is a link https://example.com too',
        type: MessageType.text,
        timestamp: DateTime(2026, 11, 16, 5, 32),
        extra: const {
          'story': {'id': 's', 'u': '', 'v': false, 't': 'Test 1', 'bg': 0},
        },
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(StoryQuote), findsOneWidget);
    // The story card is as wide as the text area of the bubble.
    final card = tester.getSize(find.byType(StoryQuote));
    final text = tester.getSize(
      find
          .ancestor(
            of: find.textContaining('Yess', findRichText: true),
            matching: find.byType(Stack),
          )
          .first,
    );
    expect(card.width, closeTo(text.width, 1));
  });

  testWidgets('reply quote and short text lay out', (tester) async {
    await pump(
      tester,
      MessageModel(
        id: 'b',
        senderId: 'me',
        content: 'Ok',
        type: MessageType.text,
        timestamp: DateTime(2026, 11, 16, 5, 33),
        replyToId: 'x',
        replyToContent: 'A longer message that was replied to',
        replyToSenderId: 'other',
        replyToType: MessageType.text,
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Ok', findRichText: true), findsWidgets);
    // A short reply is as wide as its quote, not stretched to the screen.
    final bubble = tester.getSize(find.byType(IntrinsicWidth));
    expect(bubble.width, lessThan(800 * 0.78));
  });
}
