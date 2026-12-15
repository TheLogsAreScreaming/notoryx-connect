import 'package:bastion/drive_coverage_card.dart';
import 'package:bastion/generated/meshtastic/mesh.pb.dart' as pb;
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/services/bastion_coverage_share.dart';
import 'package:bastion/services/bastion_coverage_upload.dart';
import 'package:bastion/services/bastion_drive_log.dart';
import 'package:bastion/services/bastion_phone_position.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

final now = DateTime.utc(2026, 11, 22, 15);
final start = DateTime.utc(2026, 11, 22, 10, 16);

String cellOf(double lat, double lon) => 'c${((lon + 80.8) / 0.02).round()}';

void main() {
  late BastionDriveLog log;
  late List<(Uri, SignedCoverageRequest)> sent;
  Object? failure;

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    log = BastionDriveLog();
    await log.load(useDatabase: false);
    sent = [];
    failure = null;
  });

  Future<BastionCoverageUpload> uploader({bool on = true, bool auto = false}) async {
    final u = BastionCoverageUpload(
      log: log,
      vault: MemoryCoverageKeyVault(),
      cellOf: cellOf,
      clock: () => now,
      transport: (url, request) async {
        if (failure != null) throw failure!;
        sent.add((url, request));
        return (status: 200, body: '{"stored":${request.cells},"rejected":{}}');
      },
    );
    await u.load();
    await u.setEnabled(on);
    await u.setAutoUpload(auto);
    u.watchDrives();
    return u;
  }

  Future<DriveTrip> saved({int cells = 7, int offset = 0}) => log.importTrip(
    name: 'Saved drive',
    started: start,
    points: const [],
    samples: [
      for (var c = 0; c < cells; c++)
        DriveSample(
          trip: 1,
          time: start.add(Duration(minutes: c)),
          latitude: 35.2,
          longitude: -80.8 + (c + offset) * 0.02,
          from: 0xa1b2c3d4,
          hops: HopClass.direct,
          snr: 5,
          rssi: -92,
        ),
    ],
  );

  /// Records a drive across [cells] areas, then stops it.
  Future<int> driven({int cells = 7}) async {
    final trip = await log.start(0x1234abcd, now: start);
    for (var c = 0; c < cells; c++) {
      final at = start.add(Duration(minutes: c));
      final heard = await log.observe(
        pb.MeshPacket(
          from: 0xa1b2c3d4,
          id: c + 1,
          rxTime: at.millisecondsSinceEpoch ~/ 1000,
          rxSnr: 5,
          rxRssi: -92,
          hopStart: 3,
          hopLimit: 3,
        ),
        PhoneFix(latitude: 35.2, longitude: -80.8 + c * 0.02, time: at, accuracyMeters: 8),
        at,
      );
      expect(heard, isTrue);
    }
    await log.stop(now: start.add(Duration(minutes: cells)));
    return trip.id;
  }

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

  group('unsent drives', () {
    test('lists finished drives never sent, and sends them all at once', () async {
      final u = await uploader();
      final a = (await saved()).id;
      final b = (await saved(offset: 20)).id;
      expect(u.unsentTrips, [a, b]);
      final result = await u.uploadUnsent();
      expect((result.problem, result.drives, result.stored), (null, 2, 6));
      expect(sent, hasLength(2));
      expect(u.unsentTrips, isEmpty);
    });

    test('a drive with nothing to send is marked so it is not tried again', () async {
      final u = await uploader();
      final short = (await saved(cells: 3)).id;
      final result = await u.uploadUnsent();
      expect((result.problem, result.drives, result.stored), (null, 0, 0));
      expect(sent, isEmpty);
      expect(u.unsentTrips, isEmpty);
      expect(u.uploadOf(short)!.stored, 0);
    });

    test('stops when the map cannot be reached and keeps the drives unsent', () async {
      final u = await uploader();
      await saved();
      await saved(offset: 20);
      failure = Exception('offline');
      final result = await u.uploadUnsent();
      expect(result.problem, CoverageUploadProblem.offline);
      expect(u.unsentTrips, hasLength(2));
    });

    test('sends nothing while sharing is off', () async {
      final u = await uploader(on: false);
      await saved();
      expect((await u.uploadUnsent()).problem, CoverageUploadProblem.sharingOff);
      expect(sent, isEmpty);
    });
  });

  group('when a drive ends', () {
    test('asks about it once when sharing is on', () async {
      final u = await uploader();
      final id = await driven();
      await settle();
      expect(sent, isEmpty);
      expect(u.pendingTrip, id);
      expect(u.takePending(), id);
      expect(u.takePending(), isNull);
    });

    test('sends it without asking when always upload is on', () async {
      final u = await uploader(auto: true);
      final id = await driven();
      await settle();
      expect(sent, hasLength(1));
      expect(u.pendingTrip, isNull);
      expect(u.lastAuto!.trip, id);
      expect(u.lastAuto!.result.stored, 3);
      expect(u.uploadOf(id), isNotNull);
    });

    test('does nothing while sharing is off, even with always upload on', () async {
      final u = await uploader(on: false, auto: true);
      await driven();
      await settle();
      expect(sent, isEmpty);
      expect(u.pendingTrip, isNull);
    });

    test('does not ask about a drive with nothing to send', () async {
      final u = await uploader();
      await driven(cells: 3);
      await settle();
      expect(u.pendingTrip, isNull);
    });

    test('an automatic upload that fails leaves the drive unsent', () async {
      final u = await uploader(auto: true);
      failure = Exception('offline');
      final id = await driven();
      await settle();
      expect(u.lastAuto!.result.problem, CoverageUploadProblem.offline);
      expect(u.unsentTrips, [id]);
    });

    test('switching sharing off drops the question', () async {
      final u = await uploader();
      await driven();
      await settle();
      await u.setEnabled(false);
      expect(u.pendingTrip, isNull);
    });

    test('always upload is remembered', () async {
      final u = await uploader(auto: true);
      final again = BastionCoverageUpload(log: log, vault: MemoryCoverageKeyVault(), cellOf: cellOf);
      await again.load();
      expect(u.autoUpload, isTrue);
      expect(again.autoUpload, isTrue);
    });
  });

  group('card', () {
    Future<void> pump(WidgetTester tester, BastionCoverageUpload u, {DriveTrip? trip}) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(child: DriveCoverageCard(trip: trip, upload: u)),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('shows the switch with no drive picked', (tester) async {
      final u = (await tester.runAsync(() => uploader(on: false)))!;
      await pump(tester, u);
      expect(find.byKey(const ValueKey('coverage-switch')), findsOneWidget);
      expect(find.byKey(const ValueKey('coverage-upload')), findsNothing);
      expect(find.byKey(const ValueKey('coverage-auto')), findsNothing);
    });

    testWidgets('one button sends every unsent drive', (tester) async {
      final u = (await tester.runAsync(uploader))!;
      await tester.runAsync(saved);
      await tester.runAsync(() => saved(offset: 20));
      await pump(tester, u);
      expect(find.text('Upload 2 unsent drives'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('coverage-upload-all')));
      await tester.runAsync(settle);
      await tester.pumpAndSettle();
      expect(sent, hasLength(2));
      expect(find.text('Done. Drives uploaded: 2. Readings stored: 6.'), findsOneWidget);
      expect(find.byKey(const ValueKey('coverage-upload-all')), findsNothing);
    });

    testWidgets('always upload has its own switch and changes what On says', (tester) async {
      final u = (await tester.runAsync(uploader))!;
      await pump(tester, u);
      expect(find.text('On. A drive is sent only when you press Upload.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('coverage-auto')));
      await tester.runAsync(settle);
      await tester.pumpAndSettle();
      expect(u.autoUpload, isTrue);
      expect(find.text('On. Every drive is sent when it ends.'), findsOneWidget);
    });

    testWidgets('a drive still recording has no upload button of its own', (tester) async {
      final u = (await tester.runAsync(uploader))!;
      final running = (await tester.runAsync(() => log.start(0x1234abcd, now: start)))!;
      await pump(tester, u, trip: running);
      expect(find.byKey(const ValueKey('coverage-upload')), findsNothing);
      expect(find.byKey(const ValueKey('coverage-auto')), findsOneWidget);
    });
  });
}
