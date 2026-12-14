import 'dart:async';
import 'package:bastion/radio_settings_page.dart';
import 'package:bastion/generated/meshtastic/admin.pb.dart';
import 'package:bastion/generated/meshtastic/config.pb.dart';
import 'package:bastion/generated/meshtastic/mesh.pb.dart' show Routing_Error, User;
import 'package:bastion/generated/meshtastic/module_config.pb.dart';
import 'package:bastion/services/meshtastic_admin_session.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class UnavailableRadio extends MeshtasticRadioCoordinator {
  @override bool get canAdminister => true;
  @override Future<ModuleConfig> readModuleConfig(AdminMessage_ModuleConfigType type) async =>
      throw MeshtasticSettingsUnavailable(type.name);
}

class SaveVerificationRadio extends MeshtasticRadioCoordinator {
  SaveVerificationRadio({required this.apply});
  final bool apply;
  int reads = 0, writes = 0;
  Completer<void>? reconnect;
  User owner = User(longName: 'Trail', shortName: 'TR');
  @override bool get canAdminister => true;
  @override int? get localNodeNum => 42;
  @override Future<User> readOwner() async { reads++; return owner.deepCopy(); }
  @override Future<void> writeOwner(User value) async { writes++; if (apply) owner = value.deepCopy(); }
  @override Future<void> waitForSettingsRadio(int node) async { await reconnect?.future; }
}

class RefusingRadio extends SaveVerificationRadio {
  RefusingRadio() : super(apply: false);
  @override Future<void> writeOwner(User value) async {
    writes++;
    throw MeshtasticAdminException('Radio rejected the request: NOT_AUTHORIZED.',
        routingError: Routing_Error.NOT_AUTHORIZED);
  }
}

class LoraRadio extends MeshtasticRadioCoordinator {
  LoraRadio(this.firmware);
  final String firmware;
  @override bool get canAdminister => true;
  @override int? get localNodeNum => 42;
  @override String? get firmwareVersion => firmware;
  @override Future<Config> readConfig(AdminMessage_ConfigType type) async => Config(
      lora: Config_LoRaConfig(
          region: Config_LoRaConfig_RegionCode.US, usePreset: false, bandwidth: 250, spreadFactor: 11, codingRate: 5, hopLimit: 3));
}

void main() {
  for (final (firmware, lna) in [('2.8.3', true), ('2.6.11', false)]) {
    testWidgets('the LoRa form takes units, help, bounds and gates from the registry on $firmware', (tester) async {
      final radio = LoraRadio(firmware); addTearDown(radio.dispose);
      await tester.pumpWidget(MaterialApp(localizationsDelegates: AppLocalizations.localizationsDelegates, supportedLocales: AppLocalizations.supportedLocales, home: RadioSettingsPage(radio: radio)));
      await tester.tap(find.text('LoRa')); await tester.pumpAndSettle();
      final bandwidth = tester.widget<TextField>(find.widgetWithText(TextField, '250'));
      expect(bandwidth.decoration!.suffixText, 'kHz');
      final spread = find.widgetWithText(TextField, '11');
      expect(tester.widget<TextField>(spread).decoration!.helperText, contains('chirps'));
      await tester.enterText(spread, '13'); await tester.pump();
      expect(find.text('≤ 12'), findsOneWidget);
      // fem_lna_mode is new in firmware 2.7.20.
      expect(find.byKey(const ValueKey('lora-lna'), skipOffstage: false), lna ? findsOneWidget : findsNothing);
      expect(tester.widget<Slider>(find.byKey(const ValueKey('lora-hop-limit'), skipOffstage: false)).max, 7);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a write the radio refused says "not saved" and allows another try', (tester) async {
    final radio = RefusingRadio(); addTearDown(radio.dispose);
    await tester.pumpWidget(MaterialApp(localizationsDelegates: AppLocalizations.localizationsDelegates, supportedLocales: AppLocalizations.supportedLocales, home: RadioSettingsPage(radio: radio)));
    await tester.tap(find.text('Owner')); await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Trail Updated'); await tester.pump();
    await tester.tap(find.text('SAVE')); await tester.pumpAndSettle();
    await tester.tap(find.text('Save')); await tester.pumpAndSettle();
    expect(radio.writes, 1);
    expect(find.textContaining('Not saved.'), findsOneWidget);
    expect(find.textContaining('may have applied'), findsNothing);
    expect(find.textContaining('NOT_AUTHORIZED'), findsNothing);
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'SAVE')).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('draft text remains correct while reconnect verification is pending', (tester) async {
    final radio = SaveVerificationRadio(apply: true)..reconnect = Completer<void>();
    addTearDown(radio.dispose);
    await tester.pumpWidget(MaterialApp(localizationsDelegates: AppLocalizations.localizationsDelegates, supportedLocales: AppLocalizations.supportedLocales, home: RadioSettingsPage(radio: radio)));
    await tester.tap(find.text('Owner')); await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Trail Updated'); await tester.pump();
    await tester.tap(find.text('SAVE')); await tester.pumpAndSettle();
    await tester.tap(find.text('Save')); await tester.pump(); await tester.pump(const Duration(milliseconds: 100));
    expect(radio.writes, 1); expect(radio.reads, 1);
    final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields[0].controller!.text, 'Trail Updated'); expect(fields[1].controller!.text, 'TR');
    expect(find.textContaining('Waiting for reconnect'), findsOneWidget);
    radio.reconnect!.complete(); await tester.pumpAndSettle();
    expect(radio.reads, 2); expect(find.text('Owner saved and verified from radio.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final applied in [true, false]) {
    testWidgets('owner save closes only after matching fresh read: $applied', (tester) async {
      final radio = SaveVerificationRadio(apply: applied); addTearDown(radio.dispose);
      await tester.pumpWidget(MaterialApp(localizationsDelegates: AppLocalizations.localizationsDelegates, supportedLocales: AppLocalizations.supportedLocales, home: RadioSettingsPage(radio: radio)));
      await tester.tap(find.text('Owner')); await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Trail Updated'); await tester.pump();
      await tester.tap(find.text('SAVE')); await tester.pumpAndSettle();
      await tester.tap(find.text('Save')); await tester.pumpAndSettle();
      expect(radio.writes, 1); expect(radio.reads, 2);
      if (applied) {
        expect(find.text('Owner saved and verified from radio.'), findsOneWidget);
        expect(find.text('Radio settings'), findsOneWidget);
      } else {
        expect(find.textContaining('Save not verified:'), findsOneWidget);
        expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'SAVE')).onPressed, isNull);
        await tester.tap(find.text('Reload from radio')); await tester.pumpAndSettle();
        expect(radio.writes, 1); expect(radio.reads, 3);
        expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, 'Trail');
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('unavailable settings stay read-only and clear of system navigation', (tester) async {
    final radio = UnavailableRadio();
    addTearDown(radio.dispose);
    await tester.pumpWidget(MaterialApp(localizationsDelegates: AppLocalizations.localizationsDelegates, supportedLocales: AppLocalizations.supportedLocales, builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(padding: const EdgeInsets.only(bottom: 48)),
      child: child!), home: RadioSettingsPage(radio: radio)));
    await tester.ensureVisible(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    final list = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.text('Mesh Beacon'), 500, scrollable: list);
    await tester.ensureVisible(find.text('Mesh Beacon'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mesh Beacon'));
    await tester.pumpAndSettle();
    expect(find.text('Mesh Beacon settings are unavailable through this radio’s firmware API.'), findsOneWidget);
    expect(find.textContaining('Bad state'), findsNothing);
    final save = tester.widget<TextButton>(find.widgetWithText(TextButton, 'SAVE'));
    expect(save.onPressed, isNull);
    expect(tester.getBottomRight(find.byType(ListView)).dy,
        lessThanOrEqualTo(tester.view.physicalSize.height / tester.view.devicePixelRatio - 48));
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('abbreviated module names have readable titles', (tester) async {
    final radio = UnavailableRadio();
    addTearDown(radio.dispose);
    await tester.pumpWidget(MaterialApp(localizationsDelegates: AppLocalizations.localizationsDelegates, supportedLocales: AppLocalizations.supportedLocales, home: RadioSettingsPage(radio: radio)));
    // Device UI is a settings section under Advanced; the rest are modules.
    await tester.scrollUntilVisible(find.text('Advanced'), 150, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Device UI'), 150, scrollable: find.byType(Scrollable).first);
    expect(find.text('Device UI'), findsOneWidget);
    tester.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
    await tester.pump();
    await tester.scrollUntilVisible(find.text('Modules'), 150, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    for (final title in ['MQTT', 'External notifications',
        'Canned messages', 'Remote hardware', 'TAK', 'Mesh Beacon']) {
      tester.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
      await tester.pump();
      await tester.scrollUntilVisible(find.text(title), 150, scrollable: find.byType(Scrollable).first);
      expect(find.text(title), findsOneWidget);
    }
  });

  testWidgets('radio settings are locked until a radio is ready', (tester) async {
    final radio = MeshtasticRadioCoordinator();
    addTearDown(radio.dispose);
    await tester.pumpWidget(MaterialApp(localizationsDelegates: AppLocalizations.localizationsDelegates, supportedLocales: AppLocalizations.supportedLocales, home: RadioSettingsPage(radio: radio)));

    expect(find.text('Radio not ready'), findsOneWidget);
    for (final title in ['Owner', 'LoRa', 'Channels', 'Device', 'Position']) {
      final tile = tester.widget<ListTile>(find.widgetWithText(ListTile, title));
      expect(tile.enabled, isFalse, reason: title);
    }

    await tester.tap(find.text('LoRa'));
    await tester.pumpAndSettle();
    expect(find.text('Radio settings'), findsOneWidget);
  });
}
