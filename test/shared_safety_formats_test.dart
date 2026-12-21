import 'package:bastion/services/bastion_automations.dart';
import 'package:bastion/services/bastion_chat_message.dart';
import 'package:bastion/services/bastion_safety_message.dart';
import 'package:bastion/services/bastion_sos_relay.dart';
import 'package:bastion/services/bastion_trip.dart' show okRequestText, checkInText, sosText, sosAllClearText;
import 'package:flutter_test/flutter_test.dart';

/// The safety messages the NOTORYX apps send each other. Every app tests this
/// same list, so a change here needs the same change in the others.
typedef _Want = ({
  SafetyKind kind,
  String? label,
  DateTime? at,
  (double, double)? position,
  bool stale,
  int? battery,
  String note,
});

_Want _want(SafetyKind kind,
        {String? label, DateTime? at, (double, double)? position, bool stale = false, int? battery, String note = ''}) =>
    (kind: kind, label: label, at: at, position: position, stale: stale, battery: battery, note: note);

final _oneOClock = DateTime.utc(2026, 12, 19, 13);
const _here = (47.12345, -122.54321);

final _shared = <String, _Want>{
  '[NOTORYX SOS] Need help | 2026-12-19 14:05 UTC | Pos 47.12345,-122.54321 | Battery 80%':
      _want(SafetyKind.sos, at: DateTime.utc(2026, 12, 19, 14, 5), position: _here, battery: 80),
  '[NOTORYX SOS] Need help | 2026-12-19 14:05 UTC | Radio advert 47.1234,8.5678 (may be stale) | Battery 82%':
      _want(SafetyKind.sos, at: DateTime.utc(2026, 12, 19, 14, 5), position: (47.1234, 8.5678), stale: true, battery: 82),
  '[NOTORYX SOS] Need help | 2026-12-19 14:05 UTC | No position':
      _want(SafetyKind.sos, at: DateTime.utc(2026, 12, 19, 14, 5)),
  '[NOTORYX SOS] All clear | 2026-12-19 14:40 UTC':
      _want(SafetyKind.allClear, at: DateTime.utc(2026, 12, 19, 14, 40)),
  'MECP/0/B01 P05 51.5007,-0.1246 fell on the ridge':
      _want(SafetyKind.sos, position: (51.5007, -0.1246), note: 'fell on the ridge'),
  'MECP/0/B01 D01 P05 51.5007,-0.1246': _want(SafetyKind.drill, position: (51.5007, -0.1246)),
  'MECP/3/B03': _want(SafetyKind.allClear),
  "[NOTORYX Check-in] I'm OK | 2026-12-19 13:00 UTC | Pos 47.12345,-122.54321 | Battery 80%":
      _want(SafetyKind.checkIn, label: "I'm OK", at: _oneOClock, position: _here, battery: 80),
  '[NOTORYX Check-in] At camp | 2026-12-19 13:00 UTC':
      _want(SafetyKind.checkIn, label: 'At camp', at: _oneOClock),
  '[NOTORYX Check-in] At Camp | 2026-12-19 13:00 UTC':
      _want(SafetyKind.checkIn, label: 'At camp', at: _oneOClock),
  '[NOTORYX Check-in] Delayed | 2026-12-19 13:00 UTC | Battery 54%':
      _want(SafetyKind.checkIn, label: 'Delayed', at: _oneOClock, battery: 54),
  '[NOTORYX Check-in] Heading back | 2026-12-19 13:00 UTC':
      _want(SafetyKind.checkIn, label: 'Heading back', at: _oneOClock),
  '[NOTORYX Check-in] Need help | 2026-12-19 13:00 UTC | Pos 47.12345,-122.54321':
      _want(SafetyKind.checkIn, label: 'Need help', at: _oneOClock, position: _here),
  '[NOTORYX Check-in] Pick me up | 2026-12-19 13:00 UTC | Pos 47.12345,-122.54321 | Battery 30%':
      _want(SafetyKind.checkIn, label: 'Pick me up', at: _oneOClock, position: _here, battery: 30),
  '[NOTORYX Check-in] Are you OK? | 2026-12-19 13:00 UTC': _want(SafetyKind.okRequest, at: _oneOClock),
  // The form Connect first used: read, never sent.
  '[NOTORYX Check] Are you OK? | 2026-12-19 13:00 UTC': _want(SafetyKind.okRequest, at: _oneOClock),
};

void main() {
  group('shared strings', () {
    for (final MapEntry(key: text, value: want) in _shared.entries) {
      test(text, () {
        final m = SafetyMessage.parse(text)!;
        expect((
          kind: m.kind,
          label: m.label,
          at: m.at,
          position: m.hasPosition ? (m.latitude!, m.longitude!) : null,
          stale: m.positionMayBeStale,
          battery: m.battery,
          note: m.note,
        ), want);
        expect(m.isBeacon, text.startsWith('MECP/'));
        expect(isOkRequest(text), want.kind == SafetyKind.okRequest);
        expect(checkInLabelOf(text), want.label);
        expect(isUrgentAnswer(checkInLabelOf(text) ?? text),
            want.kind == SafetyKind.sos || want.label == 'Need help' || want.label == 'Pick me up');
      });
    }
  });

  test('Connect sends the shared forms', () {
    expect(okRequestText(_oneOClock), '[NOTORYX Check-in] Are you OK? | 2026-12-19 13:00 UTC');
    expect(checkInText('Delayed', _oneOClock, battery: 54),
        '[NOTORYX Check-in] Delayed | 2026-12-19 13:00 UTC | Battery 54%');
    expect(sosText(DateTime.utc(2026, 12, 19, 14, 5), latitude: _here.$1, longitude: _here.$2, battery: 80),
        _shared.keys.first);
    expect(sosAllClearText(DateTime.utc(2026, 12, 19, 14, 40)), '[NOTORYX SOS] All clear | 2026-12-19 14:40 UTC');
  });

  test('capitals never matter, and the question is never a status', () {
    for (final text in [
      '[NOTORYX CHECK-IN] ARE YOU OK? | 2026-12-19 13:00 UTC',
      '[notoryx check] are you ok? | 2026-12-19 13:00 UTC',
      '[NOTORYX Check-in] Are you OK?',
      '[NOTORYX Check-in] Are you ok',
    ]) {
      expect(isOkRequest(text), isTrue, reason: text);
      expect(checkInLabelOf(text), isNull, reason: text);
    }
    expect(checkInLabelOf('[NOTORYX Check-in] HEADING BACK | 2026-12-19 13:00 UTC'), 'Heading back');
    expect(checkInLabelOf('[NOTORYX Check-in] Lunch stop | 2026-12-19 13:00 UTC'), 'Lunch stop',
        reason: 'an unknown status is kept as sent');
    expect(isUrgentCheckIn('NEED HELP'), isTrue);
    expect(isUrgentCheckIn('At Camp'), isFalse);
  });

  test('a practice beacon is never real, whatever the order of its codes', () {
    for (final text in ['MECP/0/D01 B01', 'MECP/0/B01 P05 D01 51.5,-0.1', 'MECP/0/B01 D02', 'MECP/3/B03 D01']) {
      expect(SafetyMessage.parse(text)!.kind, SafetyKind.drill, reason: text);
    }
  });

  test('ordinary text and other MECP messages stay text', () {
    for (final text in [
      'Are you OK?', 'Need help', 'see MECP/0/B01', 'MECP/0/', 'MECP/4/B01', 'MECP/0/fell B01',
      'MECP/3/B02', 'MECP/3/L01', '[NOTORYX Check-in]', '[NOTORYX SOS relay] !0000000a Hiker: Need help',
    ]) {
      expect(SafetyMessage.parse(text), isNull, reason: text);
    }
  });

  test('a position off the earth or at 0,0 is not a position', () {
    for (final text in ['MECP/0/B01 P05 91.0,5.0', 'MECP/0/B01 P05 0.0000,0.0000', '[NOTORYX SOS] Need help | Pos 95.0,8.0']) {
      final m = SafetyMessage.parse(text)!;
      expect((m.kind, m.hasPosition), (SafetyKind.sos, false), reason: text);
    }
  });

  test('no safety message sets off an automation, and beacons are not relayed', () {
    final now = DateTime(2026, 12, 19, 13);
    for (final text in _shared.keys) {
      final m = BastionChatMessage(
          packetId: 1, from: 2, to: 3, channel: 0, text: text, timestamp: now,
          direction: BastionMessageDirection.incoming, deliveryState: BastionDeliveryState.received);
      expect(AutomationEngine.canTrigger(m, now), isFalse, reason: text);
    }
    expect(BastionSosRelay.sosBody('MECP/0/B01'), isNull);
  });
}
