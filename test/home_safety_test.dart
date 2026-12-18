import 'package:bastion/home_page.dart';
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/services/bastion_demo_radio.dart';
import 'package:bastion/services/bastion_trip.dart';
import 'package:bastion/theme/notoryx_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Home's safety controls on the demo radio: hold to SOS, the status
/// buttons and "Are you OK?". Nothing here reaches a real radio.
void main() {
  const mara = 0xDE300003;
  const sam = 0xDE300005;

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

  Finder sosButton() => find.byKey(const ValueKey('home-sos-hold'));

  testWidgets('a short press does not send an SOS', (tester) async {
    final radio = await pumpHome(tester);
    await tester.ensureVisible(sosButton());
    final gesture = await tester.startGesture(tester.getCenter(sosButton()));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 1200));
    await gesture.up();
    await tester.pump(const Duration(seconds: 3));
    expect(radio.trip.sos.active, isFalse);
    expect(find.text('SOS active'), findsNothing);
  });

  testWidgets('holding for 2 seconds sends an SOS and shows the banner', (tester) async {
    final radio = await pumpHome(tester);
    await tester.ensureVisible(sosButton());
    final gesture = await tester.startGesture(tester.getCenter(sosButton()));
    // The press registers after a moment, then the 2 second fill runs.
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 2100));
    await gesture.up();
    await tester.pump();
    expect(radio.trip.sos.active, isTrue);
    expect(radio.trip.sos.sends, 1);
    expect(radio.messages.last.text, startsWith('[NOTORYX SOS] Need help'));
    expect(find.text('SOS active'), findsOneWidget);
    expect(find.textContaining('repeats until a contact replies'), findsOneWidget);

    // Stopping with a message to say you are safe.
    await tester.tap(find.text("I'm safe"));
    await tester.pump();
    expect(radio.trip.sos.active, isFalse);
    expect(radio.messages.last.text, startsWith('[NOTORYX SOS] All clear'));
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('screen readers confirm the SOS in a dialog instead of holding', (tester) async {
    final handle = tester.ensureSemantics();
    final radio = await pumpHome(tester);
    await tester.ensureVisible(sosButton());
    tester.semantics.tap(find.semantics.byLabel('Hold for SOS'));
    await tester.pumpAndSettle();
    expect(find.text('Send SOS?'), findsOneWidget);
    await tester.tap(find.text('Send SOS'));
    await tester.pump();
    expect(radio.trip.sos.active, isTrue);
    await radio.trip.stopSos();
    await tester.pump(const Duration(seconds: 2));
    handle.dispose();
  });

  testWidgets('a silent SOS shows nowhere on Home and leaves SOS usable', (tester) async {
    final radio = await pumpHome(tester);
    await radio.trip.startSilentSos();
    await tester.pump();
    expect(radio.trip.sos.active, isTrue);
    expect(find.text('SOS active'), findsNothing);
    expect(radio.messages.where((m) => m.text.contains('[NOTORYX SOS]')), isEmpty,
        reason: 'the duress SOS stays out of the chats');
    expect(tester.widget<GestureDetector>(sosButton()).onTapDown, isNotNull,
        reason: 'the SOS button still looks and works as usual');
    await radio.trip.stopSos();
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('Need help and Pick me up are status buttons', (tester) async {
    final radio = await pumpHome(tester);
    final help = find.byKey(const ValueKey('checkin-Need help'));
    expect(help, findsOneWidget);
    expect(find.byKey(const ValueKey('checkin-Pick me up')), findsOneWidget);
    await tester.ensureVisible(help);
    await tester.tap(help);
    await tester.pump();
    expect(radio.messages.last.text, startsWith('[NOTORYX Check-in] Need help'));
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('Are you OK asks the team and shows who answered', (tester) async {
    final radio = await pumpHome(tester, members: [mara, sam]);
    final ask = find.byKey(const ValueKey('ok-sweep-send'));
    await tester.ensureVisible(ask);
    await tester.tap(ask);
    await tester.pump();
    expect(find.textContaining('0 of 2 answered'), findsOneWidget);
    expect(find.text('No answer yet'), findsNWidgets(2));
    // The demo contacts answer with a check-in after a moment.
    await tester.pump(const Duration(seconds: 2));
    expect(find.textContaining('2 of 2 answered'), findsOneWidget);
    expect(find.text("I'm OK"), findsWidgets);
    expect(radio.trip.sweepAnswers.values, everyElement("I'm OK"));
  });

  testWidgets('an incoming Are you OK can be answered from Home', (tester) async {
    final radio = await pumpHome(tester);
    expect(find.byKey(const ValueKey('home-ok-request')), findsNothing);
    radio.receiveForTest(sam, okRequestText(DateTime.now().toUtc()));
    await tester.pump();
    expect(find.byKey(const ValueKey('home-ok-request')), findsOneWidget);
    expect(find.text('Sam asks: are you OK?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ok-request-ok')));
    await tester.pump();
    expect(find.byKey(const ValueKey('home-ok-request')), findsNothing);
    expect(radio.messages.last.to, sam);
    expect(checkInLabelOf(radio.messages.last.text), "I'm OK");
    await tester.pump(const Duration(seconds: 2));
  });
}
