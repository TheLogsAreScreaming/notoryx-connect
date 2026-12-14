import 'dart:convert';

import 'package:bastion/generated/meshtastic/mesh.pb.dart' as pb;
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/node_detail_page.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:flutter/material.dart';
import 'package:bastion/generated/meshtastic/portnums.pbenum.dart';
import 'package:bastion/services/bastion_field_alerts.dart';
import 'package:bastion/services/bastion_sensor_log.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

pb.MeshPacket _packet(int from, int id, String text, {PortNum port = PortNum.DETECTION_SENSOR_APP}) =>
    pb.MeshPacket(from: from, id: id, decoded: pb.Data(portnum: port, payload: utf8.encode(text)));

void main() {
  setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

  test('keeps sensor reports, newest first, and nothing else', () async {
    final log = BastionSensorLog(clock: () => DateTime(2026, 12, 11, 9));
    expect(await log.handlePacket(_packet(5, 1, 'hello', port: PortNum.TEXT_MESSAGE_APP)), isNull);
    final first = await log.handlePacket(_packet(5, 1, '  Gate opened '));
    expect(first!.text, 'Gate opened');
    expect(await log.handlePacket(_packet(5, 2, 'Gate closed')), isNotNull);
    expect(log.of(5).map((e) => e.text), ['Gate closed', 'Gate opened']);
    expect(log.hasSensor(5), isTrue);
    expect(log.hasSensor(6), isFalse);
  });

  test('a copy heard twice is kept once; empty or broken text is ignored', () async {
    final log = BastionSensorLog();
    expect(await log.handlePacket(_packet(5, 9, 'Motion')), isNotNull);
    expect(await log.handlePacket(_packet(5, 9, 'Motion')), isNull);
    expect(await log.handlePacket(_packet(5, 10, '   ')), isNull);
    final broken = pb.MeshPacket(from: 5, id: 11,
        decoded: pb.Data(portnum: PortNum.DETECTION_SENSOR_APP, payload: [0xff, 0xfe]));
    expect(await log.handlePacket(broken), isNull);
    expect(log.of(5), hasLength(1));
  });

  test('saved on the phone, limited per node, and clearable', () async {
    final log = BastionSensorLog();
    for (var i = 1; i <= BastionSensorLog.maxPerNode + 5; i++) {
      await log.handlePacket(_packet(5, i, 'Report $i'));
    }
    await log.handlePacket(_packet(6, 1, 'Door'));
    expect(log.of(5), hasLength(BastionSensorLog.maxPerNode));
    expect(log.of(5).first.text, 'Report ${BastionSensorLog.maxPerNode + 5}');

    final reloaded = BastionSensorLog();
    await reloaded.load();
    expect(reloaded.of(5), hasLength(BastionSensorLog.maxPerNode));
    expect(reloaded.of(6).single.text, 'Door');

    await reloaded.clear(5);
    expect(reloaded.of(5), isEmpty);
    final again = BastionSensorLog();
    await again.load();
    expect(again.of(5), isEmpty);
    expect(again.of(6), hasLength(1));
    expect(BastionSensorLog.storageName, startsWith('bastion.'), reason: 'phone backups include it');
  });

  test('sensor alerts are on by default and the choice is saved', () async {
    expect(const BastionAlertSettings().sensor, isTrue);
    final off = const BastionAlertSettings().copyWith(sensor: false);
    expect(BastionAlertSettings.fromJson(off.toJson()).sensor, isFalse);
    expect(BastionAlertSettings.fromJson({'lowBattery': true}).sensor, isTrue, reason: 'older saved settings');
    final store = SharedPreferencesAsync();
    await off.save(store);
    expect((await BastionAlertSettings.load(store)).sensor, isFalse);
  });

  testWidgets('node details list what its sensor reported, and can clear it', (tester) async {
    final radio = MeshtasticRadioCoordinator();
    addTearDown(radio.dispose);
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: NodeDetailPage(radio: radio, nodeNum: 0x55)));
    await tester.pump();
    expect(find.byKey(const Key('sensor-card')), findsNothing, reason: 'hidden without reports');

    await tester.runAsync(() async {
      await radio.sensors.handlePacket(_packet(0x55, 1, 'Gate opened'));
      await radio.sensors.handlePacket(_packet(0x55, 2, 'Gate closed'));
    });
    await tester.pump();
    await tester.scrollUntilVisible(find.byKey(const Key('sensor-card')), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Sensor reports'), findsOneWidget);
    expect(find.text('2 reports'), findsOneWidget);
    expect(find.text('Gate closed'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('sensor-clear')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('sensor-clear')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(find.byKey(const Key('sensor-card')), findsNothing);
  });
}
