import 'package:amigos/services/admin_events.dart';
import 'package:amigos/services/app_settings.dart';
import 'package:amigos/services/notification_art.dart';
import 'package:amigos/widgets/common/pull_down_rows.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> show(
    WidgetTester tester, {
    required int chats,
    bool always = false,
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: PullDownRows(
          always: always,
          rows: const [ListTile(title: Text('Archived'))],
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            itemCount: chats,
            itemBuilder: (_, i) => SizedBox(height: 72, child: Text('chat $i')),
          ),
        ),
      ),
    ),
  );

  for (final chats in [2, 40]) {
    testWidgets('$chats chats: archived shows when pulled down', (
      tester,
    ) async {
      await show(tester, chats: chats);
      expect(find.text('Archived'), findsNothing);

      // A nudge is not enough.
      await tester.drag(find.byType(ListView), const Offset(0, 30));
      await tester.pumpAndSettle();
      expect(find.text('Archived'), findsNothing);

      await tester.drag(find.byType(ListView), const Offset(0, 150));
      await tester.pumpAndSettle();
      expect(find.text('Archived'), findsOneWidget);

      // Scrolling on puts it away.
      await tester.drag(find.byType(ListView), const Offset(0, -150));
      await tester.pumpAndSettle();
      expect(find.text('Archived'), findsNothing);
    });
  }

  testWidgets('archived stays away in the middle of the list', (tester) async {
    await show(tester, chats: 40);
    await tester.drag(find.byType(ListView), const Offset(0, -800));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(find.text('Archived'), findsNothing);
  });

  testWidgets('archived is always there without other chats', (tester) async {
    await show(tester, chats: 0, always: true);
    expect(find.text('Archived'), findsOneWidget);
  });

  test('a notification without a photo: the first letter', () {
    expect(NotificationArt.letterOf('asha'), 'A');
    expect(NotificationArt.letterOf('  रवि'), isNotNull);
    expect(NotificationArt.letterOf('7 Wonders'), '7');
    // The app's icon instead.
    expect(NotificationArt.letterOf('+91 98765 43210'), isNull);
    expect(NotificationArt.letterOf('🎉 Party'), isNull);
    expect(NotificationArt.letterOf(''), isNull);
  });

  group('groups deleted from the list', () {
    test('stay deleted after a restore on a new phone', () {
      expect(AppSettings.mergeCleared({}, {'g': 500}, {}), {'g': 500});
    });
    test('that had something new since stay deleted up to then', () {
      expect(AppSettings.mergeCleared({}, {'g': 500}, {'g': 600}), {'g': 500});
      expect(AppSettings.mergeCleared({'g': 700}, {'g': 500}, {}), {'g': 700});
    });
    test('come back from a backup made before', () {
      expect(AppSettings.mergeCleared({'g': 500}, {}, {'g': 100}), isEmpty);
    });
  });

  group('becoming an admin', () {
    String? missed(bool? was, bool admin, {int known = 0, int told = 0}) =>
        AdminEvents.missed(
          was: was,
          known: known,
          member: true,
          admin: admin,
          told: told,
        );
    test('is noticed when the group does not say so', () {
      expect(missed(false, true), 'admin');
      expect(missed(true, false, known: 1, told: 1), 'unadmin');
    });
    test('is not said twice', () {
      expect(missed(false, true, told: 1), isNull);
      expect(missed(true, true), isNull);
    });
    test('is nothing new for a group just seen', () {
      expect(missed(null, true), isNull);
    });
  });
}
