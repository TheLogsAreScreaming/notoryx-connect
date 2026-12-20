// Everything placed on the map is in Map as a list too (#231), opened from
// the map's own button with the demo radio.
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/map_page.dart';
import 'package:bastion/services/bastion_demo_radio.dart';
import 'package:bastion/services/bastion_preferences.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  Widget app(MeshtasticRadioCoordinator radio) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: MapPage(radio: radio)));

  testWidgets('every placed node and waypoint on the map is a row in Map as a list', (tester) async {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    await BastionPreferences.instance.update(favorites: false);
    final radio = BastionDemoRadio();
    addTearDown(radio.dispose);
    await tester.binding.setSurfaceSize(const Size(1000, 4000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(app(radio));
    await tester.pump();

    final placed = [for (final n in radio.nodes) if (n.hasPosition && n.num != radio.localNodeNum) n];
    expect(placed, isNotEmpty, reason: 'the demo radio places nodes');

    await tester.tap(find.byKey(const ValueKey('map-as-list')));
    await tester.pumpAndSettle();
    expect(find.text('Map as a list'), findsOneWidget);
    for (final n in placed) {
      expect(find.byKey(ValueKey('map-list-row-node:${n.num}')), findsOneWidget, reason: n.displayName);
    }
    for (final w in radio.waypoints) {
      expect(find.byKey(ValueKey('map-list-row-waypoint:${w.id}')), findsOneWidget, reason: w.name);
    }
  });
}
