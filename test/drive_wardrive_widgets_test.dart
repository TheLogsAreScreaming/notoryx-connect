import 'package:bastion/drive_page.dart';
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/services/bastion_drive_log.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:bastion/theme/notoryx_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

final t0 = DateTime.utc(2026, 12, 17, 15);

DriveSample sample({
  double lat = 35.0,
  int from = 0xa1b2c3d4,
  HopClass hops = HopClass.direct,
  int? relay,
  Duration at = Duration.zero,
}) => DriveSample(
  trip: 1,
  time: t0.add(at),
  latitude: lat,
  longitude: -80.8,
  from: from,
  hops: hops,
  snr: -3,
  relayByte: relay,
);

void main() {
  setUp(
    () => SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty(),
  );

  Future<BastionDriveLog> tested() async {
    final log = BastionDriveLog();
    await log.load(useDatabase: false);
    await log.importTrip(
      name: 'Tested',
      started: t0,
      ended: t0.add(const Duration(hours: 1)),
      points: const [],
      samples: [
        sample(),
        sample(lat: 35.004, at: const Duration(minutes: 1)),
        sample(
          from: 0x99,
          hops: HopClass.relayed,
          relay: 0xd4,
          at: const Duration(minutes: 2),
        ),
        sample(
          from: 0x98,
          hops: HopClass.relayed,
          relay: 0x3f,
          at: const Duration(minutes: 3),
        ),
      ],
      tests: [
        DriveTest(
          trip: 1,
          time: t0,
          latitude: 35.0,
          longitude: -80.8,
          kind: DriveTestKind.transmit,
          outcome: DriveTestOutcome.heard,
        ),
        DriveTest(
          trip: 1,
          time: t0.add(const Duration(minutes: 5)),
          // The next 300 m square north, still in view.
          latitude: 35.003,
          longitude: -80.8,
          kind: DriveTestKind.transmit,
          outcome: DriveTestOutcome.notHeard,
        ),
      ],
    );
    return log;
  }

  Future<MeshtasticRadioCoordinator> show(
    WidgetTester tester,
    BastionDriveLog log,
  ) async {
    tester.view.physicalSize = const Size(600, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final radio = MeshtasticRadioCoordinator();
    addTearDown(radio.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotoryxTheme.build(Brightness.dark),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: DrivePage(radio: radio, log: log, tiles: false),
      ),
    );
    await tester.pump();
    return radio;
  }

  testWidgets('test squares are told apart by line, icon and words', (
    tester,
  ) async {
    await show(tester, await tested());
    expect(find.text('Tested squares: 1 heard, 1 not heard'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(find.byIcon(Icons.cancel), findsOneWidget);
    expect(find.textContaining('Dashed outline with a cross'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('drive-show-tests')));
    await tester.pump();
    expect(find.byIcon(Icons.check_circle), findsNothing);
    expect(find.byKey(const ValueKey('drive-tests')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('gaps are off until asked for, then counted and pointed to', (
    tester,
  ) async {
    await show(tester, await tested());
    expect(find.byKey(const ValueKey('drive-gaps')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('drive-show-gaps')));
    await tester.pump();
    expect(find.byKey(const ValueKey('drive-gaps')), findsOneWidget);
    final text = tester
        .widget<Text>(find.byKey(const ValueKey('drive-gaps-text')))
        .data!;
    expect(text, startsWith('Gaps within 3 km: '));
    expect(text, contains('Nearest gap: '));
  });

  testWidgets('new ground is counted for the drive', (tester) async {
    await show(tester, await tested());
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('drive-new-ground'))).data,
      'New ground: 2 squares not covered on any earlier drive',
    );
  });

  testWidgets('relayers are listed with a best guess at who they are', (
    tester,
  ) async {
    await show(tester, await tested());
    await tester.tap(find.text('Who relayed for you'));
    await tester.pumpAndSettle();
    // 0xd4 matches the node heard directly; 0x3f matches nothing known.
    expect(find.byKey(const ValueKey('drive-relay-212')), findsOneWidget);
    expect(find.text('Unknown node ending in 3f'), findsOneWidget);
    expect(find.textContaining('1 packets'), findsNWidgets(2));
  });

  testWidgets('a running drive offers the transmit test, off by default', (
    tester,
  ) async {
    final log = BastionDriveLog();
    await log.load(useDatabase: false);
    await log.start(42, now: t0);
    final radio = await show(tester, log);
    final tile = find.byKey(const ValueKey('drive-tx-switch'));
    expect(tile, findsOneWidget);
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    expect(find.byKey(const ValueKey('drive-tx-mode')), findsNothing);
    await tester.tap(tile);
    await tester.pump();
    expect(radio.txTest.enabled, isTrue);
    expect(find.byKey(const ValueKey('drive-tx-mode')), findsOneWidget);
    expect(find.text('Tests are sent as you move.'), findsOneWidget);
    radio.txTest.reset();
  });
}
