import 'package:flutter/foundation.dart';

/// Check-in choices, in the order the buttons show them. These exact words
/// go on air and other NOTORYX apps read them, so they are never translated
/// ("Need help" matches the status other NOTORYX apps already receive).
const checkInLabels = ["I'm OK", 'At camp', 'Delayed', 'Heading back', 'Need help', 'Pick me up'];

/// Check-ins that ask for help, shown in the danger colour. For a received
/// label use [isUrgentCheckIn], which ignores capitals.
const urgentCheckInLabels = {'Need help', 'Pick me up'};

/// Whether [label] asks for help, however its sender capitalised it.
bool isUrgentCheckIn(String label) {
  final want = label.trim().toLowerCase();
  return urgentCheckInLabels.any((l) => l.toLowerCase() == want);
}

/// What a safety message from a NOTORYX app is.
enum SafetyKind {
  /// A real call for help.
  sos,

  /// The sender ended their SOS.
  allClear,

  /// A practice beacon. Never treat it as real.
  drill,

  /// A status such as "At camp".
  checkIn,

  /// The question "Are you OK?", which is not a status.
  okRequest,
}

/// A safety message as read from its text. The NOTORYX apps share two forms:
///
/// - `[NOTORYX SOS] …` and `[NOTORYX Check-in] …`, with parts split by ` | `;
/// - the MECP distress beacon some send instead:
///   `MECP/0/B01[ D01][ P05] <lat>,<lon> [note]`, and `MECP/3/B03` for the
///   all clear. D01 (drill) and D02 (test) mark a practice.
@immutable
class SafetyMessage {
  const SafetyMessage({
    required this.kind,
    this.label,
    this.at,
    this.latitude,
    this.longitude,
    this.positionMayBeStale = false,
    this.battery,
    this.note = '',
    this.isBeacon = false,
  });

  final SafetyKind kind;

  /// A check-in's status, spelled as in [checkInLabels] when it is one of
  /// them. Null for every other kind.
  final String? label;

  /// The sender's clock, to the minute.
  final DateTime? at;
  final double? latitude;
  final double? longitude;

  /// The position came from the sender's last radio advert, so it may be old.
  final bool positionMayBeStale;
  final int? battery;

  /// The sender's own words on a beacon.
  final String note;

  /// Sent as an MECP beacon, whose text is codes rather than words.
  final bool isBeacon;

  bool get hasPosition => latitude != null && longitude != null;

  static final _sosTag = RegExp(r'^\[NOTORYX SOS\]\s*', caseSensitive: false);
  static final _allClear = RegExp(r'^All clear\b', caseSensitive: false);
  static final _checkInTag = RegExp(r'^\[NOTORYX Check-in\]\s*', caseSensitive: false);

  // `[NOTORYX Check]` is the form Connect first used; read, never sent.
  static final _okRequest =
      RegExp(r'^\[NOTORYX Check(?:-in)?\]\s*Are you OK\b[^|]*', caseSensitive: false);
  static final _mecp = RegExp(r'^MECP/[0-3]/(.*)$', dotAll: true);
  static final _mecpCode = RegExp(r'^[A-Z]\d\d$');
  static final _coordinates = RegExp(r'^(-?\d{1,2}(?:\.\d+)?),(-?\d{1,3}(?:\.\d+)?)$');
  static final _time = RegExp(r'^(\d{4}-\d\d-\d\d) (\d\d:\d\d) UTC$');
  static final _position =
      RegExp(r'^(Pos|Radio advert) (\S+)', caseSensitive: false);
  static final _battery = RegExp(r'^Battery (\d{1,3})%$', caseSensitive: false);

  /// Reads [text]; null for anything that is not a safety message.
  static SafetyMessage? parse(String text) {
    final t = text.trim();
    if (_okRequest.matchAsPrefix(t) case final m?) return _parts(SafetyKind.okRequest, t.substring(m.end));
    if (_sosTag.matchAsPrefix(t) case final m?) {
      final body = t.substring(m.end);
      return _parts(_allClear.hasMatch(body) ? SafetyKind.allClear : SafetyKind.sos, body);
    }
    if (_checkInTag.matchAsPrefix(t) case final m?) {
      final body = t.substring(m.end);
      final label = body.split('|').first.trim();
      return label.isEmpty ? null : _parts(SafetyKind.checkIn, body, label: _known(label));
    }
    if (_mecp.firstMatch(t) case final m?) return _beacon(m[1]!);
    return null;
  }

  /// [label] as Connect spells it, or as sent when Connect doesn't know it.
  static String _known(String label) {
    final want = label.toLowerCase();
    return checkInLabels.firstWhere((l) => l.toLowerCase() == want, orElse: () => label);
  }

  static SafetyMessage _parts(SafetyKind kind, String body, {String? label}) {
    DateTime? at;
    (double, double)? position;
    var stale = false;
    int? battery;
    for (final part in body.split('|').skip(1).map((p) => p.trim())) {
      if (_time.firstMatch(part) case final m?) {
        at = DateTime.tryParse('${m[1]}T${m[2]}:00Z');
      } else if (_position.firstMatch(part) case final m?) {
        position = _latLon(m[2]!);
        stale = position != null && m[1]!.toLowerCase() != 'pos';
      } else if (_battery.firstMatch(part) case final m?) {
        final level = int.parse(m[1]!);
        if (level <= 100) battery = level;
      }
    }
    return SafetyMessage(
      kind: kind,
      label: label,
      at: at,
      latitude: position?.$1,
      longitude: position?.$2,
      positionMayBeStale: stale,
      battery: battery,
    );
  }

  /// Only the beacon codes are read; every other MECP message stays text.
  static SafetyMessage? _beacon(String body) {
    final words = body.trim().split(RegExp(r'\s+'));
    final codes = words.takeWhile(_mecpCode.hasMatch).toList();
    final cancelled = codes.contains('B03');
    if (!cancelled && !codes.contains('B01')) return null;
    (double, double)? position;
    final note = <String>[];
    for (final word in words.skip(codes.length)) {
      final found = position == null ? _latLon(word) : null;
      if (found == null) {
        note.add(word);
      } else {
        position = found;
      }
    }
    return SafetyMessage(
      kind: codes.contains('D01') || codes.contains('D02')
          ? SafetyKind.drill
          : cancelled
              ? SafetyKind.allClear
              : SafetyKind.sos,
      latitude: position?.$1,
      longitude: position?.$2,
      note: note.join(' '),
      isBeacon: true,
    );
  }

  static (double, double)? _latLon(String text) {
    final m = _coordinates.firstMatch(text);
    if (m == null) return null;
    final lat = double.parse(m[1]!), lon = double.parse(m[2]!);
    if (lat.abs() > 90 || lon.abs() > 180) return null;
    // 0,0 is what a radio without a fix reports.
    return lat.abs() > 0.000001 || lon.abs() > 0.000001 ? (lat, lon) : null;
  }
}

/// Whether [text] is an "Are you OK?" request, in either form.
bool isOkRequest(String text) => SafetyMessage.parse(text)?.kind == SafetyKind.okRequest;

/// The status of a check-in message, or null for any other text, including
/// an "Are you OK?" request.
String? checkInLabelOf(String text) => SafetyMessage.parse(text)?.label;

/// Whether an answer to "Are you OK?" asks for help: an urgent check-in,
/// the same words typed by hand, or an SOS.
bool isUrgentAnswer(String answer) =>
    isUrgentCheckIn(answer) || SafetyMessage.parse(answer)?.kind == SafetyKind.sos;
