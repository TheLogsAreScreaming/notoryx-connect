/// Sends drives to the NOTORYX coverage map, and erases them again.
///
/// Off until the user switches sharing on. Nothing is sent on its own:
/// each drive goes only when asked for.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:h3_flutter/h3_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'bastion_coverage_share.dart';
import 'bastion_drive_log.dart';

/// The public map. Reports go to `/v1/reports` under it.
const coverageMapUrl = 'https://coverage.meshmayhem.org';

/// One HTTP exchange with the map. Swapped out in tests.
typedef CoverageResponse = ({int status, String body});
typedef CoverageTransport =
    Future<CoverageResponse> Function(Uri url, SignedCoverageRequest request);

Future<CoverageResponse> _ioTransport(
  Uri url,
  SignedCoverageRequest request,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.postUrl(url);
    req.headers.contentType = ContentType.json;
    request.headers.forEach(req.headers.set);
    // The signature covers these exact bytes.
    req.add(utf8.encode(request.body));
    final res = await req.close().timeout(const Duration(seconds: 30));
    return (
      status: res.statusCode,
      body: await res.transform(utf8.decoder).join(),
    );
  } finally {
    client.close(force: true);
  }
}

/// Keeps the coverage key's 32-byte seed.
abstract interface class CoverageKeyVault {
  Future<List<int>?> read();
  Future<void> write(List<int> seed);
  Future<void> delete();
}

/// The phone's secure storage: Android Keystore or the Apple keychain.
class SecureCoverageKeyVault implements CoverageKeyVault {
  const SecureCoverageKeyVault();
  static const _name = 'bastion.coverage_key';
  static const _storage = FlutterSecureStorage();

  @override
  Future<List<int>?> read() async {
    final value = await _storage.read(key: _name);
    if (value == null) return null;
    try {
      final seed = base64Decode(value);
      return seed.length == 32 ? seed : null;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(List<int> seed) =>
      _storage.write(key: _name, value: base64Encode(seed));

  @override
  Future<void> delete() => _storage.delete(key: _name);
}

/// A [CoverageKeyVault] held in memory, for tests.
class MemoryCoverageKeyVault implements CoverageKeyVault {
  List<int>? seed;

  @override
  Future<List<int>?> read() async => seed;

  @override
  Future<void> write(List<int> seed) async => this.seed = List.of(seed);

  @override
  Future<void> delete() async => seed = null;
}

/// Uber's H3 grid, loaded on first use.
class H3CoverageCells {
  H3? _h3;

  String cellOf(double latitude, double longitude) => (_h3 ??=
          const H3Factory().load())
      .geoToCell(GeoCoord(lat: latitude, lon: longitude), coverageResolution)
      .toRadixString(16);
}

/// Why nothing was sent, or how an upload went wrong.
enum CoverageUploadProblem {
  /// Sharing is switched off.
  sharingOff,

  /// The drive is still recording.
  stillRunning,

  /// No such drive.
  noSuchDrive,

  /// Nothing in the drive may be sent: too short, nothing heard directly,
  /// or too old.
  nothingToSend,

  /// The map couldn't be reached.
  offline,

  /// The map refused the report or answered with an error.
  refused,
}

/// How sending one drive went.
@immutable
class CoverageUploadResult {
  const CoverageUploadResult({
    this.problem,
    this.stored = 0,
    this.rejected = 0,
    this.draft,
    this.status,
  });

  /// Null when every report was taken.
  final CoverageUploadProblem? problem;

  /// Hexagon readings the map stored.
  final int stored;

  /// Hexagon readings the map turned down.
  final int rejected;

  /// What the drive came to, with the counts of what was left out.
  final CoverageDraft? draft;

  /// The map's HTTP status when it refused.
  final int? status;

  bool get ok => problem == null;
}

/// When a drive was last sent.
@immutable
class CoverageUploadRecord {
  const CoverageUploadRecord({required this.time, required this.stored});
  final DateTime time;
  final int stored;

  Map<String, Object?> toJson() => {
    'time': time.toUtc().toIso8601String(),
    'stored': stored,
  };

  static CoverageUploadRecord? fromJson(Object? json) {
    if (json is! Map) return null;
    final time = DateTime.tryParse('${json['time']}');
    final stored = json['stored'];
    if (time == null || stored is! int) return null;
    return CoverageUploadRecord(time: time, stored: stored);
  }
}

/// Coverage sharing: the switch, the mapper name, the key, and sending
/// and erasing.
class BastionCoverageUpload extends ChangeNotifier {
  BastionCoverageUpload({
    BastionDriveLog? log,
    CoverageKeyVault? vault,
    CoverageTransport? transport,
    CoverageCellOf? cellOf,
    DateTime Function()? clock,
    Random? random,
    Uri? server,
  }) : _log = log,
       _vault = vault ?? const SecureCoverageKeyVault(),
       _transport = transport ?? _ioTransport,
       _cellOf = cellOf ?? H3CoverageCells().cellOf,
       _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure(),
       _server = server ?? Uri.parse(coverageMapUrl);

  static final instance = BastionCoverageUpload();

  static const enabledKey = 'bastion.coverage.share_enabled';
  static const mapperNameKey = 'bastion.coverage.mapper_name';
  static const uploadsKey = 'bastion.coverage.uploads';

  /// The map keeps at most this many characters of a mapper name.
  static const mapperNameLength = 32;

  final BastionDriveLog? _log;
  final CoverageKeyVault _vault;
  final CoverageTransport _transport;
  final CoverageCellOf _cellOf;
  final DateTime Function() _clock;
  final Random _random;
  final Uri _server;

  BastionDriveLog get _drives => _log ?? BastionDriveLog.instance;

  bool _enabled = false;
  String _mapperName = '';
  final _uploads = <int, CoverageUploadRecord>{};
  SimpleKeyPair? _keys;
  bool _busy = false;

  /// Whether the user switched sharing on. Off until they do.
  bool get enabled => _enabled;

  /// The name shown beside this phone's uploads on the members map.
  /// Empty means none.
  String get mapperName => _mapperName;

  /// Whether a send or erase is under way.
  bool get busy => _busy;

  /// When [trip] was last sent, or null if it never was.
  CoverageUploadRecord? uploadOf(int trip) => _uploads[trip];

  Future<void> load() async {
    final prefs = SharedPreferencesAsync();
    _enabled = await prefs.getBool(enabledKey) ?? false;
    _mapperName = await prefs.getString(mapperNameKey) ?? '';
    _uploads.clear();
    try {
      final saved = jsonDecode(await prefs.getString(uploadsKey) ?? '{}');
      if (saved is Map) {
        for (final e in saved.entries) {
          final id = int.tryParse('${e.key}');
          final record = CoverageUploadRecord.fromJson(e.value);
          if (id != null && record != null) _uploads[id] = record;
        }
      }
    } on FormatException {
      // A damaged list only loses the "sent" marks.
    }
    notifyListeners();
  }

  Future<void> setEnabled(bool on) async {
    _enabled = on;
    await SharedPreferencesAsync().setBool(enabledKey, on);
    notifyListeners();
  }

  Future<void> setMapperName(String name) async {
    final clean = name.replaceAll(RegExp(r'[\u0000-\u001f\u007f<>]'), '').trim();
    _mapperName = String.fromCharCodes(clean.runes.take(mapperNameLength));
    await SharedPreferencesAsync().setString(mapperNameKey, _mapperName);
    notifyListeners();
  }

  Future<void> _saveUploads() => SharedPreferencesAsync().setString(
    uploadsKey,
    jsonEncode({for (final e in _uploads.entries) '${e.key}': e.value.toJson()}),
  );

  /// The phone's coverage key, made on first use. It is used only for
  /// coverage and is not the radio's identity, so reports can't be tied
  /// to the radio.
  Future<SimpleKeyPair> _coverageKeys() async {
    final existing = _keys;
    if (existing != null) return existing;
    var seed = await _vault.read();
    if (seed == null) {
      seed = List.generate(32, (_) => _random.nextInt(256));
      await _vault.write(seed);
    }
    return _keys = await Ed25519().newKeyPairFromSeed(seed);
  }

  /// What sending [trip] would send, without sending anything.
  CoverageDraft draftOf(int trip) => buildCoverageDraft(
    samples: _drives.samplesOf(trip: trip),
    points: _drives.pointsOf(trip),
    cellOf: _cellOf,
    now: _clock(),
  );

  Uri _endpoint(String path) => _server.replace(path: path);

  /// Sends one finished drive. Sending it again is safe: the map keeps
  /// one reading per hexagon and quarter hour for each key.
  Future<CoverageUploadResult> uploadTrip(int trip) async {
    if (!_enabled) {
      return const CoverageUploadResult(
        problem: CoverageUploadProblem.sharingOff,
      );
    }
    final drive = _drives.trips.where((t) => t.id == trip).firstOrNull;
    if (drive == null) {
      return const CoverageUploadResult(
        problem: CoverageUploadProblem.noSuchDrive,
      );
    }
    if (drive.running) {
      return const CoverageUploadResult(
        problem: CoverageUploadProblem.stillRunning,
      );
    }
    final draft = draftOf(trip);
    if (draft.isEmpty) {
      return CoverageUploadResult(
        problem: CoverageUploadProblem.nothingToSend,
        draft: draft,
      );
    }
    _busy = true;
    notifyListeners();
    var stored = 0, rejected = 0;
    try {
      final requests = await signCoverageReports(
        draft.samples,
        await _coverageKeys(),
        created: _clock(),
        mapperName: _mapperName,
      );
      for (final request in requests) {
        final CoverageResponse res;
        try {
          res = await _transport(_endpoint('/v1/reports'), request);
        } on Exception {
          return CoverageUploadResult(
            problem: CoverageUploadProblem.offline,
            stored: stored,
            rejected: rejected,
            draft: draft,
          );
        }
        if (res.status != 200) {
          return CoverageUploadResult(
            problem: CoverageUploadProblem.refused,
            stored: stored,
            rejected: rejected,
            draft: draft,
            status: res.status,
          );
        }
        final answer = _decode(res.body);
        final taken = answer['stored'];
        stored += taken is int ? taken : 0;
        final refused = answer['rejected'];
        if (refused is Map) {
          for (final n in refused.values) {
            if (n is int) rejected += n;
          }
        }
      }
      _uploads[trip] = CoverageUploadRecord(time: _clock(), stored: stored);
      await _saveUploads();
      return CoverageUploadResult(
        stored: stored,
        rejected: rejected,
        draft: draft,
      );
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Erases everything this phone's coverage key uploaded. Returns how
  /// many readings the map removed, or null when it couldn't be reached
  /// or refused. Works with sharing off, so data can always be removed.
  Future<int?> eraseUploads() async {
    _busy = true;
    notifyListeners();
    try {
      final request = await signCoverageErase(
        await _coverageKeys(),
        now: _clock(),
      );
      final CoverageResponse res;
      try {
        res = await _transport(_endpoint('/v1/erase'), request);
      } on Exception {
        return null;
      }
      if (res.status != 200) return null;
      final erased = _decode(res.body)['erased'];
      _uploads.clear();
      await _saveUploads();
      return erased is int ? erased : 0;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  static Map<String, Object?> _decode(String body) {
    try {
      final json = jsonDecode(body);
      return json is Map<String, Object?> ? json : const {};
    } on FormatException {
      return const {};
    }
  }
}
