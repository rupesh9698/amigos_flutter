import 'package:amigos/models/group_model.dart';
import 'package:amigos/models/user_model.dart';
import 'package:amigos/services/call_log.dart';
import 'package:amigos/services/contact_names.dart';
import 'package:amigos/services/contacts_service.dart';
import 'package:amigos/services/username_service.dart';
import 'package:amigos/widgets/chat/call_bubble.dart';
import 'package:amigos/widgets/chat/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('contact names', () {
    final book = ContactsService.fingerprintBook((
      [('Home Dada', '098608 60145'), ('Other', '+91 98608 60145')],
      '+91',
      10,
    ));
    final hash = UsernameService.phoneHash('+919860860145');

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      ContactNames.useForTest('me');
    });
    tearDown(() => ContactNames.useForTest(''));

    UserModel profile(String uid) =>
        UserModel.fromMap({'name': 'Dada123', 'phoneHash': hash}, uid);

    test('the same number however it was saved, the first name wins', () {
      expect(book, {hash: 'Home Dada'});
    });

    testWidgets('a contact goes by their name in the contacts', (t) async {
      final before = profile('a');
      expect(before.name, 'Dada123');
      ContactNames.useBook(book);
      // Also where the profile was read before the contacts were.
      expect(before.name, 'Home Dada');
      expect(profile('b').name, 'Home Dada');
      // What is saved on the server stays theirs.
      expect(before.toMap()['name'], 'Dada123');
      expect(before.copyWith(online: true).profileName, 'Dada123');
      expect(before.matches('dada123'), isTrue);
      expect(before.matches('home'), isTrue);
      await t.pump(const Duration(seconds: 1));
    });

    testWidgets('not me, and not once the contact is gone', (t) async {
      ContactNames.useBook(book);
      final other = profile('a');
      expect(profile('me').name, 'Dada123');
      ContactNames.useBook(const {});
      expect(other.name, 'Dada123');
      ContactNames.useBook(book);
      expect(other.name, 'Home Dada');
      ContactNames.useBook(null);
      expect(other.name, 'Dada123');
      await t.pump(const Duration(seconds: 1));
    });

    testWidgets('one change for many people', (t) async {
      for (var i = 0; i < 20; i++) {
        profile('u$i');
      }
      var changes = 0;
      void count() => changes++;
      ContactNames.revision.addListener(count);
      ContactNames.useBook(book);
      ContactNames.useBook(book);
      await t.pump(const Duration(seconds: 1));
      ContactNames.revision.removeListener(count);
      expect(changes, 1);
    });
  });

  test('a new admin is told, the others are not', () {
    final group = GroupModel.fromMap({
      'members': ['a', 'b'],
      'events': [
        {'t': 'left', 'u': 'c', 'by': '', 'at': 2},
      ],
      'adminEvents': [
        {'t': 'admin', 'u': 'a', 'by': 'b', 'at': 1},
      ],
    }, 'g');
    expect(group.eventsFor('a').map((e) => e.type), ['admin', 'left']);
    expect(group.eventsFor('b').map((e) => e.type), ['left']);
  });

  test('phone numbers in a message', () {
    final number = RegExp(MessageBubble.phonePattern);
    String? found(String s) => number.firstMatch(s)?.group(0);
    for (final s in [
      '9860860145',
      '98608 60145',
      '986-086-0145',
      '09860860145',
      '+91 98608 60145',
      '919860860145',
      '+1 (415) 555-0132',
    ]) {
      expect(found('call $s now'), s);
      expect(found(s), s);
    }
    expect(found('Call me on 9860860145.'), '9860860145');
    for (final s in [
      '123456',
      '1234567890123456',
      '9860860145@ybl',
      '2026-12-10 10:30',
      'Rs 9860860145.50',
      '2025-2026',
      'abc9860860145',
    ]) {
      expect(found(s), isNull, reason: s);
    }
  });

  group('call bubble', () {
    test('how long it took', () {
      expect(CallBubble.durationLabel(0), '');
      expect(CallBubble.durationLabel(45), '45 sec');
      expect(CallBubble.durationLabel(60), '1 min');
      expect(CallBubble.durationLabel(3600), '1 hr');
      expect(CallBubble.durationLabel(3900), '1 hr 5 min');
    });

    Future<void> show(
      WidgetTester tester, {
      required bool outgoing,
      required String status,
      int seconds = 0,
    }) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CallBubble(
              call: CallLogEntry(
                id: 'c',
                peer: 'a',
                groupId: null,
                isGroup: false,
                isVideo: true,
                outgoing: outgoing,
                status: status,
                time: DateTime(2026, 12, 10, 13, 12),
                durationSeconds: seconds,
              ),
              onTap: () {},
            ),
          ),
        ),
      );
    }

    testWidgets('a call made, on the right', (tester) async {
      await show(tester, outgoing: true, status: 'answered', seconds: 72);
      expect(find.text('Video call'), findsOneWidget);
      expect(find.text('1 min'), findsOneWidget);
      expect(find.text('1:12 PM'), findsOneWidget);
      expect(tester.getRect(find.byType(InkWell)).right, 310);
    });

    testWidgets('a missed call, on the left', (tester) async {
      await show(tester, outgoing: false, status: 'missed');
      expect(find.text('Missed video call'), findsOneWidget);
      expect(find.text('Tap to call back'), findsOneWidget);
      expect(tester.getRect(find.byType(InkWell)).left, 10);
    });
  });
}
