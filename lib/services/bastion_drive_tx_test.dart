import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../generated/meshtastic/mesh.pb.dart' as pb;
import '../generated/meshtastic/mesh.pbenum.dart' show Routing_Error;
import '../generated/meshtastic/portnums.pbenum.dart';
import 'bastion_drive_log.dart';
import 'bastion_geo.dart';
import 'bastion_phone_position.dart';

/// Which spots the transmit test goes after.
enum TxTestMode {
  /// Skips 100 m squares where a test was heard in the last week, so
  /// tests go where nothing is known yet.
  newGround,

  /// Tests everywhere, to see whether known coverage still holds.
  retest,
}

/// Why no transmit test is being sent right now.
enum TxTestPause {
  /// No drive is recording.
  noDrive,

  /// The radio reports a busy channel.
  busyChannel,

  /// The phone's position is too rough.
  roughFix,
}

/// Optional, off by default: while a drive records, sends a tiny broadcast
/// that only the nearest ring of nodes may pass on (hop limit 1) and asks
/// for an acknowledgement. The radio reports the broadcast as heard when
/// it hears a nearby node pass it on, which proves this radio reached the
/// mesh from that spot, with no server or gateway involved. It reports
/// not heard when no node passed it on after the radio's own retries.
///
/// Paced so it never floods: at least [minInterval] apart, at least
/// [minMoveMeters] moved, at most [perSquare] per 100 m square on one
/// drive, and paused while the channel is busy.
class BastionDriveTxTest extends ChangeNotifier {
  BastionDriveTxTest({
    required this.log,
    this.ackTimeout = const Duration(seconds: 90),
  });

  final BastionDriveLog log;

  /// How long to wait for the radio to say how a test went. The radio
  /// normally answers well before this, after its own retries.
  final Duration ackTimeout;

  /// At least this long between tests...
  static const minInterval = Duration(seconds: 60);

  /// ...and at least this far moved.
  static const minMoveMeters = 25.0;

  /// At most this many tests per 100 m square on one drive.
  static const perSquare = 3;

  /// Square size for [perSquare] and [TxTestMode.newGround].
  static const squareMeters = 100.0;

  /// In [TxTestMode.newGround], a square heard this recently is skipped.
  static const recentHeard = Duration(days: 7);

  /// Tests pause while the radio reports more channel use than this (%).
  static const maxChannelUtilization = 25.0;

  /// The test packet's payload. Most apps ignore this port.
  static final payload = utf8.encode('tx');

  /// Sends a ToRadio frame. Set by the radio coordinator.
  Future<void> Function(Uint8List frame)? send;

  /// Channel the tests go out on.
  int channel = 0;

  bool _enabled = false;
  TxTestMode _mode = TxTestMode.newGround;
  ({int id, DateTime time, double lat, double lon})? _waiting;
  Timer? _timeout;
  DateTime? _lastSent;
  (double, double)? _lastAt;
  TxTestPause? _pause;
  var _nextId = DateTime.now().microsecondsSinceEpoch & 0x7fffffff;

  bool get enabled => _enabled;
  TxTestMode get mode => _mode;
  bool get waiting => _waiting != null;
  TxTestPause? get pause => _pause;

  /// Transmit tests on the open drive, oldest first.
  List<DriveTest> get results {
    final trip = log.current;
    if (trip == null) return const [];
    return [
      for (final t in log.testsOf(trip: trip.id))
        if (t.kind == DriveTestKind.transmit) t,
    ];
  }

  void setEnabled(bool on) {
    _enabled = on;
    if (!on) _cancel();
    notifyListeners();
  }

  void setMode(TxTestMode mode) {
    _mode = mode;
    notifyListeners();
  }

  void setChannel(int index) {
    channel = index;
    notifyListeners();
  }

  /// Forgets the pacing state. Called when a drive starts, pauses or
  /// stops; the test turns itself off then.
  void reset() {
    _cancel();
    _enabled = false;
    _lastSent = null;
    _lastAt = null;
    _pause = null;
    notifyListeners();
  }

  void _cancel() {
    _timeout?.cancel();
    _timeout = null;
    _waiting = null;
  }

  int _newId() {
    final id = _nextId = (_nextId + 1) & 0x7fffffff;
    return id == 0 ? 1 : id;
  }

  /// The frame for one test: a broadcast that only the nearest nodes pass
  /// on, asking the radio to say whether anyone did.
  Uint8List frame(int id) => pb.ToRadio(
    packet: pb.MeshPacket(
      to: 0xffffffff,
      channel: channel,
      id: id,
      wantAck: true,
      hopLimit: 1,
      decoded: pb.Data(portnum: PortNum.PRIVATE_APP, payload: payload),
    ),
  ).writeToBuffer();

  /// Called with each phone fix while a drive records. Sends a test when
  /// every limit allows it. Returns whether one was sent.
  Future<bool> onFix(
    PhoneFix fix, {
    required DateTime now,
    double? channelUtilization,
  }) async {
    final trip = log.current;
    final sender = send;
    final accuracy = fix.accuracyMeters;
    TxTestPause? pause;
    if (trip == null || !log.recording) {
      pause = TxTestPause.noDrive;
    } else if (channelUtilization != null &&
        channelUtilization > maxChannelUtilization) {
      pause = TxTestPause.busyChannel;
    } else if (accuracy == null || !accuracy.isFinite || accuracy > 50) {
      pause = TxTestPause.roughFix;
    }
    if (pause != _pause) {
      _pause = pause;
      notifyListeners();
    }
    if (!_enabled || pause != null || sender == null || _waiting != null)
      return false;
    if (_lastSent case final last? when now.difference(last) < minInterval)
      return false;
    if (_lastAt case final at?
        when BastionGeo.distanceMeters(
              at.$1,
              at.$2,
              fix.latitude,
              fix.longitude,
            ) <
            minMoveMeters)
      return false;
    if (!_squareWanted(fix, now, trip!.id)) return false;
    final id = _newId();
    _lastSent = now;
    _lastAt = (fix.latitude, fix.longitude);
    _waiting = (id: id, time: now, lat: fix.latitude, lon: fix.longitude);
    _timeout = Timer(ackTimeout, () => _finish(DriveTestOutcome.notHeard));
    notifyListeners();
    try {
      await sender(frame(id));
    } catch (_) {
      _cancel();
      notifyListeners();
      rethrow;
    }
    return true;
  }

  /// Whether the fix's 100 m square still needs a test.
  bool _squareWanted(PhoneFix fix, DateTime now, int trip) {
    final here = BastionDriveLog.squareOf(
      fix.latitude,
      fix.longitude,
      squareMeters,
    );
    bool inSquare(DriveTest t) =>
        t.kind == DriveTestKind.transmit &&
        BastionDriveLog.squareOf(t.latitude, t.longitude, squareMeters) == here;
    final onThisDrive = log.testsOf(trip: trip).where(inSquare).length;
    if (onThisDrive >= perSquare) return false;
    if (_mode == TxTestMode.retest) return true;
    final since = now.subtract(recentHeard);
    return !log.tests.any(
      (t) => t.reached && t.time.isAfter(since) && inSquare(t),
    );
  }

  /// Called with every packet from the radio, to catch the radio's report
  /// on the test.
  void onPacket(pb.MeshPacket packet) {
    final w = _waiting;
    if (w == null ||
        !packet.hasDecoded() ||
        packet.decoded.portnum != PortNum.ROUTING_APP ||
        packet.decoded.requestId != w.id)
      return;
    pb.Routing routing;
    try {
      routing = pb.Routing.fromBuffer(packet.decoded.payload);
    } catch (_) {
      return;
    }
    final failed =
        routing.hasErrorReason() && routing.errorReason != Routing_Error.NONE;
    _finish(failed ? DriveTestOutcome.notHeard : DriveTestOutcome.heard);
  }

  void _finish(DriveTestOutcome outcome) {
    final w = _waiting;
    if (w == null) return;
    _cancel();
    unawaited(
      log
          .recordTest(
            time: w.time,
            latitude: w.lat,
            longitude: w.lon,
            kind: DriveTestKind.transmit,
            outcome: outcome,
          )
          .then((_) {}, onError: (Object _) {}),
    );
    notifyListeners();
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }
}
