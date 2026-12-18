/// Turns drives into the hexagon reports the NOTORYX coverage map takes.
///
/// A report says "this phone heard the mesh in this hexagon during this
/// quarter hour". It never carries coordinates, a route or message text.
/// Nothing here talks to the network: see `bastion_coverage_upload.dart`.
library;

import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import 'bastion_drive_log.dart';

/// H3 resolution of a coverage hexagon: about 0.9 km across, coarse
/// enough that a cell doesn't give away a street.
const coverageResolution = 8;

/// Readings are grouped into buckets this long.
const coverageBucket = Duration(minutes: 15);

/// How many hexagons are left off each end of a drive, so the places a
/// drive starts and ends (often home or work) stay off the map.
const coverageTrimCells = 2;

/// The map refuses readings older than this.
const coverageMaxAge = Duration(days: 30);

/// The most hexagons sent in one request. The map's own limit is 1,000.
const coverageCellsPerReport = 500;

const coverageUploadFormat = 'notoryx-coverage-hex/1';
const coverageSignedFormat = 'notoryx-coverage-signed/1';
const coverageEraseFormat = 'notoryx-coverage-erase/1';
const coverageBoardFormat = 'notoryx-coverage-board/1';
const coverageShareFormat = 'notoryx-coverage-share/1';

/// The most transmit test entries sent in one request; the map's limit.
const coverageTestsPerReport = 1000;

/// The map takes at most this many tests in one entry.
const coverageTestsPerEntry = 1000;

/// What the map takes as a drive id.
final coverageTripIdPattern = RegExp(r'^[A-Za-z0-9_-]{16,43}$');

/// A new random drive id: 16 random bytes, URL safe base64 without
/// padding (22 characters). It says nothing about the drive or the phone.
String newCoverageTripId(Random random) => base64Url
    .encode(List.generate(16, (_) => random.nextInt(256)))
    .replaceAll('=', '');

/// Tells the map which mesh a report is from, so the networks stay apart.
const coverageNetwork = 'meshtastic';

/// Finds the hexagon a position falls in.
typedef CoverageCellOf = String Function(double latitude, double longitude);

/// The start of the bucket [time] falls in, in UTC.
DateTime coverageBucketStart(DateTime time) {
  final utc = time.toUtc();
  final minutes = utc.minute - utc.minute % coverageBucket.inMinutes;
  return DateTime.utc(utc.year, utc.month, utc.day, utc.hour, minutes);
}

/// A Meshtastic node number the way the map stores it: 8 hex digits.
String coverageNodeId(int nodeNum) =>
    (nodeNum & 0xffffffff).toRadixString(16).padLeft(8, '0');

/// Everything heard directly in one hexagon during one bucket.
class CoverageHexSample {
  CoverageHexSample({required this.cell, required this.bucket});

  final String cell;
  final DateTime bucket;
  int count = 0;
  double bestSnr = double.negativeInfinity;
  int bestRssi = -999;

  /// Nodes heard directly here, by [coverageNodeId], strongest SNR kept.
  final nodes = <String, double>{};

  void add(double snr, int rssi, String node) {
    count++;
    if (snr > bestSnr) bestSnr = snr;
    if (rssi > bestRssi) bestRssi = rssi;
    final previous = nodes[node];
    if (previous == null || snr > previous) nodes[node] = snr;
  }

  /// The observation as it is signed and sent.
  Map<String, Object?> toCell() => {
    'cell': cell,
    'time': bucket.toIso8601String(),
    'count': count,
    'best_snr': _round2(bestSnr),
    'best_rssi': bestRssi,
    'repeaters': [
      for (final e in nodes.entries) {'id': e.key, 'snr': _round2(e.value)},
    ],
  };
}

double _round2(double v) => (v * 100).roundToDouble() / 100;

/// Transmit tests sent from one hexagon during one bucket.
class CoverageTestSample {
  CoverageTestSample({required this.cell, required this.bucket});

  final String cell;
  final DateTime bucket;

  /// Tests a nearby node passed on.
  int reached = 0;

  /// Tests nobody passed on.
  int missed = 0;

  int get total => reached + missed;

  /// The entry as it is sent.
  Map<String, Object?> toJson() => {
    'cell': cell,
    'time': bucket.toIso8601String(),
    'reached': reached,
    'missed': missed,
  };
}

/// What a drive comes to once it is cut down for the map.
@immutable
class CoverageDraft {
  const CoverageDraft({
    required this.samples,
    this.trimmed = 0,
    this.notDirect = 0,
    this.noSignal = 0,
    this.tooOld = 0,
    this.tests = const [],
    this.testsTrimmed = 0,
  });

  /// The hexagon readings that may be sent, oldest first.
  final List<CoverageHexSample> samples;

  /// Transmit test counts that may be sent, oldest first.
  final List<CoverageTestSample> tests;

  /// Transmit tests left out because they sit at the start or end of the
  /// drive.
  final int testsTrimmed;

  /// Readings left out because they sit at the start or end of the drive.
  final int trimmed;

  /// Readings left out because another node passed the packet on, so it
  /// says nothing sure about coverage where the phone was.
  final int notDirect;

  /// Readings left out because the radio gave no usable signal values.
  final int noSignal;

  /// Readings left out because the map no longer takes them.
  final int tooOld;

  bool get isEmpty => samples.isEmpty && tests.isEmpty;

  /// Separate hexagons in [samples].
  int get cells => samples.map((s) => s.cell).toSet().length;

  /// Transmit tests in [tests].
  int get testCount => tests.fold(0, (n, t) => n + t.total);
}

/// The hexagons at each end of a path: the first and last [trim] distinct
/// cells visited. A short path can be held back entirely.
Set<String> coverageHeldCells(
  Iterable<String> path, {
  int trim = coverageTrimCells,
}) {
  if (trim <= 0) return const {};
  final cells = path.toList();
  final held = <String>{};
  final first = <String>{};
  for (final c in cells) {
    if (first.length >= trim) break;
    first.add(c);
  }
  final last = <String>{};
  for (final c in cells.reversed) {
    if (last.length >= trim) break;
    last.add(c);
  }
  return held
    ..addAll(first)
    ..addAll(last);
}

/// Builds what may be sent for one drive.
///
/// Only packets heard straight from the sender count. [points] is where
/// the phone went; with [samples] and [tests] it gives the path whose ends
/// are trimmed. A reading without both SNR and RSSI is left out. Only
/// transmit tests are counted from [tests], and the trimmed ends hold
/// them back too, so home can't show on the tests layer either.
CoverageDraft buildCoverageDraft({
  required Iterable<DriveSample> samples,
  required Iterable<DrivePoint> points,
  required CoverageCellOf cellOf,
  required DateTime now,
  Iterable<DriveTest> tests = const [],
  int trim = coverageTrimCells,
}) {
  final readings = samples.toList()..sort((a, b) => a.time.compareTo(b.time));
  final sent = [
    for (final t in tests)
      if (t.kind == DriveTestKind.transmit) t,
  ]..sort((a, b) => a.time.compareTo(b.time));

  // The drive's path through the grid, in time order.
  final visits = <(DateTime, String)>[
    for (final p in points) (p.time, cellOf(p.latitude, p.longitude)),
    for (final s in readings) (s.time, cellOf(s.latitude, s.longitude)),
    for (final t in sent) (t.time, cellOf(t.latitude, t.longitude)),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  final held = coverageHeldCells(visits.map((v) => v.$2), trim: trim);

  final oldest = now.toUtc().subtract(coverageMaxAge);
  final byKey = <String, CoverageHexSample>{};
  var trimmed = 0, notDirect = 0, noSignal = 0, tooOld = 0;
  for (final s in readings) {
    if (s.hops != HopClass.direct) {
      notDirect++;
      continue;
    }
    final snr = s.snr, rssi = s.rssi;
    // The map's own limits; a radio that reports 0 has no reading.
    if (snr == null ||
        rssi == null ||
        !snr.isFinite ||
        snr < -40 ||
        snr > 30 ||
        rssi >= 0 ||
        rssi < -200) {
      noSignal++;
      continue;
    }
    final bucket = coverageBucketStart(s.time);
    if (bucket.isBefore(oldest)) {
      tooOld++;
      continue;
    }
    final cell = cellOf(s.latitude, s.longitude);
    if (held.contains(cell)) {
      trimmed++;
      continue;
    }
    byKey
        .putIfAbsent(
          '$cell@${bucket.toIso8601String()}',
          () => CoverageHexSample(cell: cell, bucket: bucket),
        )
        .add(snr, rssi, coverageNodeId(s.from));
  }
  final out = byKey.values.toList()
    ..sort((a, b) {
      final t = a.bucket.compareTo(b.bucket);
      return t != 0 ? t : a.cell.compareTo(b.cell);
    });

  final testsByKey = <String, CoverageTestSample>{};
  var testsTrimmed = 0;
  for (final t in sent) {
    final bucket = coverageBucketStart(t.time);
    // The map no longer takes it.
    if (bucket.isBefore(oldest)) continue;
    final cell = cellOf(t.latitude, t.longitude);
    if (held.contains(cell)) {
      testsTrimmed++;
      continue;
    }
    final entry = testsByKey.putIfAbsent(
      '$cell@${bucket.toIso8601String()}',
      () => CoverageTestSample(cell: cell, bucket: bucket),
    );
    if (entry.total >= coverageTestsPerEntry) continue;
    if (t.reached) {
      entry.reached++;
    } else {
      entry.missed++;
    }
  }
  final testsOut = testsByKey.values.toList()
    ..sort((a, b) {
      final t = a.bucket.compareTo(b.bucket);
      return t != 0 ? t : a.cell.compareTo(b.cell);
    });
  return CoverageDraft(
    samples: out,
    trimmed: trimmed,
    notDirect: notDirect,
    noSignal: noSignal,
    tooOld: tooOld,
    tests: testsOut,
    testsTrimmed: testsTrimmed,
  );
}

/// JSON with sorted keys and whole numbers written without a decimal
/// point, so the same observation gives the same bytes on every platform.
String coverageCanonical(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => '$k').toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${coverageCanonical(v[k])}').join(',')}}';
  }
  if (v is List) return '[${v.map(coverageCanonical).join(',')}]';
  if (v is double && v.isFinite && v == v.roundToDouble()) {
    return v.toInt().toString();
  }
  return jsonEncode(v);
}

/// Bytes signed for one observation: a domain tag, then the observation
/// without its signature, nodes sorted by ID.
Uint8List coverageSigningInput(Map<String, Object?> cell) {
  final copy = Map<String, Object?>.of(cell)..remove('sig');
  final nodes = copy['repeaters'];
  if (nodes is List) {
    copy['repeaters'] = [...nodes]
      ..sort((a, b) => '${(a as Map)['id']}'.compareTo('${(b as Map)['id']}'));
  }
  return Uint8List.fromList(
    utf8.encode('$coverageSignedFormat\n${coverageCanonical(copy)}'),
  );
}

/// One request ready to send: the exact bytes that were signed, and the
/// headers that carry the key and signature.
@immutable
class SignedCoverageRequest {
  const SignedCoverageRequest({
    required this.body,
    required this.key,
    required this.signature,
    this.cells = 0,
    this.tests = 0,
  });

  final String body;

  /// The coverage public key, base64.
  final String key;

  /// Signature over [body], base64.
  final String signature;

  /// Observations in [body].
  final int cells;

  /// Transmit test entries in [body].
  final int tests;

  Map<String, String> get headers => {
    'X-Notoryx-Key': key,
    'X-Notoryx-Signature': signature,
  };
}

Future<SignedCoverageRequest> _signBody(
  Map<String, Object?> json,
  SimpleKeyPair keys,
  String key, {
  int cells = 0,
  int tests = 0,
}) async {
  final body = jsonEncode(json);
  final sig = await Ed25519().sign(utf8.encode(body), keyPair: keys);
  return SignedCoverageRequest(
    body: body,
    key: key,
    signature: base64Encode(sig.bytes),
    cells: cells,
    tests: tests,
  );
}

/// Signs [samples] and [tests] as one or more reports of at most
/// [perReport] observations and [testsPerReport] test entries. Every
/// observation is signed, and so is each whole report, so nothing can be
/// added or changed on the way. [trip], the drive's random id, goes in
/// every report of the drive.
Future<List<SignedCoverageRequest>> signCoverageReports(
  List<CoverageHexSample> samples,
  SimpleKeyPair keys, {
  required DateTime created,
  String? mapperName,
  String? trip,
  List<CoverageTestSample> tests = const [],
  int perReport = coverageCellsPerReport,
  int testsPerReport = coverageTestsPerReport,
}) async {
  if (trip != null && !coverageTripIdPattern.hasMatch(trip)) {
    throw ArgumentError.value(trip, 'trip', 'not a coverage drive id');
  }
  final algo = Ed25519();
  final key = base64Encode((await keys.extractPublicKey()).bytes);
  final name = mapperName?.trim();
  final out = <SignedCoverageRequest>[];
  final reports = max(
    (samples.length / perReport).ceil(),
    (tests.length / testsPerReport).ceil(),
  );
  for (var r = 0; r < reports; r++) {
    final cells = <Map<String, Object?>>[];
    for (final s in samples.skip(r * perReport).take(perReport)) {
      final c = s.toCell();
      final sig = await algo.sign(coverageSigningInput(c), keyPair: keys);
      cells.add({...c, 'sig': base64Encode(sig.bytes)});
    }
    final chunk = [
      for (final t in tests.skip(r * testsPerReport).take(testsPerReport))
        t.toJson(),
    ];
    out.add(
      await _signBody(
        {
          'format': coverageUploadFormat,
          'network': coverageNetwork,
          'resolution': coverageResolution,
          'key': key,
          'created': created.toUtc().toIso8601String(),
          if (name != null && name.isNotEmpty) 'mapper': name,
          'trip': ?trip,
          'cells': cells,
          if (chunk.isNotEmpty) 'tests': chunk,
        },
        keys,
        key,
        cells: cells.length,
        tests: chunk.length,
      ),
    );
  }
  return out;
}

/// A signed request to erase everything this coverage key uploaded.
Future<SignedCoverageRequest> signCoverageErase(
  SimpleKeyPair keys, {
  required DateTime now,
}) async {
  final key = base64Encode((await keys.extractPublicKey()).bytes);
  return _signBody(
    {
      'format': coverageEraseFormat,
      'key': key,
      'time': now.toUtc().toIso8601String(),
    },
    keys,
    key,
  );
}

/// A signed request to join the leaderboard under [handle] (null for
/// "Unnamed mapper"), or to leave it when [join] is false.
Future<SignedCoverageRequest> signCoverageBoard(
  SimpleKeyPair keys, {
  required DateTime now,
  required bool join,
  String? handle,
}) async {
  final key = base64Encode((await keys.extractPublicKey()).bytes);
  final name = handle?.trim();
  return _signBody(
    {
      'format': coverageBoardFormat,
      'key': key,
      'time': now.toUtc().toIso8601String(),
      'join': join,
      if (join) 'handle': name == null || name.isEmpty ? null : name,
    },
    keys,
    key,
  );
}

/// What a drive link request asks for.
enum CoverageShareAction { create, revoke }

/// A signed request to make a link to the drive [trip] uploaded by this
/// key, or to take that link down.
Future<SignedCoverageRequest> signCoverageShare(
  SimpleKeyPair keys, {
  required DateTime now,
  required String trip,
  required CoverageShareAction action,
}) async {
  if (!coverageTripIdPattern.hasMatch(trip)) {
    throw ArgumentError.value(trip, 'trip', 'not a coverage drive id');
  }
  final key = base64Encode((await keys.extractPublicKey()).bytes);
  return _signBody(
    {
      'format': coverageShareFormat,
      'key': key,
      'time': now.toUtc().toIso8601String(),
      'trip': trip,
      'action': action.name,
    },
    keys,
    key,
  );
}
