import 'dart:async';

import 'package:bastion/services/bastion_phone_position.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart' hide Position;

class _RestingSource implements RestingLocationSource {
  StreamController<PhoneFix> gps = StreamController<PhoneFix>();
  StreamController<PhoneFix> movement = StreamController<PhoneFix>();
  StreamController<void> motion = StreamController<void>();
  final log = <String>[];

  @override
  Stream<void> significantMotion() {
    log.add('motion');
    motion = StreamController<void>();
    return motion.stream;
  }

  @override
  Future<String?> ensureAccess() async => null;

  @override
  Stream<PhoneFix> watch({bool lowPower = false, bool background = false}) {
    log.add('gps');
    gps = StreamController<PhoneFix>();
    return gps.stream;
  }

  @override
  Stream<PhoneFix> watchForMovement(double meters) {
    log.add('rest ${meters.round()}');
    movement = StreamController<PhoneFix>();
    return movement.stream;
  }
}

PhoneFix _at(double lat, double lon, int minute) =>
    PhoneFix(latitude: lat, longitude: lon, time: DateTime.utc(2026, 12, 1, 12, minute));

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  late _RestingSource source;
  late List<Uint8List> sent;

  BastionPhonePositionSharer sharer({int precisionBits = 32}) => BastionPhonePositionSharer(
        source: source,
        send: (b) async => sent.add(b),
        localNodeNum: 1,
        precisionBits: precisionBits,
      );

  setUp(() {
    source = _RestingSource();
    sent = [];
  });

  test('three still fixes rest the GPS; moving wakes it and sends', () async {
    final s = sharer();
    await s.start();
    source.gps.add(_at(45.0, -110.0, 0));
    source.gps.add(_at(45.00005, -110.0, 1)); // ~6 m: GPS jitter
    await _settle();
    expect(s.isResting, isFalse);
    source.gps.add(_at(45.0, -110.00005, 2));
    await _settle();
    expect(s.isResting, isTrue);
    expect(source.log, ['gps', 'rest 50', 'motion']);
    expect(sent, hasLength(1));

    // Small drift while resting doesn't wake the GPS; the resting fix goes
    // out again once the 5-minute refresh is due.
    source.movement.add(_at(45.0002, -110.0, 10)); // ~22 m
    await _settle();
    expect(s.isResting, isTrue);
    expect(sent, hasLength(2));
    expect(sent.last, BastionPhonePositionSharer.encode(_at(45.0, -110.0, 10), 1));

    source.movement.add(_at(45.002, -110.0, 12)); // ~220 m
    await _settle();
    expect(s.isResting, isFalse);
    expect(source.log, ['gps', 'rest 50', 'motion', 'gps']);
    expect(sent, hasLength(3), reason: 'moved: position goes out at once');
    await s.stop();
  });

  test('a resting GPS still refreshes the position on schedule', () async {
    var now = DateTime.utc(2026, 12, 1, 12, 2);
    final s = BastionPhonePositionSharer(
      source: source,
      send: (b) async => sent.add(b),
      localNodeNum: 1,
      minInterval: const Duration(milliseconds: 30),
      clock: () => now = now.add(const Duration(minutes: 1)),
    );
    await s.start();
    for (var i = 0; i < 3; i++) {
      source.gps.add(_at(45.0, -110.0, i));
    }
    await _settle();
    expect(s.isResting, isTrue);
    final beforeRest = sent.length;
    // No movement fixes arrive at all, yet the position goes out again.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(sent.length, greaterThan(beforeRest));
    await s.stop();
    final after = sent.length;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(sent, hasLength(after), reason: 'stopping ends the refresh');
  });

  test('the motion sensor wakes the GPS before the phone has gone far', () async {
    final s = sharer();
    await s.start();
    for (var i = 0; i < 3; i++) {
      source.gps.add(_at(45.0, -110.0, i));
    }
    await _settle();
    expect(s.isResting, isTrue);
    source.motion.add(null);
    await _settle();
    expect(s.isResting, isFalse);
    expect(source.log.last, 'gps');
    expect(source.motion.hasListener, isFalse, reason: 'the trigger is let go once awake');
    await s.stop();
  });

  test('moving fixes keep the GPS on', () async {
    final s = sharer();
    await s.start();
    for (var i = 0; i < 6; i++) {
      source.gps.add(_at(45.0 + i * 0.001, -110.0, i));
    }
    await _settle();
    expect(s.isResting, isFalse);
    expect(source.log, ['gps']);
    await s.stop();
  });

  test('approximate sharing rests inside its cell and wakes after leaving it', () async {
    final s = sharer(precisionBits: 16);
    expect(s.wakeMeters, 360);
    // Two points ~100 m apart in the same 16-bit cell.
    expect(s.sameCell(_at(45.0001, -110.0001, 0), _at(45.0009, -110.0009, 0)), isTrue);
    await s.start();
    source.gps.add(_at(45.0001, -110.0001, 0));
    source.gps.add(_at(45.0009, -110.0009, 1));
    source.gps.add(_at(45.0005, -110.0005, 2));
    await _settle();
    expect(s.isResting, isTrue);
    expect(source.log, containsAllInOrder(['rest 360', 'motion']));
    await s.stop();
    expect(s.isResting, isFalse);
  });

  test('a source that cannot rest keeps the GPS on', () async {
    final plain = _PlainSource();
    final s = BastionPhonePositionSharer(source: plain, send: (b) async => sent.add(b), localNodeNum: 1);
    await s.start();
    for (var i = 0; i < 4; i++) {
      plain.fixes.add(_at(45.0, -110.0, i * 6));
    }
    await _settle();
    expect(s.isResting, isFalse);
    await s.stop();
  });

  test('resting asks for coarse fixes only after real movement', () {
    final android = GeolocatorLocationSource.restingSettings(50, platform: TargetPlatform.android);
    expect(android.accuracy, LocationAccuracy.medium);
    expect(android.distanceFilter, 100);
    final ios = GeolocatorLocationSource.restingSettings(360, platform: TargetPlatform.iOS) as AppleSettings;
    expect(ios.distanceFilter, 360);
    expect(ios.allowBackgroundLocationUpdates, isFalse);
  });
}

class _PlainSource implements PhoneLocationSource {
  final fixes = StreamController<PhoneFix>();
  @override
  Future<String?> ensureAccess() async => null;
  @override
  Stream<PhoneFix> watch({bool lowPower = false, bool background = false}) => fixes.stream;
}
