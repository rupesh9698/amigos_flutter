import 'package:amigos/models/message_model.dart';
import 'package:amigos/services/chat_repository.dart';
import 'package:amigos/services/contacts_service.dart';
import 'package:amigos/services/username_service.dart';
import 'package:amigos/widgets/call/slide_to_answer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

MessageModel _msg({
  String id = 'm1',
  String sender = 'me',
  int clientTs = 1000,
  MessageStatus status = MessageStatus.sent,
  MessageType type = MessageType.text,
  String content = 'hello',
}) {
  return MessageModel(
    id: id,
    convId: 'a_b',
    senderId: sender,
    content: content,
    type: type,
    timestamp: DateTime.fromMillisecondsSinceEpoch(clientTs),
    clientTs: clientTs,
    status: status,
  );
}

void main() {
  group('message storage', () {
    test('row round-trip keeps every field', () {
      final original = MessageModel(
        id: 'x',
        convId: 'a_b',
        isGroup: true,
        senderId: 'a',
        content: 'hi',
        type: MessageType.video,
        imageUrl: 'https://v',
        thumbnailUrl: 'https://t',
        localPath: 'x.mp4',
        timestamp: DateTime.fromMillisecondsSinceEpoch(5000),
        clientTs: 4990,
        status: MessageStatus.sending,
        isStarred: true,
        replyToId: 'r',
        replyToContent: 'quoted',
        replyToSenderId: 'b',
        replyToType: MessageType.text,
      );
      final copy = MessageModel.fromRow(original.toRow());
      expect(copy.id, 'x');
      expect(copy.isGroup, isTrue);
      expect(copy.type, MessageType.video);
      expect(copy.imageUrl, 'https://v');
      expect(copy.thumbnailUrl, 'https://t');
      expect(copy.localPath, 'x.mp4');
      expect(copy.timestamp.millisecondsSinceEpoch, 5000);
      expect(copy.clientTs, 4990);
      expect(copy.status, MessageStatus.sending);
      expect(copy.isStarred, isTrue);
      expect(copy.replyToContent, 'quoted');
      expect(copy.replyToType, MessageType.text);
    });
  });

  group('receipt ticks', () {
    test('sending / failed are never upgraded by receipts', () {
      for (final s in [MessageStatus.sending, MessageStatus.failed]) {
        expect(
          ChatRepository.receiptFor(
            _msg(status: s),
            others: ['b'],
            delivered: {'b': 9999},
            read: {'b': 9999},
          ),
          s,
        );
      }
    });

    test('1:1 goes sent → delivered → read with the watermarks', () {
      final m = _msg(clientTs: 1000);
      expect(
        ChatRepository.receiptFor(
          m,
          others: ['b'],
          delivered: const {},
          read: const {},
        ),
        MessageStatus.sent,
      );
      expect(
        ChatRepository.receiptFor(
          m,
          others: ['b'],
          delivered: {'b': 1000},
          read: {'b': 999},
        ),
        MessageStatus.delivered,
      );
      expect(
        ChatRepository.receiptFor(
          m,
          others: ['b'],
          delivered: {'b': 1000},
          read: {'b': 1000},
        ),
        MessageStatus.read,
      );
    });

    test('a group message is only read once everyone has read it', () {
      final m = _msg(clientTs: 1000);
      expect(
        ChatRepository.receiptFor(
          m,
          others: ['b', 'c'],
          delivered: {'b': 2000, 'c': 2000},
          read: {'b': 2000},
        ),
        MessageStatus.delivered,
      );
      expect(
        ChatRepository.receiptFor(
          m,
          others: ['b', 'c'],
          delivered: {'b': 2000},
          read: {'b': 2000},
        ),
        MessageStatus.sent,
      );
      expect(
        ChatRepository.receiptFor(
          m,
          others: ['b', 'c'],
          delivered: const {},
          read: {'b': 2000, 'c': 1000},
        ),
        MessageStatus.read,
      );
    });
  });

  group('slide to answer', () {
    Future<(List<String>, Finder)> pump(WidgetTester tester) async {
      final events = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: Colors.black,
            body: Center(
              child: SizedBox(
                width: 340,
                child: SlideToAnswer(
                  onAnswer: () => events.add('answer'),
                  onDecline: () => events.add('decline'),
                ),
              ),
            ),
          ),
        ),
      );
      // Two handset icons exist: the "answer" hint and, drawn last, the knob.
      final knob = find.byIcon(Icons.call_rounded).last;
      return (events, knob);
    }

    testWidgets('dragging fully right answers', (tester) async {
      final (events, knob) = await pump(tester);
      await tester.drag(knob, const Offset(200, 0));
      await tester.pump(const Duration(milliseconds: 300));
      expect(events, ['answer']);
      await tester.pump(const Duration(seconds: 2)); // let the reset finish
    });

    testWidgets('dragging fully left declines', (tester) async {
      final (events, knob) = await pump(tester);
      await tester.drag(knob, const Offset(-200, 0));
      await tester.pump(const Duration(milliseconds: 300));
      expect(events, ['decline']);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('a short drag or a tap does nothing', (tester) async {
      final (events, knob) = await pump(tester);
      await tester.drag(knob, const Offset(40, 0));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(knob);
      await tester.pump(const Duration(seconds: 2));
      expect(events, isEmpty);
    });
  });

  group('usernames', () {
    test('validation', () {
      expect(UsernameService.validate('ab'), isNotNull);
      expect(UsernameService.validate('has space'), isNotNull);
      expect(UsernameService.validate('.dot'), isNotNull);
      expect(UsernameService.validate('a' * 21), isNotNull);
      expect(UsernameService.validate('Rupesh_18'), isNull);
      expect(UsernameService.normalize(' Rupesh_18 '), 'rupesh_18');
    });

    test('old display names become sensible suggestions', () {
      expect(UsernameService.suggest('Rupesh Bagde'), 'Rupesh_Bagde');
      expect(UsernameService.suggest('  a@b!c  '), 'abc');
    });
  });

  group('contact numbers', () {
    String? e164(String raw) => ContactsService.toE164(raw, '+91', 10);

    test('local, trunk-prefixed and international forms agree', () {
      const want = '+919876543210';
      expect(e164('98765 43210'), want);
      expect(e164('098765-43210'), want);
      expect(e164('+91 98765 43210'), want);
      expect(e164('0091 9876543210'), want);
      expect(e164('91 98765 43210'), want);
    });

    test('junk and short codes are ignored', () {
      expect(e164(''), isNull);
      expect(e164('12345'), isNull);
      expect(e164('abc'), isNull);
    });

    test('the same number always gives the same fingerprint', () {
      expect(
        UsernameService.phoneHash(e164('98765 43210')!),
        UsernameService.phoneHash('+919876543210'),
      );
      expect(
        UsernameService.phoneHash('+919876543210'),
        isNot(UsernameService.phoneHash('+919876543211')),
      );
    });
  });

  group('message extras', () {
    test('reactions, votes, edit flag and timer survive storage', () {
      final original = MessageModel(
        id: 'p1',
        convId: 'g',
        isGroup: true,
        senderId: 'a',
        content: 'Lunch?',
        type: MessageType.poll,
        timestamp: DateTime.fromMillisecondsSinceEpoch(10000),
        clientTs: 10000,
        extra: const {
          'q': 'Lunch?',
          'o': ['Pizza', 'Dosa'],
        },
        reactions: const {'b': '👍', 'c': '❤️'},
        votes: const {
          'b': [0],
          'c': [0, 1],
        },
        isEdited: true,
        expiresAt: 96400000,
      );
      final copy = MessageModel.fromRow(original.toRow());
      expect(copy.type, MessageType.poll);
      expect(copy.extra['o'], ['Pizza', 'Dosa']);
      expect(copy.reactions, {'b': '👍', 'c': '❤️'});
      expect(copy.votes['c'], [0, 1]);
      expect(copy.isEdited, isTrue);
      expect(copy.expiresAt, 96400000);
      expect(copy.preview, '📊 Lunch?');
    });

    test('the disappearing timer travels inside the encrypted payload', () {
      final sent = MessageModel(
        id: 'm',
        senderId: 'a',
        content: 'bye',
        type: MessageType.text,
        timestamp: DateTime.fromMillisecondsSinceEpoch(1000000),
        clientTs: 1000000,
        expiresAt: 1000000 + 86400 * 1000,
        extra: const {'k': 'v'},
      );
      final payload = sent.toPayload();
      expect(payload['ex'], 86400);

      // The receiver counts the same number of seconds from its own copy.
      final received = MessageModel.fromPayload(
        payload,
        'm',
        convId: 'a_b',
        isGroup: false,
        senderId: 'a',
        timestamp: DateTime.fromMillisecondsSinceEpoch(1000500),
        clientTs: 1000000,
      );
      expect(received.expiresAt, 1000500 + 86400 * 1000);
      expect(received.extra, {'k': 'v'});
      expect(received.content, 'bye');
    });

    test('an unknown message type from a newer app falls back to text', () {
      expect(MessageModel.parseType('hologram'), MessageType.text);
    });
  });
}
