import 'dart:io';

import 'package:bastion/drive_coverage_card.dart';
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/services/bastion_coverage_share.dart';
import 'package:bastion/services/bastion_coverage_upload.dart';
import 'package:bastion/services/bastion_drive_log.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

final now = DateTime.utc(2026, 11, 22, 15);
final start = DateTime.utc(2026, 11, 22, 10, 16);

String cellOf(double lat, double lon) => 'c${((lon + 80.8) / 0.02).round()}';

void main() {
  late BastionDriveLog log;
  late List<(Uri, SignedCoverageRequest)> sent;
  CoverageResponse Function(Uri url)? answer;
  Object? failure;

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    log = BastionDriveLog();
    await log.load(useDatabase: false);
    sent = [];
    answer = null;
    failure = null;
  });

  Future<BastionCoverageUpload> uploader({CoverageCellOf? cells}) async {
    final u = BastionCoverageUpload(
      log: log,
      vault: MemoryCoverageKeyVault(),
      cellOf: cells ?? cellOf,
      clock: () => now,
      transport: (url, request) async {
        if (failure != null) throw failure!;
        sent.add((url, request));
        return answer?.call(url) ?? (status: 200, body: '{"stored":${request.cells},"rejected":{}}');
      },
    );
    await u.load();
    return u;
  }

  Future<DriveTrip> drive({int cells = 7, HopClass hops = HopClass.direct}) => log.importTrip(
    name: 'Test drive',
    started: start,
    points: const [],
    samples: [
      for (var c = 0; c < cells; c++)
        DriveSample(
          trip: 1,
          time: start.add(Duration(minutes: c)),
          latitude: 35.2,
          longitude: -80.8 + c * 0.02,
          from: 0xa1b2c3d4,
          hops: c == 3 ? hops : HopClass.direct,
          snr: 5,
          rssi: -92,
        ),
    ],
  );

  Future<void> pump(WidgetTester tester, BastionCoverageUpload u, DriveTrip trip, {Locale? locale}) async {
    tester.view.physicalSize = const Size(1080, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(child: DriveCoverageCard(trip: trip, upload: u)),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> turnOn(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('coverage-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('coverage-agree')));
    await tester.pumpAndSettle();
  }

  testWidgets('starts off, with no upload button and nothing worked out', (tester) async {
    var asked = 0;
    final u = await tester.runAsync(() => uploader(cells: (lat, lon) {
      asked++;
      return cellOf(lat, lon);
    }));
    final trip = (await tester.runAsync(drive))!;
    await pump(tester, u!, trip);
    expect(find.text('Off. Nothing from your drives is sent.'), findsOneWidget);
    expect(find.byKey(const ValueKey('coverage-upload')), findsNothing);
    expect(find.byKey(const ValueKey('coverage-erase')), findsOneWidget);
    expect(asked, 0);
    expect(sent, isEmpty);
  });

  testWidgets('turning it on says what is sent first, and Not now keeps it off', (tester) async {
    final u = (await tester.runAsync(uploader))!;
    final trip = (await tester.runAsync(drive))!;
    await pump(tester, u, trip);
    await tester.tap(find.byKey(const ValueKey('coverage-switch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('coverage-consent')), findsOneWidget);
    expect(find.textContaining('Never sent: your route'), findsOneWidget);
    expect(find.textContaining('first and last 2 areas'), findsOneWidget);
    expect(find.textContaining('The map is public'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(u.enabled, isFalse);

    await turnOn(tester);
    expect(u.enabled, isTrue);
    expect(find.text('3 areas ready to send.'), findsOneWidget);
    expect(find.textContaining('4 readings at the start and end'), findsOneWidget);
    expect(sent, isEmpty, reason: 'switching on sends nothing');
  });

  testWidgets('uploads the drive with the mapper name and says how it went', (tester) async {
    final u = (await tester.runAsync(uploader))!;
    final trip = (await tester.runAsync(drive))!;
    await pump(tester, u, trip);
    await turnOn(tester);
    await tester.enterText(find.byKey(const ValueKey('coverage-name')), 'Sam');
    await tester.tap(find.byKey(const ValueKey('coverage-upload')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(sent.single.$1.path, '/v1/reports');
    expect(sent.single.$2.body, contains('"mapper":"Sam"'));
    expect(find.text('Uploaded. The map stored 3 readings.'), findsOneWidget);
    expect(find.textContaining('Last uploaded'), findsOneWidget);
  });

  testWidgets('says when the map could not be reached', (tester) async {
    final u = (await tester.runAsync(uploader))!;
    final trip = (await tester.runAsync(drive))!;
    await pump(tester, u, trip);
    await turnOn(tester);
    failure = const SocketException('no route');
    await tester.tap(find.byKey(const ValueKey('coverage-upload')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(find.textContaining("Couldn't reach the map"), findsOneWidget);
    expect(find.textContaining('Last uploaded'), findsNothing);
    // The drive waits to go again by itself.
    expect(find.byKey(const ValueKey('coverage-retry')), findsOneWidget);
    expect(u.waitingToRetry, [trip.id]);
    expect(find.textContaining('Waiting to upload: 1'), findsOneWidget);
    u.dispose();
  });

  testWidgets('a drive with nothing to send has its upload button off', (tester) async {
    final u = (await tester.runAsync(uploader))!;
    final trip = (await tester.runAsync(() => drive(cells: 3)))!;
    await pump(tester, u, trip);
    await turnOn(tester);
    expect(find.textContaining('Nothing to send from this drive'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('coverage-upload'))).onPressed, isNull);
  });

  testWidgets('says so when the areas cannot be worked out on this device', (tester) async {
    final u = (await tester.runAsync(() => uploader(cells: (_, _) => throw UnsupportedError('no grid'))))!;
    final trip = (await tester.runAsync(drive))!;
    await pump(tester, u, trip);
    await turnOn(tester);
    expect(find.textContaining("can't be worked out on this device"), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('coverage-upload'))).onPressed, isNull);
  });

  testWidgets('erase asks first, then removes the uploads', (tester) async {
    final u = (await tester.runAsync(uploader))!;
    final trip = (await tester.runAsync(drive))!;
    await pump(tester, u, trip);
    await tester.tap(find.byKey(const ValueKey('coverage-erase')));
    await tester.pumpAndSettle();
    expect(find.textContaining("can't be undone"), findsOneWidget);
    expect(sent, isEmpty);
    answer = (_) => (status: 200, body: '{"erased":3}');
    await tester.tap(find.byKey(const ValueKey('coverage-erase-confirm')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(sent.single.$1.path, '/v1/erase');
    expect(find.text('Erased 3 readings from the map.'), findsOneWidget);
  });

  testWidgets('copies the map address', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    final u = (await tester.runAsync(uploader))!;
    final trip = (await tester.runAsync(drive))!;
    await pump(tester, u, trip);
    await tester.tap(find.byKey(const ValueKey('coverage-link')));
    await tester.pumpAndSettle();
    expect(copied, 'https://coverage.meshmayhem.org');
    expect(find.text('Map address copied'), findsOneWidget);
  });

  testWidgets('reads in Spanish, French and German', (tester) async {
    final u = (await tester.runAsync(uploader))!;
    final trip = (await tester.runAsync(drive))!;
    for (final (code, title) in [
      ('es', 'Compartir con el mapa de cobertura'),
      ('fr', 'Partager avec la carte de couverture'),
      ('de', 'Mit der Abdeckungskarte teilen'),
    ]) {
      await pump(tester, u, trip, locale: Locale(code));
      expect(find.text(title), findsOneWidget);
    }
  });
}
