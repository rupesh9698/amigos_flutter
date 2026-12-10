import 'package:amigos/l10n/translations.dart';
import 'package:amigos/services/call_messages.dart';
import 'package:amigos/widgets/call/call_message_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _slide = Duration(milliseconds: 400);

CallMessage _message({
  String convId = 'a_b',
  String title = 'Asha',
  String sender = '',
  String text = 'Are you there?',
}) => CallMessage(
  id: '$convId-$text',
  convId: convId,
  isGroup: sender.isNotEmpty,
  title: title,
  sender: sender,
  text: text,
);

void main() {
  Future<void> show(
    WidgetTester tester, {
    bool hideText = false,
    bool hidden = false,
  }) async {
    // A narrow phone.
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: CallMessageBanner(hideText: hideText, hidden: hidden),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> arrive(WidgetTester tester, CallMessage m) async {
    CallMessages.add(m);
    await tester.pump();
    await tester.pump(_slide);
    await tester.pump();
  }

  Future<void> wait(WidgetTester tester, Duration time) async {
    await tester.pump(time);
    await tester.pump(_slide);
    await tester.pump();
  }

  testWidgets('a message shows for a few seconds', (tester) async {
    await show(tester);
    expect(find.text('Reply'), findsNothing);
    await arrive(tester, _message());
    expect(find.text('Asha'), findsOneWidget);
    expect(find.text('Are you there?'), findsOneWidget);
    await wait(tester, CallMessageBanner.stays);
    expect(find.text('Asha'), findsNothing);
  });

  testWidgets('in a group it says who wrote', (tester) async {
    await show(tester);
    await arrive(tester, _message(title: 'Trip', sender: 'Ravi', text: 'Hi'));
    expect(find.text('Trip'), findsOneWidget);
    expect(find.text('Ravi: Hi'), findsOneWidget);
    await wait(tester, CallMessageBanner.stays);
  });

  testWidgets('sharing the screen: who, not what', (tester) async {
    await show(tester, hideText: true);
    await arrive(tester, _message(text: 'secret'));
    expect(find.text('Asha'), findsOneWidget);
    expect(find.text('New message'), findsOneWidget);
    expect(find.text('secret'), findsNothing);
    await wait(tester, CallMessageBanner.stays);
  });

  testWidgets('nothing in picture-in-picture', (tester) async {
    await show(tester, hidden: true);
    await arrive(tester, _message());
    expect(find.text('Asha'), findsNothing);
    await wait(tester, CallMessageBanner.stays);
  });

  testWidgets('swiped up, it goes', (tester) async {
    await show(tester);
    await arrive(tester, _message());
    await tester.fling(find.text('Asha'), const Offset(0, -200), 1500);
    await tester.pumpAndSettle();
    expect(find.text('Asha'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('it stays while a reply is written', (tester) async {
    await show(tester);
    await arrive(tester, _message());
    await tester.tap(find.text('Reply'));
    await tester.pump();
    expect(find.byType(TextField), findsOneWidget);
    await wait(tester, const Duration(minutes: 2));
    expect(find.text('Asha'), findsOneWidget);

    // Another chat waits its turn; the same chat only changes the words.
    await arrive(tester, _message(convId: 'a_c', title: 'Vikram', text: 'Yo'));
    expect(find.text('Vikram'), findsNothing);
    await tester.enterText(find.byType(TextField), 'In a call');
    await arrive(tester, _message(text: 'Hello?'));
    expect(find.text('Hello?'), findsOneWidget);
    expect(find.text('In a call'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump();
    await tester.pump(_slide);
    await tester.pump();
    expect(find.text('Vikram'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await wait(tester, CallMessageBanner.stays);
    expect(find.text('Vikram'), findsNothing);
  });

  testWidgets('the chat button counts unread messages', (tester) async {
    var opened = 0;
    Future<void> button(int unread) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CallChatButton(unread: unread, onTap: () => opened++),
        ),
      ),
    );
    await button(0);
    expect(find.text('0'), findsNothing);
    await button(3);
    expect(find.text('3'), findsOneWidget);
    await button(120);
    expect(find.text('99+'), findsOneWidget);
    await tester.tap(find.byType(CallChatButton));
    expect(opened, 1);
  });

  test('the words are translated', () {
    for (final s in [
      'New message',
      'Not sent. Try again.',
      'Not sent yet. It goes out when you are online.',
    ]) {
      expect(kTranslations[s], isNotNull, reason: s);
    }
  });
}
