import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../generated/meshtastic/mesh.pb.dart' as pb show MeshPacket;
import '../generated/meshtastic/portnums.pbenum.dart';

/// One report from a node's detection sensor (a door, gate or motion
/// switch wired to the radio), in the words its owner set up.
@immutable
class SensorEvent {
  const SensorEvent({required this.nodeNum, required this.text, required this.at});
  final int nodeNum;
  final String text;
  final DateTime at;

  Map<String, Object> toJson() => {'n': nodeNum, 't': text, 'at': at.millisecondsSinceEpoch};

  static SensorEvent? fromJson(Object? json) {
    if (json is! Map || json['n'] is! int || json['t'] is! String || json['at'] is! int) return null;
    return SensorEvent(
      nodeNum: json['n'] as int,
      text: json['t'] as String,
      at: DateTime.fromMillisecondsSinceEpoch(json['at'] as int),
    );
  }
}

/// Detection sensor reports heard on the mesh, newest first, kept on this
/// phone (phone backups include them: `bastion.` prefix).
class BastionSensorLog extends ChangeNotifier {
  BastionSensorLog({SharedPreferencesAsync? prefs, DateTime Function()? clock})
      : _prefs = prefs,
        _clock = clock ?? DateTime.now;

  static const storageName = 'bastion.sensor_log_v1';

  /// Reports kept for each node, and in all.
  static const maxPerNode = 50;
  static const maxKept = 500;

  /// Longest text kept; the firmware's own limit is far below this.
  static const maxText = 200;

  SharedPreferencesAsync? _prefs;
  final DateTime Function() _clock;
  final List<SensorEvent> _events = [];
  final Set<(int, int)> _seen = {};

  /// Reports from [nodeNum], newest first.
  List<SensorEvent> of(int nodeNum) => List.unmodifiable(_events.where((e) => e.nodeNum == nodeNum));

  /// Whether [nodeNum] has ever sent a sensor report.
  bool hasSensor(int nodeNum) => _events.any((e) => e.nodeNum == nodeNum);

  Future<void> load() async {
    try {
      final raw = await (_prefs ??= SharedPreferencesAsync()).getString(storageName);
      _events.clear();
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (SensorEvent.fromJson(item) case final e?) _events.add(e);
          }
        }
      }
    } catch (e) {
      debugPrint('Sensor log: could not load ($e)');
    }
    notifyListeners();
  }

  /// Records [packet] when it is a detection sensor report. Returns the new
  /// event, or null for any other packet or a copy already heard.
  Future<SensorEvent?> handlePacket(pb.MeshPacket packet) async {
    if (!packet.hasDecoded() || packet.decoded.portnum != PortNum.DETECTION_SENSOR_APP) return null;
    if (packet.from == 0) return null;
    // The same report can arrive twice, over the air and through a relay.
    if (packet.id != 0 && !_seen.add((packet.from, packet.id))) return null;
    if (_seen.length > 2000) _seen.clear();
    final String text;
    try {
      text = utf8.decode(packet.decoded.payload).trim();
    } on FormatException {
      return null;
    }
    if (text.isEmpty) return null;
    final event = SensorEvent(
      nodeNum: packet.from,
      text: text.length > maxText ? text.substring(0, maxText) : text,
      at: _clock(),
    );
    _events.insert(0, event);
    var kept = 0;
    _events.removeWhere((e) => e.nodeNum == event.nodeNum && ++kept > maxPerNode);
    if (_events.length > maxKept) _events.removeRange(maxKept, _events.length);
    notifyListeners();
    await _save();
    return event;
  }

  Future<void> clear(int nodeNum) async {
    _events.removeWhere((e) => e.nodeNum == nodeNum);
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    try {
      await (_prefs ??= SharedPreferencesAsync())
          .setString(storageName, jsonEncode([for (final e in _events) e.toJson()]));
    } catch (e) {
      debugPrint('Sensor log: could not save ($e)');
    }
  }
}
