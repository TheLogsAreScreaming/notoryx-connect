import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/remove_node_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    );

void main() {
  testWidgets('off without a radio, and says to connect', (tester) async {
    await tester.pumpWidget(_app(const RemoveNodeTile(name: 'Meshxor', onRemove: null)));
    expect(find.text('Connect to your radio to remove this node from it.'), findsOneWidget);
    await tester.tap(find.text('Remove from my radio'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('cancel removes nothing', (tester) async {
    var calls = 0;
    await tester.pumpWidget(_app(RemoveNodeTile(
      name: 'Meshxor',
      onRemove: () async {
        calls++;
        return null;
      },
    )));
    await tester.tap(find.text('Remove from my radio'));
    await tester.pumpAndSettle();
    expect(find.text('Remove Meshxor from your radio?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('confirm removes once and says so', (tester) async {
    var calls = 0;
    await tester.pumpWidget(_app(RemoveNodeTile(
      name: 'Meshxor',
      onRemove: () async {
        calls++;
        return null;
      },
    )));
    await tester.tap(find.text('Remove from my radio'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('node-remove-confirm')));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text("Removed from your radio. It comes back when it's heard again."), findsOneWidget);
  });

  testWidgets('a refusal is shown in plain words', (tester) async {
    await tester.pumpWidget(_app(RemoveNodeTile(
      name: 'Meshxor',
      onRemove: () async => 'the radio said no',
    )));
    await tester.tap(find.text('Remove from my radio'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('node-remove-confirm')));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't remove it: the radio said no"), findsOneWidget);
  });

  testWidgets('an error thrown while removing is shown, not lost', (tester) async {
    await tester.pumpWidget(_app(RemoveNodeTile(
      name: 'Meshxor',
      onRemove: () async => throw StateError('link dropped'),
    )));
    await tester.tap(find.text('Remove from my radio'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('node-remove-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining("Couldn't remove it: Bad state: link dropped"), findsOneWidget);
  });
}
