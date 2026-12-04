import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:bastion/services/bastion_coverage_share.dart';
import 'package:bastion/services/bastion_coverage_upload.dart';
import 'package:bastion/services/bastion_drive_log.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

final now = DateTime.utc(2026, 11, 22, 15);
final start = DateTime.utc(2026, 11, 22, 10, 16);

/// A fake grid: one cell per 0.02 degrees of longitude, named c0, c1, ...
String cellOf(double lat, double lon) => 'c${((lon + 80.8) / 0.02).round()}';

/// A reading in cell c[cell], [minutes] after [start].
DriveSample reading(
  int cell, {
  int minutes = 0,
  int from = 0xa1b2c3d4,
  double? snr = 5.25,
  int? rssi = -92,
  HopClass hops = HopClass.direct,
  DateTime? at,
}) => DriveSample(
  trip: 1,
  time: at ?? start.add(Duration(minutes: minutes)),
  latitude: 35.2,
  longitude: -80.8 + cell * 0.02,
  from: from,
  hops: hops,
  snr: snr,
  rssi: rssi,
);

DrivePoint point(int cell, {int minutes = 0}) => DrivePoint(
  trip: 1,
  time: start.add(Duration(minutes: minutes)),
  latitude: 35.2,
  longitude: -80.8 + cell * 0.02,
);

CoverageDraft draft(List<DriveSample> samples, {List<DrivePoint> points = const []}) =>
    buildCoverageDraft(samples: samples, points: points, cellOf: cellOf, now: now);

Future<SimpleKeyPair> keys() => Ed25519().newKeyPairFromSeed(List.generate(32, (i) => i));

Future<bool> verifies(String key, String sig, List<int> data) => Ed25519().verify(
  data,
  signature: Signature(base64Decode(sig), publicKey: SimplePublicKey(base64Decode(key), type: KeyPairType.ed25519)),
);

void main() {
  setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

  group('buckets and IDs', () {
    test('a time falls in its quarter hour, in UTC', () {
      expect(coverageBucketStart(DateTime.utc(2026, 11, 22, 10, 29, 59)), DateTime.utc(2026, 11, 22, 10, 15));
      expect(coverageBucketStart(DateTime.utc(2026, 11, 22, 10, 30)), DateTime.utc(2026, 11, 22, 10, 30));
    });

    test('a node number is 8 hex digits', () {
      expect(coverageNodeId(0xbeef), '0000beef');
      expect(coverageNodeId(0xa1b2c3d4), 'a1b2c3d4');
    });
  });

  group('trimming', () {
    test('holds the first and last two distinct cells', () {
      expect(coverageHeldCells(['a', 'a', 'b', 'c', 'd', 'd', 'e', 'f']), {'a', 'b', 'e', 'f'});
    });

    test('holds a short path entirely', () {
      expect(coverageHeldCells(['a', 'b', 'a', 'c']), {'a', 'b', 'c'});
      expect(coverageHeldCells(<String>[]), isEmpty);
    });

    test('a drive that ends where it began holds that place once', () {
      expect(coverageHeldCells(['a', 'b', 'c', 'd', 'b', 'a']), {'a', 'b'});
    });
  });

  group('draft', () {
    test('leaves both ends of the drive out', () {
      final d = draft([for (var c = 0; c < 6; c++) reading(c, minutes: c)]);
      expect(d.samples.map((s) => s.cell), ['c2', 'c3']);
      expect(d.trimmed, 4);
    });

    test('the trail sets the ends even where nothing was heard', () {
      // Heard only in c2 to c5, but the phone started in c0 and ended in c7.
      final d = draft(
        [for (var c = 2; c < 6; c++) reading(c, minutes: c)],
        points: [for (var c = 0; c < 8; c++) point(c, minutes: c)],
      );
      expect(d.samples.map((s) => s.cell), ['c2', 'c3', 'c4', 'c5']);
      expect(d.trimmed, 0);
    });

    test('a drive of four cells or fewer sends nothing', () {
      final d = draft([for (var c = 0; c < 4; c++) reading(c, minutes: c)]);
      expect(d.isEmpty, isTrue);
      expect(d.trimmed, 4);
    });

    test('counts only packets heard straight from the sender', () {
      final d = draft([
        reading(0), reading(1, minutes: 1),
        reading(2, minutes: 2),
        reading(2, minutes: 3, hops: HopClass.relayed),
        reading(2, minutes: 4, hops: HopClass.unknown),
        reading(3, minutes: 5), reading(4, minutes: 6),
      ]);
      expect(d.samples.single.count, 1);
      expect(d.notDirect, 2);
    });

    test('leaves out readings without usable signal values', () {
      final d = draft([
        reading(0), reading(1, minutes: 1),
        reading(2, minutes: 2, snr: null),
        reading(2, minutes: 2, rssi: null),
        reading(2, minutes: 2, rssi: 0),
        reading(2, minutes: 2, snr: 45),
        reading(2, minutes: 2),
        reading(3, minutes: 5), reading(4, minutes: 6),
      ]);
      expect(d.noSignal, 4);
      expect(d.samples.single.count, 1);
    });

    test('groups by cell and quarter hour and keeps the best signal', () {
      final d = draft([
        reading(0), reading(1, minutes: 1),
        reading(2, minutes: 2, snr: -3, rssi: -110),
        reading(2, minutes: 3, snr: 7, rssi: -95, from: 0xbeef),
        reading(2, minutes: 4, snr: 5.254, rssi: -90),
        reading(2, minutes: 20),
        reading(3, minutes: 21), reading(4, minutes: 22),
      ]);
      expect(d.samples, hasLength(2));
      expect(d.cells, 1);
      final first = d.samples.first;
      expect(first.bucket, DateTime.utc(2026, 11, 22, 10, 15));
      expect(first.toCell(), {
        'cell': 'c2',
        'time': '2026-11-22T10:15:00.000Z',
        'count': 3,
        'best_snr': 7.0,
        'best_rssi': -90,
        'repeaters': [
          {'id': 'a1b2c3d4', 'snr': 5.25},
          {'id': '0000beef', 'snr': 7.0},
        ],
      });
      expect(d.samples.last.bucket, DateTime.utc(2026, 11, 22, 10, 30));
    });

    test('leaves out readings the map no longer takes', () {
      final old = now.subtract(const Duration(days: 31));
      final d = draft([
        reading(0, at: old), reading(1, at: old.add(const Duration(minutes: 1))),
        reading(2, at: old.add(const Duration(minutes: 2))),
        reading(3, at: old.add(const Duration(minutes: 3))), reading(4, at: old.add(const Duration(minutes: 4))),
      ]);
      expect(d.isEmpty, isTrue);
      expect(d.tooOld, 5);
    });

    test('never carries coordinates', () {
      final d = draft([for (var c = 0; c < 6; c++) reading(c, minutes: c)]);
      final text = jsonEncode([for (final s in d.samples) s.toCell()]);
      expect(text, isNot(contains('35.2')));
      expect(text, isNot(contains('80.')));
    });
  });

  group('signing', () {
    final cell = <String, Object?>{
      'cell': '8844daa663fffff',
      'time': '2026-11-22T10:15:00.000Z',
      'count': 3,
      'best_snr': 7.0,
      'best_rssi': -92,
      'repeaters': [
        {'id': 'a1b2c3d4', 'snr': 5.25},
        {'id': '0000beef', 'snr': 7.0},
      ],
    };

    test('signs the same bytes the map checks', () {
      // Produced by the map server's own canonical JSON for this observation.
      expect(
        utf8.decode(coverageSigningInput({...cell, 'sig': 'x'})),
        'notoryx-coverage-signed/1\n'
        '{"best_rssi":-92,"best_snr":7,"cell":"8844daa663fffff","count":3,'
        '"repeaters":[{"id":"0000beef","snr":7},{"id":"a1b2c3d4","snr":5.25}],'
        '"time":"2026-11-22T10:15:00.000Z"}',
      );
    });

    test('every observation and the whole report verify', () async {
      final d = draft([for (var c = 0; c < 7; c++) reading(c, minutes: c)]);
      final request = (await signCoverageReports(d.samples, await keys(), created: now, mapperName: ' Sam ')).single;
      expect(await verifies(request.key, request.signature, utf8.encode(request.body)), isTrue);
      final report = jsonDecode(request.body) as Map<String, dynamic>;
      expect(report['format'], 'notoryx-coverage-hex/1');
      expect(report['network'], 'meshtastic');
      expect(report['resolution'], 8);
      expect(report['key'], request.key);
      expect(report['mapper'], 'Sam');
      expect(report.containsKey('repeaters'), isFalse);
      expect(request.cells, 3);
      for (final c in report['cells'] as List) {
        final m = Map<String, Object?>.from(c as Map);
        expect(await verifies(request.key, m['sig']! as String, coverageSigningInput(m)), isTrue);
      }
      expect(request.headers, {'X-Notoryx-Key': request.key, 'X-Notoryx-Signature': request.signature});
    });

    test('leaves the mapper name out when there is none', () async {
      final d = draft([for (var c = 0; c < 5; c++) reading(c, minutes: c)]);
      final request = (await signCoverageReports(d.samples, await keys(), created: now, mapperName: '  ')).single;
      expect((jsonDecode(request.body) as Map).containsKey('mapper'), isFalse);
    });

    test('splits a long drive into several reports', () async {
      final d = draft([for (var c = 0; c < 9; c++) reading(c, minutes: c)]);
      final requests = await signCoverageReports(d.samples, await keys(), created: now, perReport: 2);
      expect(requests.map((r) => r.cells), [2, 2, 1]);
    });

    test('an erase request names the key and time and verifies', () async {
      final request = await signCoverageErase(await keys(), now: now);
      expect(jsonDecode(request.body), {
        'format': 'notoryx-coverage-erase/1',
        'key': request.key,
        'time': '2026-11-22T15:00:00.000Z',
      });
      expect(await verifies(request.key, request.signature, utf8.encode(request.body)), isTrue);
    });
  });

  group('uploading', () {
    late BastionDriveLog log;
    late MemoryCoverageKeyVault vault;
    late List<(Uri, SignedCoverageRequest)> sent;
    CoverageResponse Function(Uri url)? answer;
    Object? failure;

    Future<BastionCoverageUpload> uploader() async {
      final u = BastionCoverageUpload(
        log: log,
        vault: vault,
        cellOf: cellOf,
        clock: () => now,
        random: Random(7),
        transport: (url, request) async {
          if (failure != null) throw failure!;
          sent.add((url, request));
          return answer?.call(url) ?? (status: 200, body: '{"stored":${request.cells},"rejected":{},"repeaters":0}');
        },
      );
      await u.load();
      return u;
    }

    Future<int> drive({int cells = 7}) async => (await log.importTrip(
      name: 'Test drive',
      started: start,
      points: const [],
      samples: [for (var c = 0; c < cells; c++) reading(c, minutes: c)],
    )).id;

    setUp(() async {
      log = BastionDriveLog();
      await log.load(useDatabase: false);
      vault = MemoryCoverageKeyVault();
      sent = [];
      answer = null;
      failure = null;
    });

    test('is off until switched on, and sends nothing while off', () async {
      final u = await uploader();
      final id = await drive();
      expect(u.enabled, isFalse);
      expect((await u.uploadTrip(id)).problem, CoverageUploadProblem.sharingOff);
      expect(sent, isEmpty);
      expect(vault.seed, isNull);
    });

    test('sends a finished drive and remembers it', () async {
      final u = await uploader();
      await u.setEnabled(true);
      await u.setMapperName('Sam');
      final id = await drive();
      final result = await u.uploadTrip(id);
      expect(result.ok, isTrue);
      expect(result.stored, 3);
      expect(result.draft!.trimmed, 4);
      expect(sent.single.$1, Uri.parse('https://coverage.meshmayhem.org/v1/reports'));
      expect(jsonDecode(sent.single.$2.body)['mapper'], 'Sam');
      expect(u.uploadOf(id)!.stored, 3);
      expect(u.busy, isFalse);

      final again = await uploader();
      expect(again.enabled, isTrue);
      expect(again.mapperName, 'Sam');
      expect(again.uploadOf(id)!.time, now);
    });

    test('keeps one key across uploads and restarts', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive();
      await u.uploadTrip(id);
      await (await uploader()).uploadTrip(id);
      expect(vault.seed, hasLength(32));
      expect(sent[0].$2.key, sent[1].$2.key);
    });

    test('refuses a drive that is still recording, or missing', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final running = await log.start(0x1234abcd, now: now);
      expect((await u.uploadTrip(running.id)).problem, CoverageUploadProblem.stillRunning);
      expect((await u.uploadTrip(999)).problem, CoverageUploadProblem.noSuchDrive);
      expect(sent, isEmpty);
    });

    test('says when a drive has nothing to send', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final result = await u.uploadTrip(await drive(cells: 3));
      expect(result.problem, CoverageUploadProblem.nothingToSend);
      expect(result.draft!.trimmed, 3);
      expect(sent, isEmpty);
    });

    test('reports being offline and a refusal without marking the drive sent', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive();
      failure = const SocketException('no route');
      expect((await u.uploadTrip(id)).problem, CoverageUploadProblem.offline);
      failure = null;
      answer = (_) => (status: 429, body: '{"error":"too many uploads"}');
      final refused = await u.uploadTrip(id);
      expect(refused.problem, CoverageUploadProblem.refused);
      expect(refused.status, 429);
      expect(u.uploadOf(id), isNull);
      expect(u.busy, isFalse);
    });

    test('counts what the map turned down', () async {
      final u = await uploader();
      await u.setEnabled(true);
      answer = (_) => (status: 200, body: '{"stored":2,"rejected":{"tooOld":1},"repeaters":0}');
      final result = await u.uploadTrip(await drive());
      expect(result.stored, 2);
      expect(result.rejected, 1);
    });

    test('erases with the same key, even with sharing off', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive();
      await u.uploadTrip(id);
      await u.setEnabled(false);
      answer = (_) => (status: 200, body: '{"erased":3}');
      expect(await u.eraseUploads(), 3);
      expect(sent.last.$1, Uri.parse('https://coverage.meshmayhem.org/v1/erase'));
      expect(sent.last.$2.key, sent.first.$2.key);
      expect(u.uploadOf(id), isNull);
    });

    test('an erase that fails keeps the sent marks', () async {
      final u = await uploader();
      await u.setEnabled(true);
      final id = await drive();
      await u.uploadTrip(id);
      answer = (_) => (status: 401, body: '{"error":"signature does not verify"}');
      expect(await u.eraseUploads(), isNull);
      failure = const SocketException('no route');
      expect(await u.eraseUploads(), isNull);
      expect(u.uploadOf(id), isNotNull);
    });

    test('cleans and shortens the mapper name', () async {
      final u = await uploader();
      await u.setMapperName('  <b>Sam</b>\u0007  ');
      expect(u.mapperName, 'bSam/b');
      await u.setMapperName('x' * 50);
      expect(u.mapperName, hasLength(32));
    });
  });
}
