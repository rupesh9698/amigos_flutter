import 'package:amigos/services/account_deletion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('loader and text are in the middle of the dialog', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: DeletingAccountDialog()));
    final box = tester.getRect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Material),
      ),
    );
    final loader = tester.getRect(find.byType(CircularProgressIndicator));
    final text = tester.getRect(find.textContaining('Deleting'));
    expect(loader.center.dy, moreOrLessEquals(box.center.dy, epsilon: 1));
    expect(text.center.dy, moreOrLessEquals(box.center.dy, epsilon: 1));
    expect(
      loader.left - box.left,
      moreOrLessEquals(box.right - text.right, epsilon: 1),
    );
  });
}
