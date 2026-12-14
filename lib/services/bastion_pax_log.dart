import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:protobuf/protobuf.dart' show InvalidProtocolBufferException;
import 'package:shared_preferences/shared_preferences.dart';

import '../generated/meshtastic/mesh.pb.dart' as pb show MeshPacket;
import '../generated/meshtastic/paxcount.pb.dart' as pb show Paxcount;
import '../generated/meshtastic/portnums.pbenum.dart';

/// One report from a node's Paxcounter: how many Wi-Fi and Bluetooth
/// devices its radio could see nearby.
@immutable
class PaxSample {
  const PaxSample({
    required this.nodeNum,
    required this.wifi,
    required this.ble,
    required this.at,
  });

  final int nodeNum;
  final int wifi;
  final int ble;
  final DateTime at;

  /// Wi-Fi and Bluetooth devices together. A phone can show up in both, so
  /// this is an upper bound, not a head count.
  int get total => wifi + ble;

  Map<String, Object> toJson() => {'n': nodeNum, 'w': wifi, 'b': ble, 'at': at.millisecondsSinceEpoch};

  static PaxSample? fromJson(Object? json) {
    if (json is! Map || json['n'] is! int || json['w'] is! int || json['b'] is! int || json['at'] is! int) {
      return null;
    }
    return PaxSample(
      nodeNum: json['n'] as int,
      wifi: json['w'] as int,
      ble: json['b'] as int,
      at: DateTime.fromMillisecondsSinceEpoch(json['at'] as int),
    );
  }
}

/// Paxcounter reports heard on the mesh, newest first, kept on this phone
/// (phone backups include them: `bastion.` prefix).
class BastionPaxLog extends ChangeNotifier {
  BastionPaxLog({SharedPreferencesAsync? prefs, DateTime Function()? clock})
      : _prefs = prefs,
        _clock = clock ?? DateTime.now;

  static const storageName = 'bastion.pax_log_v1';

  /// Reports kept for each node (a day at the firmware's 15 minute default
  /// is 96), and in all.
  static const maxPerNode = 200;
  static const maxKept = 2000;

  /// Counts above this are treated as a damaged packet.
  static const maxCount = 100000;

  SharedPreferencesAsync? _prefs;
  final DateTime Function() _clock;
  final List<PaxSample> _samples = [];
  final Set<(int, int)> _seen = {};

  /// Reports from [nodeNum], newest first.
  List<PaxSample> of(int nodeNum) => List.unmodifiable(_samples.where((s) => s.nodeNum == nodeNum));

  /// The newest report from [nodeNum], if any.
  PaxSample? latest(int nodeNum) {
    for (final s in _samples) {
      if (s.nodeNum == nodeNum) return s;
    }
    return null;
  }

  /// The busiest report from [nodeNum] in the 24 hours before now.
  PaxSample? peakToday(int nodeNum) {
    final since = _clock().subtract(const Duration(hours: 24));
    PaxSample? peak;
    for (final s in _samples) {
      if (s.nodeNum != nodeNum || s.at.isBefore(since)) continue;
      if (peak == null || s.total > peak.total) peak = s;
    }
    return peak;
  }

  Future<void> load() async {
    try {
      final raw = await (_prefs ??= SharedPreferencesAsync()).getString(storageName);
      _samples.clear();
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (PaxSample.fromJson(item) case final s?) _samples.add(s);
          }
        }
      }
    } catch (e) {
      debugPrint('Pax log: could not load ($e)');
    }
    notifyListeners();
  }

  /// Records [packet] when it is a Paxcounter report. Returns the new
  /// sample, or null for any other packet, a copy already heard, or a
  /// report that does not decode.
  Future<PaxSample?> handlePacket(pb.MeshPacket packet) async {
    if (!packet.hasDecoded() || packet.decoded.portnum != PortNum.PAXCOUNTER_APP) return null;
    if (packet.from == 0) return null;
    // The same report can arrive twice, over the air and through a relay.
    if (packet.id != 0 && !_seen.add((packet.from, packet.id))) return null;
    if (_seen.length > 4000) _seen.clear();
    final pb.Paxcount pax;
    try {
      pax = pb.Paxcount.fromBuffer(packet.decoded.payload);
    } on InvalidProtocolBufferException {
      return null;
    }
    if (pax.wifi < 0 || pax.ble < 0 || pax.wifi > maxCount || pax.ble > maxCount) return null;
    final sample = PaxSample(nodeNum: packet.from, wifi: pax.wifi, ble: pax.ble, at: _clock());
    _samples.insert(0, sample);
    var kept = 0;
    _samples.removeWhere((s) => s.nodeNum == sample.nodeNum && ++kept > maxPerNode);
    if (_samples.length > maxKept) _samples.removeRange(maxKept, _samples.length);
    notifyListeners();
    await _save();
    return sample;
  }

  Future<void> clear(int nodeNum) async {
    _samples.removeWhere((s) => s.nodeNum == nodeNum);
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    try {
      await (_prefs ??= SharedPreferencesAsync())
          .setString(storageName, jsonEncode([for (final s in _samples) s.toJson()]));
    } catch (e) {
      debugPrint('Pax log: could not save ($e)');
    }
  }
}
