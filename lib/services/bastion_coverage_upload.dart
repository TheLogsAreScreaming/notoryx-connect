/// Sends drives to the NOTORYX coverage map, and erases them again.
///
/// Off until the user switches sharing on. A drive goes when asked for,
/// or when it ends if the user also chose to always upload.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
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

  String cellOf(double latitude, double longitude) =>
      (_h3 ??= const H3Factory().load())
          .geoToCell(
            GeoCoord(lat: latitude, lon: longitude),
            coverageResolution,
          )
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

/// How sending every unsent drive went.
@immutable
class CoverageBatchResult {
  const CoverageBatchResult({this.problem, this.drives = 0, this.stored = 0});

  /// Null unless the map couldn't be reached or refused; the drives left
  /// stay unsent.
  final CoverageUploadProblem? problem;

  /// Drives the map took readings from.
  final int drives;

  /// Hexagon readings the map stored.
  final int stored;
}

/// Starts a one-shot timer. Swapped out in tests.
typedef CoverageTimer = Timer Function(Duration delay, void Function() run);

/// A drive that ended and was sent on its own.
typedef CoverageAutoUpload = ({int trip, CoverageUploadResult result});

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
    CoverageTimer? timer,
  }) : _log = log,
       _timer = timer ?? Timer.new,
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
  static const autoUploadKey = 'bastion.coverage.auto_upload';
  static const retryKey = 'bastion.coverage.retry';

  /// Waits between tries for drives that couldn't be sent because the map
  /// couldn't be reached. The last one repeats.
  static const retryDelays = [
    Duration(minutes: 1),
    Duration(minutes: 5),
    Duration(minutes: 15),
    Duration(minutes: 30),
    Duration(hours: 1),
  ];

  /// The map keeps at most this many characters of a mapper name.
  static const mapperNameLength = 32;

  final BastionDriveLog? _log;
  final CoverageKeyVault _vault;
  final CoverageTransport _transport;
  final CoverageCellOf _cellOf;
  final DateTime Function() _clock;
  final Random _random;
  final Uri _server;
  final CoverageTimer _timer;

  BastionDriveLog get _drives => _log ?? BastionDriveLog.instance;

  bool _enabled = false;
  bool _autoUpload = false;
  String _mapperName = '';
  final _uploads = <int, CoverageUploadRecord>{};
  SimpleKeyPair? _keys;
  bool _busy = false;
  final _retry = <int>{};
  Timer? _retryTimer;
  int _attempt = 0;
  bool _retrying = false;
  DateTime? _retryAt;
  AppLifecycleListener? _lifecycle;

  /// Drives that couldn't be sent because the map couldn't be reached.
  /// They go by themselves once it can be, without asking again.
  List<int> get waitingToRetry => [
    for (final t in _drives.trips)
      if (_retry.contains(t.id)) t.id,
  ];

  /// When the next try is due, or null when nothing waits.
  DateTime? get retryAt => _retryAt;

  /// Whether the user switched sharing on. Off until they do.
  bool get enabled => _enabled;

  /// Whether a drive is sent as soon as it ends, without asking. Only
  /// counts while [enabled].
  bool get autoUpload => _autoUpload;

  /// The name shown beside this phone's uploads on the members map.
  /// Empty means none.
  String get mapperName => _mapperName;

  /// Whether a send or erase is under way.
  bool get busy => _busy;

  /// When [trip] was last sent, or null if it never was.
  CoverageUploadRecord? uploadOf(int trip) => _uploads[trip];

  /// Finished drives never sent, oldest first.
  List<int> get unsentTrips => [
    for (final t in _drives.trips)
      if (!t.running && !_uploads.containsKey(t.id)) t.id,
  ];

  /// The drive that just ended and is waiting for the user to say whether
  /// to send it. Null when there is none.
  int? get pendingTrip => _pending;
  int? _pending;

  /// Hands over [pendingTrip] and forgets it, so it is asked about once.
  int? takePending() {
    final trip = _pending;
    _pending = null;
    return trip;
  }

  /// The last drive sent on its own when it ended, and how that went.
  CoverageAutoUpload? get lastAuto => _lastAuto;
  CoverageAutoUpload? _lastAuto;

  int? _open;
  bool _watching = false;

  /// Starts noticing when a drive ends, to send it or ask about it, and
  /// tries waiting drives again when the app comes back to the front.
  void watchDrives({bool lifecycle = true}) {
    if (_watching) return;
    _watching = true;
    _open = _drives.current?.id;
    _drives.addListener(_onDrives);
    if (lifecycle) {
      _lifecycle = AppLifecycleListener(
        onResume: () {
          if (_retry.isNotEmpty) unawaited(retryNow());
        },
      );
    }
  }

  @override
  void dispose() {
    if (_watching) _drives.removeListener(_onDrives);
    _lifecycle?.dispose();
    _retryTimer?.cancel();
    super.dispose();
  }

  /// Remembers [trip] to send again later, and sets the next try.
  Future<void> _queueRetry(int trip) async {
    if (!_retry.add(trip)) {
      _scheduleRetry();
      return;
    }
    await _saveRetry();
    _scheduleRetry();
    notifyListeners();
  }

  Future<void> _dropRetry(int trip) async {
    if (!_retry.remove(trip)) return;
    await _saveRetry();
    if (_retry.isEmpty) {
      _retryTimer?.cancel();
      _retryTimer = null;
      _retryAt = null;
      _attempt = 0;
    }
    notifyListeners();
  }

  Future<void> _saveRetry() => SharedPreferencesAsync().setString(
    retryKey,
    jsonEncode((_retry.toList()..sort())),
  );

  void _scheduleRetry() {
    _retryTimer?.cancel();
    if (_retry.isEmpty || !_enabled) {
      _retryTimer = null;
      _retryAt = null;
      return;
    }
    final delay = retryDelays[_attempt.clamp(0, retryDelays.length - 1)];
    _attempt++;
    _retryAt = _clock().add(delay);
    _retryTimer = _timer(delay, () => unawaited(retryNow()));
  }

  /// Tries every waiting drive now, oldest first. Stops at the first one
  /// the map can't be reached for, and sets the next try. A drive the map
  /// refuses is dropped from the list: trying again won't help.
  Future<void> retryNow() async {
    _retryTimer?.cancel();
    _retryTimer = null;
    if (!_enabled) return;
    if (_busy) {
      // Another send is running; come back later rather than overlap it.
      _scheduleRetry();
      return;
    }
    for (final trip in waitingToRetry) {
      final CoverageUploadResult result;
      _retrying = true;
      try {
        result = await uploadTrip(trip);
      } catch (_) {
        await _dropRetry(trip);
        continue;
      } finally {
        _retrying = false;
      }
      if (result.problem == CoverageUploadProblem.offline) {
        _scheduleRetry();
        notifyListeners();
        return;
      }
      if (result.problem == null) {
        _lastAuto = (trip: trip, result: result);
      }
      await _dropRetry(trip);
    }
    // Drives that no longer exist are forgotten too.
    final gone = _retry.difference(waitingToRetry.toSet());
    for (final trip in gone) {
      await _dropRetry(trip);
    }
  }

  void _onDrives() {
    final was = _open;
    _open = _drives.current?.id;
    if (was == null || was == _open || !_enabled) return;
    final ended = _drives.trips.where((t) => t.id == was).firstOrNull;
    if (ended == null || ended.running) return;
    try {
      if (draftOf(was).isEmpty) return;
    } catch (_) {
      // The grid can't be worked out on this device.
      return;
    }
    if (_autoUpload) {
      unawaited(_sendEnded(was));
    } else {
      _pending = was;
      notifyListeners();
    }
  }

  Future<void> _sendEnded(int trip) async {
    try {
      final result = await uploadTrip(trip);
      _lastAuto = (trip: trip, result: result);
    } catch (_) {
      _lastAuto = (
        trip: trip,
        result: const CoverageUploadResult(
          problem: CoverageUploadProblem.refused,
        ),
      );
    }
    notifyListeners();
  }

  Future<void> load() async {
    final prefs = SharedPreferencesAsync();
    _enabled = await prefs.getBool(enabledKey) ?? false;
    _autoUpload = await prefs.getBool(autoUploadKey) ?? false;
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
    _retry.clear();
    try {
      final waiting = jsonDecode(await prefs.getString(retryKey) ?? '[]');
      if (waiting is List) _retry.addAll(waiting.whereType<int>());
    } on FormatException {
      // A damaged list only loses the drives waiting to go again.
    }
    _attempt = 0;
    _scheduleRetry();
    notifyListeners();
  }

  Future<void> setEnabled(bool on) async {
    _enabled = on;
    if (!on) _pending = null;
    await SharedPreferencesAsync().setBool(enabledKey, on);
    _attempt = 0;
    _scheduleRetry();
    notifyListeners();
  }

  Future<void> setAutoUpload(bool on) async {
    _autoUpload = on;
    await SharedPreferencesAsync().setBool(autoUploadKey, on);
    notifyListeners();
  }

  Future<void> setMapperName(String name) async {
    final clean = name
        .replaceAll(RegExp(r'[\u0000-\u001f\u007f<>]'), '')
        .trim();
    _mapperName = String.fromCharCodes(clean.runes.take(mapperNameLength));
    await SharedPreferencesAsync().setString(mapperNameKey, _mapperName);
    notifyListeners();
  }

  Future<void> _saveUploads() => SharedPreferencesAsync().setString(
    uploadsKey,
    jsonEncode({
      for (final e in _uploads.entries) '${e.key}': e.value.toJson(),
    }),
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
          // Asked for, so it goes by itself once the map can be reached.
          if (!_retrying) await _queueRetry(trip);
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
      if (_retry.contains(trip)) {
        _retry.remove(trip);
        await _saveRetry();
        if (_retry.isEmpty) {
          _retryTimer?.cancel();
          _retryTimer = null;
          _retryAt = null;
          _attempt = 0;
        }
      }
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

  /// Sends every finished drive that was never sent, oldest first. A
  /// drive with nothing to send is marked so it isn't tried again. Stops
  /// at the first drive the map can't be reached for or refuses.
  Future<CoverageBatchResult> uploadUnsent() async {
    if (!_enabled) {
      return const CoverageBatchResult(
        problem: CoverageUploadProblem.sharingOff,
      );
    }
    var drives = 0, stored = 0;
    for (final trip in unsentTrips) {
      final result = await uploadTrip(trip);
      switch (result.problem) {
        case null:
          if (result.stored > 0) drives++;
          stored += result.stored;
        case CoverageUploadProblem.nothingToSend:
          _uploads[trip] = CoverageUploadRecord(time: _clock(), stored: 0);
          await _saveUploads();
          notifyListeners();
        case CoverageUploadProblem.offline || CoverageUploadProblem.refused:
          return CoverageBatchResult(
            problem: result.problem,
            drives: drives,
            stored: stored,
          );
        default:
          break;
      }
    }
    return CoverageBatchResult(drives: drives, stored: stored);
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
      _retry.clear();
      await _saveRetry();
      _scheduleRetry();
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
