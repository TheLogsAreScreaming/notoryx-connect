import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:bastion/drive_coverage_card.dart';
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/services/bastion_coverage_share.dart';
import 'package:bastion/services/bastion_coverage_upload.dart';
import 'package:bastion/services/bastion_drive_log.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

final now = DateTime.utc(2026, 11, 22, 15);
final start = DateTime.utc(2026, 11, 22, 10, 16);

/// A fake grid: one cell per 0.02 degrees of longitude, named c0, c1, ...
String cellOf(double lat, double lon) => 'c${((lon + 80.8) / 0.02).round()}';

DriveSample reading(int cell, {int minutes = 0}) => DriveSample(
  trip: 1,
  time: start.add(Duration(minutes: minutes)),
  latitude: 35.2,
  longitude: -80.8 + cell * 0.02,
  from: 0xa1b2c3d4,
  hops: HopClass.direct,
  snr: 5,
  rssi: -92,
);

DriveTest txTest(
  int cell, {
  int minutes = 0,
  DriveTestOutcome outcome = DriveTestOutcome.heard,
  DriveTestKind kind = DriveTestKind.transmit,
}) => DriveTest(
  trip: 1,
  time: start.add(Duration(minutes: minutes)),
  latitude: 35.2,
  longitude: -80.8 + cell * 0.02,
  kind: kind,
  outcome: outcome,
);

Future<SimpleKeyPair> keys() =>
    Ed25519().newKeyPairFromSeed(List.generate(32, (i) => i));

Future<bool> verifies(SignedCoverageRequest r) => Ed25519().verify(
  utf8.encode(r.body),
  signature: Signature(
    base64Decode(r.signature),
    publicKey: SimplePublicKey(base64Decode(r.key), type: KeyPairType.ed25519),
  ),
);

Map<String, Object?> bodyOf(SignedCoverageRequest r) =>
    jsonDecode(r.body) as Map<String, Object?>;

void main() {
  setUp(
    () => SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty(),
  );

  group('transmit tests in the draft', () {
    CoverageDraft draft(List<DriveTest> tests, {int cells = 7}) =>
        buildCoverageDraft(
          samples: [for (var c = 0; c < cells; c++) reading(c, minutes: c)],
          points: const [],
          tests: tests,
          cellOf: cellOf,
          now: now,
        );

    test('groups by cell and quarter hour, heard and not heard', () {
      // The drive passes c2 twice: once before 10:30, once after.
      final d = buildCoverageDraft(
        samples: [
          for (final (c, m) in [(0, 0), (1, 1), (2, 2), (3, 4), (2, 20)])
            reading(c, minutes: m),
          for (final (c, m) in [(5, 25), (6, 26)]) reading(c, minutes: m),
        ],
        points: const [],
        tests: [
          txTest(2, minutes: 2),
          txTest(2, minutes: 3, outcome: DriveTestOutcome.notHeard),
          txTest(2, minutes: 20),
          txTest(3, minutes: 4, outcome: DriveTestOutcome.notHeard),
        ],
        cellOf: cellOf,
        now: now,
      );
      expect(d.tests.map((t) => t.toJson()), [
        {
          'cell': 'c2',
          'time': '2026-11-22T10:15:00.000Z',
          'reached': 1,
          'missed': 1,
        },
        {
          'cell': 'c3',
          'time': '2026-11-22T10:15:00.000Z',
          'reached': 0,
          'missed': 1,
        },
        {
          'cell': 'c2',
          'time': '2026-11-22T10:30:00.000Z',
          'reached': 1,
          'missed': 0,
        },
      ]);
      expect(d.testCount, 4);
    });

    test('leaves out tests in the trimmed start and end cells', () {
      final d = draft([
        txTest(0),
        txTest(1, minutes: 1, outcome: DriveTestOutcome.notHeard),
        txTest(3, minutes: 3),
        txTest(6, minutes: 6),
      ]);
      expect(d.tests.map((t) => t.cell), ['c3']);
      expect(d.testsTrimmed, 3);
    });

    test('tests count toward the path, so where they start is held', () {
      // Heard in c2 to c8, but a test was sent from c0 before anything.
      final d = buildCoverageDraft(
        samples: [for (var c = 2; c < 9; c++) reading(c, minutes: c)],
        points: const [],
        tests: [txTest(0), txTest(1, minutes: 1), txTest(4, minutes: 4)],
        cellOf: cellOf,
        now: now,
      );
      expect(d.samples.map((s) => s.cell), ['c2', 'c3', 'c4', 'c5', 'c6']);
      expect(d.tests.map((t) => t.cell), ['c4']);
      expect(d.testsTrimmed, 2);
    });

    test('only transmit tests count, and old ones are dropped', () {
      final d = draft([
        txTest(3, minutes: 3, kind: DriveTestKind.check),
        DriveTest(
          trip: 1,
          time: now.subtract(const Duration(days: 40)),
          latitude: 35.2,
          longitude: -80.8 + 3 * 0.02,
          kind: DriveTestKind.transmit,
          outcome: DriveTestOutcome.heard,
        ),
      ]);
      expect(d.tests, isEmpty);
    });

    test('a drive with tests but no direct readings still has something', () {
      final d = buildCoverageDraft(
        samples: const [],
        points: const [],
        tests: [for (var c = 0; c < 6; c++) txTest(c, minutes: c)],
        cellOf: cellOf,
        now: now,
      );
      expect(d.samples, isEmpty);
      expect(d.isEmpty, isFalse);
      expect(d.tests.map((t) => t.cell), ['c2', 'c3']);
    });
  });

  group('signing', () {
    test('a new drive id is 22 URL safe characters and random', () {
      final r = Random(1);
      final a = newCoverageTripId(r), b = newCoverageTripId(r);
      expect(a, hasLength(22));
      expect(coverageTripIdPattern.hasMatch(a), isTrue);
      expect(a, isNot(b));
    });

    test('puts the drive id in every report and splits tests', () async {
      final samples = [
        for (var c = 0; c < 5; c++)
          CoverageHexSample(cell: 'c$c', bucket: now)..add(5, -90, '0000beef'),
      ];
      final tests = [
        for (var c = 0; c < 3; c++)
          CoverageTestSample(cell: 'c$c', bucket: now)..reached = 1,
      ];
      final requests = await signCoverageReports(
        samples,
        await keys(),
        created: now,
        trip: 'abcdefghijklmnop_-12',
        tests: tests,
        perReport: 2,
        testsPerReport: 1,
      );
      expect(requests.map((r) => r.cells), [2, 2, 1]);
      expect(requests.map((r) => r.tests), [1, 1, 1]);
      for (final r in requests) {
        expect(bodyOf(r)['trip'], 'abcdefghijklmnop_-12');
        expect(await verifies(r), isTrue);
      }
      expect(bodyOf(requests.first)['tests'], [
        {
          'cell': 'c0',
          'time': '2026-11-22T15:00:00.000Z',
          'reached': 1,
          'missed': 0,
        },
      ]);
    });

    test('more test chunks than cell chunks adds reports', () async {
      final tests = [
        for (var c = 0; c < 3; c++)
          CoverageTestSample(cell: 'c$c', bucket: now)..missed = 2,
      ];
      final requests = await signCoverageReports(
        const [],
        await keys(),
        created: now,
        tests: tests,
        testsPerReport: 2,
      );
      expect(requests.map((r) => (r.cells, r.tests)), [(0, 2), (0, 1)]);
      expect(bodyOf(requests.first).containsKey('trip'), isFalse);
    });

    test('refuses a drive id the map would refuse', () async {
      expect(
        () async => signCoverageReports(
          const [],
          await keys(),
          created: now,
          trip: 'short',
        ),
        throwsArgumentError,
      );
    });

    test('board and share requests are signed whole', () async {
      final join = await signCoverageBoard(
        await keys(),
        now: now,
        join: true,
        handle: ' Hilltop ',
      );
      expect(bodyOf(join), {
        'format': 'notoryx-coverage-board/1',
        'key': join.key,
        'time': '2026-11-22T15:00:00.000Z',
        'join': true,
        'handle': 'Hilltop',
      });
      expect(await verifies(join), isTrue);

      final unnamed = await signCoverageBoard(
        await keys(),
        now: now,
        join: true,
        handle: '',
      );
      expect(bodyOf(unnamed)['handle'], isNull);
      expect(bodyOf(unnamed).containsKey('handle'), isTrue);

      final leave = await signCoverageBoard(
        await keys(),
        now: now,
        join: false,
      );
      expect(bodyOf(leave).containsKey('handle'), isFalse);
      expect(bodyOf(leave)['join'], false);

      final share = await signCoverageShare(
        await keys(),
        now: now,
        trip: 'abcdefghijklmnopqrstuv',
        action: CoverageShareAction.revoke,
      );
      expect(bodyOf(share), {
        'format': 'notoryx-coverage-share/1',
        'key': share.key,
        'time': '2026-11-22T15:00:00.000Z',
        'trip': 'abcdefghijklmnopqrstuv',
        'action': 'revoke',
      });
      expect(await verifies(share), isTrue);
    });
  });

  group('the service, with a fake map', () {
    late BastionDriveLog log;
    late MemoryCoverageKeyVault vault;
    late List<(Uri, SignedCoverageRequest)> sent;
    CoverageResponse Function(Uri url, SignedCoverageRequest r)? answer;
    Object? failure;

    CoverageResponse defaultAnswer(Uri url, SignedCoverageRequest r) =>
        switch (url.path) {
          '/v1/reports' => (
            status: 200,
            body:
                '{"stored":${r.cells},"rejected":{},"repeaters":0,'
                '"tests":${r.tests},"testsRejected":0}',
          ),
          '/v1/board' => (
            status: 200,
            body: jsonEncode({'joined': bodyOf(r)['join']}),
          ),
          '/v1/share' when bodyOf(r)['action'] == 'create' => (
            status: 200,
            body: jsonEncode({
              'token': 'TOKENtokenTOKENtoken01',
              'url': 'https://coverage.meshmayhem.org/t/TOKENtokenTOKENtoken01',
            }),
          ),
          '/v1/share' => (status: 200, body: '{"revoked":true}'),
          '/v1/erase' => (status: 200, body: '{"erased":3}'),
          _ => (status: 404, body: '{}'),
        };

    Future<BastionCoverageUpload> uploader({int seed = 7}) async {
      final u = BastionCoverageUpload(
        log: log,
        vault: vault,
        cellOf: cellOf,
        clock: () => now,
        random: Random(seed),
        transport: (url, request) async {
          if (failure != null) throw failure!;
          sent.add((url, request));
          return (answer ?? defaultAnswer)(url, request);
        },
      );
      await u.load();
      return u;
    }

    Future<int> drive({
      int cells = 7,
      List<DriveTest> tests = const [],
    }) async => (await log.importTrip(
      name: 'Test drive',
      started: start,
      points: const [],
      samples: [for (var c = 0; c < cells; c++) reading(c, minutes: c)],
      tests: tests,
    )).id;

    List<SignedCoverageRequest> to(String path) => [
      for (final (url, r) in sent)
        if (url.path == path) r,
    ];

    setUp(() async {
      log = BastionDriveLog();
      await log.load(useDatabase: false);
      vault = MemoryCoverageKeyVault();
      sent = [];
      answer = null;
      failure = null;
    });

    test('a drive keeps one id across chunks, resends and restarts', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive();
      expect(u.tripIdOf(id), isNull);
      await u.uploadTrip(id);
      final tripId = u.tripIdOf(id)!;
      expect(coverageTripIdPattern.hasMatch(tripId), isTrue);
      expect(tripId, isNot('$id'));

      await u.uploadTrip(id);
      // A fresh start with another random source still uses the saved id.
      final again = await uploader(seed: 99);
      await again.uploadTrip(id);
      final ids = to('/v1/reports').map((r) => bodyOf(r)['trip']).toSet();
      expect(ids, {tripId});
      expect(again.tripIdOf(id), tripId);

      final other = await drive();
      await again.uploadTrip(other);
      expect(again.tripIdOf(other), isNot(tripId));
    });

    test('a resend after the map was out of reach keeps the id', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive();
      failure = const SocketException('no route');
      await u.uploadTrip(id);
      final tripId = u.tripIdOf(id);
      expect(tripId, isNotNull);
      failure = null;
      sent.clear();
      expect((await u.uploadTrip(id)).ok, isTrue);
      expect(bodyOf(to('/v1/reports').single)['trip'], tripId);
      u.dispose();
    });

    test('sends the drive tests without the trimmed ends', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive(
        tests: [
          txTest(0),
          txTest(3, minutes: 3),
          txTest(3, minutes: 4, outcome: DriveTestOutcome.notHeard),
          txTest(6, minutes: 6),
        ],
      );
      final result = await u.uploadTrip(id);
      expect(result.tests, 1);
      expect(result.testsRejected, 0);
      expect(bodyOf(to('/v1/reports').single)['tests'], [
        {
          'cell': 'c3',
          'time': '2026-11-22T10:15:00.000Z',
          'reached': 1,
          'missed': 1,
        },
      ]);
    });

    test('the leaderboard is off by default and needs sharing on', () async {
      final u = await uploader();
      expect(u.boardJoined, isFalse);
      expect(u.boardHandle, isEmpty);
      expect(await u.joinBoard('Hilltop'), CoverageRequestOutcome.sharingOff);
      expect(sent, isEmpty);
    });

    test('joins under a handle kept apart from the mapper name', () async {
      final u = await uploader();
      await u.setEnabled(true);
      await u.setMapperName('Sam');
      expect(
        await u.joinBoard('  <Hill>top\u0007 '),
        CoverageRequestOutcome.ok,
      );
      final body = bodyOf(to('/v1/board').single);
      expect(body['format'], 'notoryx-coverage-board/1');
      expect(body['join'], true);
      expect(body['handle'], 'Hilltop');
      expect(await verifies(to('/v1/board').single), isTrue);
      expect(u.boardJoined, isTrue);
      expect(u.boardHandle, 'Hilltop');
      expect(u.mapperName, 'Sam');

      final again = await uploader();
      expect(again.boardJoined, isTrue);
      expect(again.boardHandle, 'Hilltop');
    });

    test('an empty handle joins as unnamed', () async {
      final u = await uploader();
      await u.setEnabled(true);
      expect(await u.joinBoard('   '), CoverageRequestOutcome.ok);
      expect(bodyOf(to('/v1/board').single)['handle'], isNull);
      expect(u.boardHandle, isEmpty);
    });

    test('a handle that looks like a node ID is not sent', () async {
      final u = await uploader();
      await u.setEnabled(true);
      for (final h in ['!a1b2c3d4', 'A1B2C3D4', '0xdeadbeef00']) {
        expect(
          await u.joinBoard(h),
          CoverageRequestOutcome.handleLooksLikeNode,
        );
      }
      expect(sent, isEmpty);
      expect(u.boardJoined, isFalse);
      expect(BastionCoverageUpload.looksLikeNodeId('Hilltop'), isFalse);
    });

    test('says when the handle is taken, or the map says node ID', () async {
      final u = await uploader();
      await u.setEnabled(true);
      answer = (_, _) =>
          (status: 409, body: '{"error":"that handle is taken"}');
      expect(await u.joinBoard('Hilltop'), CoverageRequestOutcome.handleTaken);
      answer = (_, _) =>
          (status: 400, body: '{"error":"a handle can\'t be a node ID"}');
      expect(
        await u.joinBoard('Ridge'),
        CoverageRequestOutcome.handleLooksLikeNode,
      );
      answer = (_, _) => (status: 429, body: '{}');
      expect(await u.joinBoard('Ridge'), CoverageRequestOutcome.tooMany);
      failure = const SocketException('no route');
      expect(await u.joinBoard('Ridge'), CoverageRequestOutcome.offline);
      expect(u.boardJoined, isFalse);
      expect(u.busy, isFalse);
    });

    test('leaves the leaderboard, even with sharing off', () async {
      final u = await uploader();
      await u.setEnabled(true);
      await u.joinBoard('Hilltop');
      await u.setEnabled(false);
      expect(await u.leaveBoard(), CoverageRequestOutcome.ok);
      expect(bodyOf(to('/v1/board').last), {
        'format': 'notoryx-coverage-board/1',
        'key': to('/v1/board').last.key,
        'time': '2026-11-22T15:00:00.000Z',
        'join': false,
      });
      expect(u.boardJoined, isFalse);
      expect((await uploader()).boardJoined, isFalse);
    });

    test('no link before the drive was uploaded with its id', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive();
      expect(await u.createLink(id), CoverageRequestOutcome.notUploaded);
      expect(sent, isEmpty);
    });

    test('makes a link to an uploaded drive and keeps it', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive();
      await u.uploadTrip(id);
      expect(await u.createLink(id), CoverageRequestOutcome.ok);
      final request = to('/v1/share').single;
      expect(bodyOf(request)['trip'], u.tripIdOf(id));
      expect(bodyOf(request)['action'], 'create');
      expect(await verifies(request), isTrue);
      expect(u.linkOf(id)!.token, 'TOKENtokenTOKENtoken01');
      expect(
        u.linkOf(id)!.url,
        'https://coverage.meshmayhem.org/t/TOKENtokenTOKENtoken01',
      );

      final again = await uploader();
      expect(again.linkOf(id)!.token, 'TOKENtokenTOKENtoken01');
      expect(again.tripIdOf(id), u.tripIdOf(id));
    });

    test('a 404 from the map says to upload first', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive();
      await u.uploadTrip(id);
      answer = (url, r) => url.path == '/v1/share'
          ? (status: 404, body: '{"error":"no drive"}')
          : defaultAnswer(url, r);
      expect(await u.createLink(id), CoverageRequestOutcome.notUploaded);
      expect(u.linkOf(id), isNull);
    });

    test('a link that points somewhere else is not kept', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive();
      await u.uploadTrip(id);
      answer = (url, r) => url.path == '/v1/share'
          ? (status: 200, body: '{"token":"x","url":"https://example.com/t/x"}')
          : defaultAnswer(url, r);
      expect(await u.createLink(id), CoverageRequestOutcome.refused);
      expect(u.linkOf(id), isNull);
    });

    test('takes a link down, even with sharing off', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive();
      await u.uploadTrip(id);
      await u.createLink(id);
      await u.setEnabled(false);
      expect(await u.revokeLink(id), CoverageRequestOutcome.ok);
      expect(bodyOf(to('/v1/share').last)['action'], 'revoke');
      expect(u.linkOf(id), isNull);
      expect(u.tripIdOf(id), isNotNull);
      expect((await uploader()).linkOf(id), isNull);
    });

    test('a failed take down keeps the link', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive();
      await u.uploadTrip(id);
      await u.createLink(id);
      failure = const SocketException('no route');
      expect(await u.revokeLink(id), CoverageRequestOutcome.offline);
      expect(u.linkOf(id), isNotNull);
    });

    test(
      'erasing forgets links and the leaderboard, keeps drive ids',
      () async {
        final u = await uploader();
        await u.setEnabled(true);
        final id = await drive();
        await u.uploadTrip(id);
        await u.createLink(id);
        await u.joinBoard('Hilltop');
        final tripId = u.tripIdOf(id);
        expect(await u.eraseUploads(), 3);
        expect(u.linkOf(id), isNull);
        expect(u.boardJoined, isFalse);
        expect(u.tripIdOf(id), tripId);
        final again = await uploader();
        expect(again.linkOf(id), isNull);
        expect(again.boardJoined, isFalse);
      },
    );
  });

  group('the card', () {
    late BastionDriveLog log;
    late List<(Uri, SignedCoverageRequest)> sent;
    CoverageResponse Function(Uri url)? answer;

    setUp(() async {
      log = BastionDriveLog();
      await log.load(useDatabase: false);
      sent = [];
      answer = null;
    });

    Future<BastionCoverageUpload> uploader() async {
      final u = BastionCoverageUpload(
        log: log,
        vault: MemoryCoverageKeyVault(),
        cellOf: cellOf,
        clock: () => now,
        random: Random(3),
        transport: (url, request) async {
          sent.add((url, request));
          final custom = answer?.call(url);
          if (custom != null) return custom;
          return switch (url.path) {
            '/v1/reports' => (
              status: 200,
              body: '{"stored":${request.cells},"tests":${request.tests}}',
            ),
            '/v1/share' when bodyOf(request)['action'] == 'create' => (
              status: 200,
              body: jsonEncode({
                'token': 'TOKENtokenTOKENtoken01',
                'url':
                    'https://coverage.meshmayhem.org/t/TOKENtokenTOKENtoken01',
              }),
            ),
            _ => (status: 200, body: '{}'),
          };
        },
      );
      await u.load();
      await u.setEnabled(true);
      return u;
    }

    Future<DriveTrip> drive() => log.importTrip(
      name: 'Test drive',
      started: start,
      points: const [],
      samples: [for (var c = 0; c < 7; c++) reading(c, minutes: c)],
      tests: [txTest(3, minutes: 3), txTest(0)],
    );

    Future<void> pump(
      WidgetTester tester,
      BastionCoverageUpload u,
      DriveTrip trip,
    ) async {
      tester.view.physicalSize = const Size(1080, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: DriveCoverageCard(trip: trip, upload: u),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('shows tests ready and those left out', (tester) async {
      final u = (await tester.runAsync(uploader))!;
      final trip = (await tester.runAsync(drive))!;
      await pump(tester, u, trip);
      expect(find.text('1 transmit test ready to send.'), findsOneWidget);
      expect(
        find.text('1 transmit test at the start or end is left out.'),
        findsOneWidget,
      );
    });

    testWidgets('joins the leaderboard under a handle, then says if taken', (
      tester,
    ) async {
      final u = (await tester.runAsync(uploader))!;
      final trip = (await tester.runAsync(drive))!;
      await pump(tester, u, trip);
      expect(find.text('Off. Your uploads are not ranked.'), findsOneWidget);
      expect(find.textContaining("Don't use your real name"), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('coverage-board-handle')),
        'Hilltop',
      );
      await tester.tap(find.byKey(const ValueKey('coverage-board')));
      await settle(tester);
      expect(bodyOf(sent.single.$2)['handle'], 'Hilltop');
      expect(find.text('On. Listed as Hilltop.'), findsOneWidget);
      expect(find.text('You are on the leaderboard.'), findsOneWidget);

      answer = (url) => (status: 409, body: '{}');
      await tester.enterText(
        find.byKey(const ValueKey('coverage-board-handle')),
        'Ridge',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('coverage-board-save')));
      await settle(tester);
      expect(
        find.text('That handle is taken. Pick another one.'),
        findsOneWidget,
      );
      expect(u.boardHandle, 'Hilltop');
    });

    testWidgets('makes, copies and takes down a link to the drive', (
      tester,
    ) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      final u = (await tester.runAsync(uploader))!;
      final trip = (await tester.runAsync(drive))!;
      await pump(tester, u, trip);
      expect(find.byKey(const ValueKey('coverage-link-make')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('coverage-upload')));
      await settle(tester);
      expect(
        find.textContaining('Transmit test results kept for 1 area.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('coverage-link-make')));
      await settle(tester);
      expect(
        find.text('https://coverage.meshmayhem.org/t/TOKENtokenTOKENtoken01'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('coverage-link-copy')));
      await tester.pumpAndSettle();
      expect(
        copied,
        'https://coverage.meshmayhem.org/t/TOKENtokenTOKENtoken01',
      );

      await tester.tap(find.byKey(const ValueKey('coverage-link-revoke')));
      await tester.pumpAndSettle();
      expect(find.text('Take this link down?'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('coverage-link-revoke-confirm')),
      );
      await settle(tester);
      expect(bodyOf(sent.last.$2)['action'], 'revoke');
      expect(find.text('Link taken down.'), findsOneWidget);
      expect(find.byKey(const ValueKey('coverage-link-make')), findsOneWidget);
    });

    testWidgets('a link stays removable with sharing off', (tester) async {
      final u = (await tester.runAsync(uploader))!;
      final trip = (await tester.runAsync(drive))!;
      await tester.runAsync(() async {
        await u.uploadTrip(trip.id);
        await u.createLink(trip.id);
        await u.setEnabled(false);
      });
      await pump(tester, u, trip);
      expect(
        find.byKey(const ValueKey('coverage-link-revoke')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('coverage-board')), findsNothing);
    });
  });
}
