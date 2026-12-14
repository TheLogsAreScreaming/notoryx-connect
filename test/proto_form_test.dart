import 'dart:convert';

import 'package:bastion/generated/meshtastic/config.pb.dart';
import 'package:bastion/generated/meshtastic/module_config.pb.dart';
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/proto_form.dart';
import 'package:bastion/generated/meshtastic/field_metadata_l10n.dart';
import 'package:bastion/generated/meshtastic/field_metadata_registry.dart';
import 'package:bastion/services/bastion_field_metadata.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/protobuf.dart';

Future<void> pumpForm(WidgetTester tester, Widget form) => tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: SingleChildScrollView(child: form)),
      ),
    );

void main() {
  test('labels split camelCase field names', () {
    expect(ProtoFieldList.label('positionBroadcastSecs'), 'Position broadcast secs');
    expect(ProtoFieldList.label('txEnabled'), 'Tx enabled');
  });

  test('every registry label and description is translated', () {
    final texts = {
      for (final fields in fieldMetadataRegistry.values)
        for (final meta in fields.values) ...[?meta.label, ?meta.description],
    };
    for (final language in ['de', 'es', 'fr']) {
      final missing = texts.where((t) => fieldMetadataTranslations[language]?[t] == null).toList();
      expect(missing, isEmpty, reason: '$language: run python3 tool/gen_field_metadata.py --l10n');
    }
    // Text a newer protobufs release adds stays in English until translated.
    expect(BastionFieldMetadata.translate('Brand New Field', 'de'), 'Brand New Field');
  });

  testWidgets('registry labels and help follow the app language', (tester) async {
    final draft = Config_LoRaConfig(hopLimit: 3);
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('de'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: SingleChildScrollView(child: ProtoFieldList(message: draft, writable: () => draft, changed: () {}))),
    ));
    expect(find.text('Sprunglimit'), findsOneWidget);
    expect(find.text('Hop Limit'), findsNothing);
  });

  testWidgets('edits bools, numbers and enums in place', (tester) async {
    final draft = Config_PositionConfig(positionBroadcastSecs: 900);
    var changes = 0;
    await pumpForm(tester, ProtoFieldList(
      message: draft,
      writable: () => draft,
      changed: () => changes++,
    ));

    await tester.tap(find.widgetWithText(SwitchListTile, 'Fixed Position'));
    await tester.pump();
    expect(draft.fixedPosition, isTrue);

    await tester.enterText(find.widgetWithText(TextField, 'Broadcast Interval'), '1800');
    expect(draft.positionBroadcastSecs, 1800);

    await tester.enterText(find.widgetWithText(TextField, 'Broadcast Interval'), '-5');
    await tester.pump();
    expect(draft.positionBroadcastSecs, 1800, reason: 'unsigned field rejects negatives');
    expect(find.text('Enter a whole number, 0 or more'), findsOneWidget);

    final gpsMode = find.widgetWithText(DropdownButtonFormField<ProtobufEnum>, 'GPS Mode');
    await tester.ensureVisible(gpsMode);
    await tester.pumpAndSettle();
    await tester.tap(gpsMode);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enabled').last);
    await tester.pumpAndSettle();
    expect(draft.gpsMode, Config_PositionConfig_GpsMode.ENABLED);
    expect(changes, greaterThanOrEqualTo(3));
  });

  testWidgets('nested messages are created only when edited', (tester) async {
    final draft = ModuleConfig_MQTTConfig();
    final original = draft.deepCopy();
    await pumpForm(tester, ProtoFieldList(
      message: draft,
      writable: () => draft,
      changed: () {},
    ));

    await tester.ensureVisible(find.text('Map report settings'));
    await tester.tap(find.text('Map report settings'));
    await tester.pumpAndSettle();
    expect(draft, original, reason: 'expanding must not change the draft');

    await tester.ensureVisible(find.widgetWithText(TextField, 'Map Publish Interval'));
    await tester.enterText(find.widgetWithText(TextField, 'Map Publish Interval'), '3600');
    expect(draft.hasMapReportSettings(), isTrue);
    expect(draft.mapReportSettings.publishIntervalSecs, 3600);
  });

  testWidgets('registry labels, units, help, bounds and firmware gates', (tester) async {
    final draft = ModuleConfig_MQTTConfig();
    await pumpForm(tester, ProtoFieldList(
      message: draft,
      writable: () => draft,
      changed: () {},
      firmwareVersion: '2.8.3',
    ));
    await tester.ensureVisible(find.text('Map report settings'));
    await tester.tap(find.text('Map report settings'));
    await tester.pumpAndSettle();
    final field = find.widgetWithText(TextField, 'Map Publish Interval');
    expect(field, findsOneWidget);
    await tester.ensureVisible(field);
    expect(find.text('How often a map report is published. Minimum 1 hour.'), findsOneWidget);
    await tester.enterText(field, '60');
    await tester.pump();
    expect(find.text('≥ 3600'), findsOneWidget);
    expect(draft.hasMapReportSettings(), isFalse, reason: 'out of range is not written');
    await tester.enterText(field, '7200');
    expect(draft.mapReportSettings.publishIntervalSecs, 7200);
  });

  testWidgets('secrets are hidden until shown', (tester) async {
    final draft = ModuleConfig_MQTTConfig(password: 'hunter2');
    await pumpForm(tester, ProtoFieldList(message: draft, writable: () => draft, changed: () {}));
    final password = tester.widget<TextField>(find.widgetWithText(TextField, 'Password'));
    expect(password.obscureText, isTrue);
    await tester.tap(find.byTooltip('Show'));
    await tester.pump();
    expect(tester.widget<TextField>(find.widgetWithText(TextField, 'Password')).obscureText, isFalse);
  });

  testWidgets('a field newer than the radio is not offered', (tester) async {
    final draft = ModuleConfig_StoreForwardConfig();
    await pumpForm(tester, ProtoFieldList(
      message: Config_SecurityConfig(),
      writable: Config_SecurityConfig.new,
      changed: () {},
      firmwareVersion: '2.7.15',
    ));
    expect(find.byKey(const ValueKey('proto-too-new-9')), findsOneWidget);
    expect(draft, isNotNull);
  });

  testWidgets('admin keys are edited as a list of base64 keys', (tester) async {
    final draft = Config_SecurityConfig(adminKey: [List.filled(32, 1)]);
    var changes = 0;
    await pumpForm(tester, ProtoFieldList(
      message: draft,
      writable: () => draft,
      changed: () => changes++,
      firmwareVersion: '2.8.3',
    ));
    final list = find.byKey(const ValueKey('proto-bytes-list-3'));
    expect(list, findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey("[<'proto-bytes-list-3'>]-add")));
    await tester.tap(find.byKey(const ValueKey("[<'proto-bytes-list-3'>]-add")));
    await tester.pump();
    final second = find.byKey(const ValueKey("[<'proto-bytes-list-3'>]-row-1"));
    await tester.enterText(second, 'AAAA');
    await tester.pump();
    expect(find.text('A key is 32 bytes (44 base64 characters).'), findsOneWidget);
    expect(draft.adminKey, hasLength(1), reason: 'a short key is not written');
    await tester.enterText(second, base64Encode(List.filled(32, 2)));
    await tester.pump();
    expect(draft.adminKey, hasLength(2));
    expect(draft.adminKey[1], List.filled(32, 2));
    expect(changes, greaterThan(0));
  });

  test('base64 accepts missing padding and blank, rejects junk', () {
    expect(decodeBase64(''), isEmpty);
    expect(decodeBase64('AQI'), [1, 2]);
    expect(decodeBase64('not base64!'), isNull);
  });

  testWidgets('a field the radio no longer reads is hidden unless it holds a value', (tester) async {
    Future<void> show(Config_DeviceConfig draft, String? firmware) => pumpForm(tester, ProtoFieldList(
          message: draft,
          writable: () => draft,
          changed: () {},
          firmwareVersion: firmware,
        ));
    // DeviceConfig.serial_enabled: deprecated_since 2.5.0 in the v2.8.3 registry.
    await show(Config_DeviceConfig(), '2.8.3');
    expect(find.widgetWithText(SwitchListTile, 'Serial enabled'), findsNothing);
    await show(Config_DeviceConfig(serialEnabled: true), '2.8.3');
    expect(find.widgetWithText(SwitchListTile, 'Serial enabled'), findsOneWidget, reason: 'a stale value stays visible');
    await show(Config_DeviceConfig(), '2.4.3');
    expect(find.widgetWithText(SwitchListTile, 'Serial enabled'), findsOneWidget, reason: 'older radios still read it');
  });

  testWidgets('the private key is never saved empty', (tester) async {
    final key = List.filled(32, 7);
    final draft = Config_SecurityConfig(privateKey: key);
    await pumpForm(tester, ProtoFieldList(
      message: draft,
      writable: () => draft,
      changed: () {},
      firmwareVersion: '2.8.3',
    ));
    final field = find.byKey(const ValueKey(2));
    await tester.ensureVisible(field);
    await tester.enterText(field, '');
    await tester.pump();
    expect(find.text('A key is 32 bytes (44 base64 characters).'), findsOneWidget);
    expect(draft.privateKey, key);
  });

  testWidgets('no more than three admin keys', (tester) async {
    final draft = Config_SecurityConfig(adminKey: [for (var i = 1; i <= 3; i++) List.filled(32, i)]);
    await pumpForm(tester, ProtoFieldList(
      message: draft,
      writable: () => draft,
      changed: () {},
      firmwareVersion: '2.8.3',
    ));
    final add = find.byKey(const ValueKey("[<'proto-bytes-list-3'>]-add"));
    await tester.ensureVisible(add);
    expect(tester.widget<ButtonStyleButton>(add).onPressed, isNull);
  });
}
