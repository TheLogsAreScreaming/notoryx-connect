import 'package:bastion/home_page.dart';
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/services/bastion_demo_radio.dart';
import 'package:bastion/theme/notoryx_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// SOS without a touch screen: a keyboard reaches it with Tab and opens the
/// same confirm dialog screen readers get, and what changes is spoken.
/// The demo radio sends nothing to a real radio.
void main() {
  const mara = 0xDE300003;

  setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

  Future<BastionDemoRadio> pumpHome(WidgetTester tester, {List<int> members = const [mara]}) async {
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final radio = BastionDemoRadio(replyDelay: const Duration(seconds: 1));
    addTearDown(radio.dispose);
    await radio.trip.updatePlan(radio.trip.plan.copyWith(members: members));
    await tester.pumpWidget(MaterialApp(
      theme: NotoryxTheme.build(Brightness.dark),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: HomePage(radio: radio, onConnect: () {})),
    ));
    await tester.pump();
    return radio;
  }

  bool sosHasFocus(WidgetTester tester) =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<FocusableActionDetector>()
          ?.key ==
      const ValueKey('home-sos-focus');

  /// Presses Tab until SOS has focus; fails if it never does.
  Future<int> tabToSos(WidgetTester tester) async {
    for (var i = 1; i <= 80; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      if (sosHasFocus(tester)) return i;
    }
    fail('Tab never reached the SOS button');
  }

  testWidgets('Tab reaches SOS; Enter opens the confirm dialog with Cancel focused', (tester) async {
    final radio = await pumpHome(tester);
    await tabToSos(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Send SOS?'), findsOneWidget);
    expect(radio.trip.sos.active, isFalse, reason: 'Enter only opens the dialog');

    // A second Enter lands on Cancel, so nothing is sent by accident.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Send SOS?'), findsNothing);
    expect(radio.trip.sos.active, isFalse);
  });

  testWidgets('Esc closes the confirm dialog without sending', (tester) async {
    final radio = await pumpHome(tester);
    await tabToSos(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(find.text('Send SOS?'), findsOneWidget, reason: 'Space works like Enter');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Send SOS?'), findsNothing);
    expect(radio.trip.sos.active, isFalse);
  });

  testWidgets('Tab to Send, then Enter, starts the SOS', (tester) async {
    final radio = await pumpHome(tester);
    await tabToSos(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final send = find.byKey(const ValueKey('home-sos-confirm-send'));
    expect(Focus.of(tester.element(find.descendant(of: send, matching: find.byType(Text)))).hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(radio.trip.sos.active, isTrue);
    expect(radio.messages.last.text, startsWith('[NOTORYX SOS] Need help'));
    await radio.trip.stopSos();
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('a blocked SOS says why on the button and keys do nothing', (tester) async {
    final handle = tester.ensureSemantics();
    final radio = await pumpHome(tester, members: const []);
    final reason = radio.trip.sosBlocked!;
    final node = tester.getSemantics(find.byKey(const ValueKey('home-sos-hold')));
    expect(node, isSemantics(label: 'Hold for SOS', value: reason, isButton: true, hasEnabledState: true,
        isEnabled: false));
    expect(node.hint, isEmpty);

    for (var i = 0; i < 80; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(sosHasFocus(tester), isFalse, reason: 'a disabled SOS is skipped by Tab');
    }
    expect(find.text('Send SOS?'), findsNothing);
    handle.dispose();
  });

  testWidgets('the SOS button tells screen readers it asks to confirm', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpHome(tester);
    expect(tester.getSemantics(find.byKey(const ValueKey('home-sos-hold'))),
        isSemantics(label: 'Hold for SOS', hint: 'Asks you to confirm before sending', isButton: true,
            hasEnabledState: true, isEnabled: true, hasTapAction: true, isFocusable: true));
    handle.dispose();
  });

  testWidgets('if the SOS fails to start, the reason is spoken', (tester) async {
    final handle = tester.ensureSemantics();
    final radio = await pumpHome(tester);
    await tabToSos(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    // The trip loses its contacts while the dialog is open.
    await radio.trip.updatePlan(radio.trip.plan.copyWith(members: const []));
    await tester.tap(find.byKey(const ValueKey('home-sos-confirm-send')));
    await tester.pumpAndSettle();
    expect(radio.trip.sos.active, isFalse);
    final error = find.byKey(const ValueKey('home-sos-error'));
    expect(error, findsOneWidget);
    expect(tester.getSemantics(error),
        isSemantics(isLiveRegion: true, label: tester.widget<Text>(error).data));
    handle.dispose();
  });

  testWidgets('while an SOS is active only its status line is a live region', (tester) async {
    final handle = tester.ensureSemantics();
    final radio = await pumpHome(tester);
    await radio.trip.startSos();
    await tester.pump();

    final detail = tester.getSemantics(find.byKey(const ValueKey('home-sos-detail')));
    expect(detail, isSemantics(isLiveRegion: true));
    expect(tester.getSemantics(find.text('SOS active')), isSemantics(isHeader: true, label: 'SOS active'));

    // The buttons are not inside any live region, so they aren't re-read.
    for (final label in ["I'm safe", 'Stop without message']) {
      SemanticsNode? n = tester.getSemantics(find.text(label));
      while (n != null) {
        expect(n.getSemanticsData().flagsCollection.isLiveRegion, isFalse, reason: '"$label" sits in a live region');
        n = n.parent;
      }
    }
    await radio.trip.stopSos();
    await tester.pump(const Duration(seconds: 2));
    handle.dispose();
  });
}
