import 'dart:convert';

import 'package:bastion/services/bastion_coverage_gaps.dart';
import 'package:bastion/services/bastion_coverage_grid.dart';
import 'package:bastion/services/bastion_drive_export.dart';
import 'package:bastion/services/bastion_drive_log.dart';
import 'package:bastion/services/bastion_relay_stats.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

final t0 = DateTime.utc(2026, 12, 17, 15);

DriveSample sample({
  int trip = 1,
  DateTime? at,
  double lat = 35.0,
  double lon = -80.8,
  int from = 0x11,
  HopClass hops = HopClass.direct,
  double? snr = -5,
  int? relay,
}) => DriveSample(
  trip: trip,
  time: at ?? t0,
  latitude: lat,
  longitude: lon,
  from: from,
  hops: hops,
  snr: snr,
  relayByte: relay,
);

DriveTest test0({
  int trip = 1,
  DateTime? at,
  double lat = 35.0,
  DriveTestOutcome outcome = DriveTestOutcome.heard,
}) => DriveTest(
  trip: trip,
  time: at ?? t0,
  latitude: lat,
  longitude: -80.8,
  kind: DriveTestKind.transmit,
  outcome: outcome,
);

void main() {
  setUp(
    () => SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty(),
  );

  group('test squares', () {
    test('the newest test in a square decides how it is drawn', () {
      final cells = BastionTestGrid.build([
        test0(outcome: DriveTestOutcome.notHeard),
        test0(at: t0.add(const Duration(minutes: 1))),
        // Another square, about 2 km north, never heard.
        test0(lat: 35.02, outcome: DriveTestOutcome.notHeard),
      ]);
      expect(cells, hasLength(2));
      final here = cells.firstWhere((c) => c.south < 35.01);
      expect((here.reached, here.missed, here.latestReached), (1, 1, true));
      final north = cells.firstWhere((c) => c.south > 35.01);
      expect(north.latestReached, isFalse);
    });

    test('a relayed answer still counts as heard', () {
      final cells = BastionTestGrid.build([
        test0(outcome: DriveTestOutcome.relayed),
      ]);
      expect(cells.single.latestReached, isTrue);
    });

    test('only the trips asked for', () {
      expect(BastionTestGrid.build([test0(trip: 2)], trips: {1}), isEmpty);
    });
  });

  group('gaps', () {
    test('the squares around mapped ones are gaps, nearest first', () {
      final gaps = BastionCoverageGaps.find(
        samples: [sample()],
        latitude: 35.0,
        longitude: -80.8,
        now: t0,
      );
      expect(gaps, hasLength(8));
      expect(gaps.every((g) => g.kind == CoverageGapKind.unmapped), isTrue);
      for (var i = 1; i < gaps.length; i++) {
        expect(gaps[i].meters, greaterThanOrEqualTo(gaps[i - 1].meters));
      }
    });

    test('relayed readings and readings with no signal map nothing', () {
      final gaps = BastionCoverageGaps.find(
        samples: [
          sample(hops: HopClass.relayed),
          sample(snr: null),
        ],
        latitude: 35.0,
        longitude: -80.8,
        now: t0,
      );
      expect(gaps, isEmpty);
    });

    test('a test maps its square too', () {
      final gaps = BastionCoverageGaps.find(
        samples: const [],
        tests: [test0(outcome: DriveTestOutcome.notHeard)],
        latitude: 35.0,
        longitude: -80.8,
        now: t0,
      );
      expect(gaps, hasLength(8));
    });

    test('a square not driven for 30 days is a gap again', () {
      final gaps = BastionCoverageGaps.find(
        samples: [sample(at: t0.subtract(const Duration(days: 31)))],
        latitude: 35.0,
        longitude: -80.8,
        now: t0,
      );
      final stale = gaps.where((g) => g.kind == CoverageGapKind.stale);
      expect(stale, hasLength(1));
      expect(stale.single.lastSeen, t0.subtract(const Duration(days: 31)));
    });

    test('gaps further than the radius are left out', () {
      final gaps = BastionCoverageGaps.find(
        samples: [sample(lat: 35.1)],
        latitude: 35.0,
        longitude: -80.8,
        now: t0,
      );
      expect(gaps, isEmpty);
    });

    test('the nearest gap has a bearing', () {
      // Mapped square to the north: the nearest gaps are north too.
      final gaps = BastionCoverageGaps.find(
        samples: [sample(lat: 35.01)],
        latitude: 35.0,
        longitude: -80.8,
        now: t0,
      );
      final b = gaps.first.bearing;
      expect(b < 45 || b > 315, isTrue, reason: 'bearing $b');
    });
  });

  group('relays', () {
    test('a node heard directly whose number ends in the hint is named', () {
      final stats = BastionRelayStats.build(
        [
          sample(from: 0xa1b2c3d4),
          sample(from: 0x99, hops: HopClass.relayed, relay: 0xd4, snr: -2),
          sample(from: 0x98, hops: HopClass.relayed, relay: 0xd4, snr: -6),
          sample(from: 0x97, hops: HopClass.relayed, relay: 0x3f),
        ],
        knownNodes: [0x1000003f, 0x2000003f],
      );
      expect(stats.first.relayByte, 0xd4);
      expect(stats.first.packets, 2);
      expect(stats.first.candidates, [0xa1b2c3d4]);
      expect(stats.first.certain, isTrue);
      expect(stats.first.meanSnr, -4);
      expect(stats.first.bestSnr, -2);
      final other = stats.last;
      expect(other.candidates, [0x1000003f, 0x2000003f]);
      expect(other.certain, isFalse);
    });

    test('an unknown relayer has no candidates', () {
      final stats = BastionRelayStats.build([
        sample(hops: HopClass.relayed, relay: 0x05),
      ]);
      expect(stats.single.candidates, isEmpty);
    });

    test('packets with no relay hint are skipped', () {
      expect(
        BastionRelayStats.build([sample(hops: HopClass.relayed)]),
        isEmpty,
      );
    });
  });

  group('new ground', () {
    test('summary counts new squares on a drive', () async {
      final log = BastionDriveLog();
      await log.load(useDatabase: false);
      await log.importTrip(
        name: 'Earlier',
        started: t0.subtract(const Duration(days: 2)),
        points: const [],
        samples: [sample(at: t0.subtract(const Duration(days: 2)))],
      );
      final later = await log.importTrip(
        name: 'Later',
        started: t0,
        points: const [],
        samples: [
          sample(at: t0.add(const Duration(minutes: 1))),
          sample(lat: 35.02, at: t0.add(const Duration(minutes: 2))),
          sample(lat: 35.04, hops: HopClass.relayed),
        ],
      );
      final s = log.summary(later.id);
      expect(s.squares, 2);
      expect(s.newSquares, 1);
    });
  });

  group('drive file', () {
    Future<(BastionDriveLog, DriveTrip)> withTests() async {
      final log = BastionDriveLog();
      await log.load(useDatabase: false);
      final trip = await log.importTrip(
        name: 'Tested',
        started: t0,
        points: const [],
        samples: [sample()],
        tests: [
          test0(),
          test0(lat: 35.01, outcome: DriveTestOutcome.notHeard),
        ],
      );
      return (log, trip);
    }

    test('tests go out in the drive file and come back in', () async {
      final (log, trip) = await withTests();
      final text = DriveExport.of(log, trip, trimMeters: 0).driveFile(now: t0);
      final file = DriveFile.parse(text);
      expect(file.tests.map((t) => t.outcome), [
        DriveTestOutcome.heard,
        DriveTestOutcome.notHeard,
      ]);
      final again = await log.importTrip(
        name: file.name,
        started: file.started,
        points: file.points,
        samples: file.samples,
        tests: file.tests,
      );
      expect(log.testsOf(trip: again.id), hasLength(2));
    });

    test('a drive file from before tests were kept still reads', () async {
      final (log, trip) = await withTests();
      final json =
          jsonDecode(DriveExport.of(log, trip, trimMeters: 0).driveFile())
                as Map<String, Object?>
            ..remove('tests');
      expect(DriveFile.parse(jsonEncode(json)).tests, isEmpty);
    });

    test('a damaged test is refused', () async {
      final (log, trip) = await withTests();
      final json =
          jsonDecode(DriveExport.of(log, trip, trimMeters: 0).driveFile())
              as Map<String, Object?>;
      (json['tests']! as List).add({'kind': 'nonsense'});
      expect(
        () => DriveFile.parse(jsonEncode(json)),
        throwsA(isA<FormatException>()),
      );
    });

    test('GeoJSON has the tests as points', () async {
      final (log, trip) = await withTests();
      final json =
          jsonDecode(DriveExport.of(log, trip, trimMeters: 0).geojson())
              as Map<String, Object?>;
      final tests = [
        for (final f in json['features']! as List)
          if ((f as Map)['properties']['kind'] == 'test') f,
      ];
      expect(tests, hasLength(2));
      expect(tests.last['properties']['outcome'], 'notHeard');
    });

    test('trimming leaves out tests near the ends too', () async {
      final (log, trip) = await withTests();
      final trimmed = DriveExport.of(log, trip);
      // Both readings and the first test sit on the only reading.
      expect(trimmed.tests.map((t) => t.latitude), [35.01]);
    });
  });
}
