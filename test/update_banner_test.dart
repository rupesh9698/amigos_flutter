import 'package:amigos/config/whats_new.dart';
import 'package:amigos/l10n/translations.dart';
import 'package:amigos/services/update_service.dart';
import 'package:amigos/widgets/common/update_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() {
    UpdateService.stage.value = UpdateStage.none;
    UpdateService.version = '';
    UpdateService.whatsNew = const [];
  });

  Future<void> show(WidgetTester tester, UpdateStage stage) async {
    // A narrow phone.
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    UpdateService.stage.value = stage;
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Column(children: [UpdateBanner()])),
      ),
    );
    // Not pumpAndSettle: the progress bar never stops.
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('nothing without an update', (tester) async {
    await show(tester, UpdateStage.none);
    expect(tester.getSize(find.byType(UpdateBanner)).height, 0);
  });

  testWidgets('a download says it is not installed yet', (tester) async {
    await show(tester, UpdateStage.downloading);
    expect(find.textContaining("isn't installed yet"), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
  });

  testWidgets('a downloaded update offers the restart and stays', (
    tester,
  ) async {
    await show(tester, UpdateStage.ready);
    expect(find.text('Restart now'), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    await tester.pump(const Duration(minutes: 5));
    expect(find.text('Restart now'), findsOneWidget);
  });

  testWidgets('a failed download can be tried again or closed', (tester) async {
    await show(tester, UpdateStage.failed);
    expect(find.text('Try again'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(UpdateService.stage.value, UpdateStage.none);
  });

  testWidgets('after the update: the version and what is new', (tester) async {
    UpdateService.version = '9.9.9';
    UpdateService.whatsNew = const ['Something new'];
    await show(tester, UpdateStage.updated);
    expect(find.text('Amigos is updated to 9.9.9'), findsOneWidget);
    await tester.tap(find.text("What's new"));
    await tester.pumpAndSettle();
    expect(find.text('Something new'), findsOneWidget);
    expect(UpdateService.stage.value, UpdateStage.none);
  });

  test('what is new depends on the version people come from', () {
    final newest = kWhatsNew.first;
    expect(whatsNewSince(newest.after), containsAll(newest.lines));
    expect(whatsNewSince(newest.after + 1), isEmpty);
  });

  test('every what is new line is translated', () {
    for (final entry in kWhatsNew) {
      for (final line in entry.lines) {
        expect(kTranslations, contains(line));
      }
    }
  });
}
