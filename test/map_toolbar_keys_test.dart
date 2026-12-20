// Map as a list from the keyboard (#231): it's the first map control Tab
// reaches, and L opens it.
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/map_page.dart';
import 'package:bastion/services/bastion_demo_radio.dart';
import 'package:bastion/services/bastion_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  late BastionDemoRadio radio;

  Future<void> pumpMap(WidgetTester tester, {Widget? above}) async {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    await BastionPreferences.instance.update(favorites: false);
    radio = BastionDemoRadio();
    addTearDown(radio.dispose);
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: Column(children: [
        ?above,
        Expanded(child: MapPage(radio: radio)),
      ])),
    ));
    await tester.pump();
  }

  bool listButtonHasFocus(WidgetTester tester) {
    final ctx = FocusManager.instance.primaryFocus?.context;
    return ctx != null &&
        (ctx.widget.key == const ValueKey('map-as-list') ||
            ctx.findAncestorWidgetOfExactType<IconButton>()?.key == const ValueKey('map-as-list'));
  }

  testWidgets('Map as a list is the first control Tab reaches on the map', (tester) async {
    await pumpMap(tester);
    var tabs = 0;
    while (!listButtonHasFocus(tester) && tabs < 30) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      tabs++;
    }
    expect(listButtonHasFocus(tester), isTrue, reason: 'Tab never reached Map as a list');
    expect(tabs, lessThanOrEqualTo(2), reason: 'took $tabs Tabs');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Map as a list'), findsOneWidget);
  });

  testWidgets('its tooltip names the L shortcut', (tester) async {
    await pumpMap(tester);
    expect(tester.widget<IconButton>(find.byKey(const ValueKey('map-as-list'))).tooltip, 'Map as a list (L)');
  });

  testWidgets('L opens Map as a list once focus is on the map screen', (tester) async {
    await pumpMap(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.pumpAndSettle();
    expect(find.text('Map as a list'), findsOneWidget);
  });
}
