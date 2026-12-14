import 'dart:convert';

import 'package:bastion/generated/meshtastic/mesh.pb.dart' as pb;
import 'package:bastion/generated/meshtastic/paxcount.pb.dart' as pb;
import 'package:bastion/generated/meshtastic/portnums.pbenum.dart';
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/node_detail_page.dart';
import 'package:bastion/services/bastion_pax_log.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

pb.MeshPacket _packet(int from, int id, {int wifi = 0, int ble = 0, PortNum port = PortNum.PAXCOUNTER_APP}) =>
    pb.MeshPacket(
      from: from,
      id: id,
      decoded: pb.Data(portnum: port, payload: pb.Paxcount(wifi: wifi, ble: ble, uptime: 600).writeToBuffer()),
    );

void main() {
  setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

  test('keeps Paxcounter reports, newest first, and nothing else', () async {
    final log = BastionPaxLog(clock: () => DateTime(2026, 12, 12, 9));
    expect(await log.handlePacket(_packet(5, 1, wifi: 3, port: PortNum.TELEMETRY_APP)), isNull);
    final first = await log.handlePacket(_packet(5, 1, wifi: 4, ble: 7));
    expect(first!.total, 11);
    expect(await log.handlePacket(_packet(5, 2, wifi: 1, ble: 2)), isNotNull);
    expect(log.of(5).map((s) => s.total), [3, 11]);
    expect(log.latest(5)!.wifi, 1);
    expect(log.latest(6), isNull);
  });

  test('a copy heard twice is kept once; broken or silly reports are ignored', () async {
    final log = BastionPaxLog();
    expect(await log.handlePacket(_packet(5, 9, wifi: 2)), isNotNull);
    expect(await log.handlePacket(_packet(5, 9, wifi: 2)), isNull);
    final broken = pb.MeshPacket(
        from: 5, id: 10, decoded: pb.Data(portnum: PortNum.PAXCOUNTER_APP, payload: utf8.encode('\xff\xff\xff')));
    expect(await log.handlePacket(broken), isNull);
    expect(await log.handlePacket(_packet(5, 11, wifi: BastionPaxLog.maxCount + 1)), isNull);
    expect(await log.handlePacket(_packet(0, 12, wifi: 1)), isNull);
    expect(log.of(5), hasLength(1));
  });

  test('busiest report counts only the last day', () async {
    var now = DateTime(2026, 12, 10, 12);
    final log = BastionPaxLog(clock: () => now);
    await log.handlePacket(_packet(5, 1, wifi: 50));
    now = DateTime(2026, 12, 12, 8);
    await log.handlePacket(_packet(5, 2, wifi: 9));
    now = DateTime(2026, 12, 12, 9);
    await log.handlePacket(_packet(5, 3, wifi: 4));
    expect(log.peakToday(5)!.total, 9, reason: 'the 50 is two days old');
    expect(log.peakToday(6), isNull);
  });

  test('saved on the phone, limited per node, and clearable', () async {
    final log = BastionPaxLog();
    for (var i = 1; i <= BastionPaxLog.maxPerNode + 5; i++) {
      await log.handlePacket(_packet(5, i, wifi: i));
    }
    await log.handlePacket(_packet(6, 1, ble: 3));
    expect(log.of(5), hasLength(BastionPaxLog.maxPerNode));
    expect(log.latest(5)!.wifi, BastionPaxLog.maxPerNode + 5);

    final reloaded = BastionPaxLog();
    await reloaded.load();
    expect(reloaded.of(5), hasLength(BastionPaxLog.maxPerNode));
    expect(reloaded.latest(6)!.ble, 3);

    await reloaded.clear(5);
    expect(reloaded.of(5), isEmpty);
    final again = BastionPaxLog();
    await again.load();
    expect(again.of(5), isEmpty);
    expect(again.of(6), hasLength(1));
    expect(BastionPaxLog.storageName, startsWith('bastion.'), reason: 'phone backups include it');
  });

  testWidgets('node details show devices nearby, and can clear them', (tester) async {
    final radio = MeshtasticRadioCoordinator();
    addTearDown(radio.dispose);
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: NodeDetailPage(radio: radio, nodeNum: 0x55)));
    await tester.pump();
    expect(find.byKey(const Key('pax-card')), findsNothing, reason: 'hidden without reports');

    await tester.runAsync(() async {
      await radio.pax.handlePacket(_packet(0x55, 1, wifi: 12, ble: 8));
      await radio.pax.handlePacket(_packet(0x55, 2, wifi: 3, ble: 2));
    });
    await tester.pump();
    await tester.scrollUntilVisible(find.byKey(const Key('pax-card')), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Devices nearby'), findsOneWidget);
    expect(find.text('5 devices'), findsOneWidget);
    expect(find.text('Wi-Fi 3, Bluetooth 2'), findsOneWidget);
    expect(find.textContaining('Busiest in the last day: 20'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('pax-clear')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('pax-clear')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(find.byKey(const Key('pax-card')), findsNothing);
  });
}
