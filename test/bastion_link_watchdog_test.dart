import 'package:bastion/services/bastion_background_service.dart';
import 'package:bastion/services/bastion_link_watchdog.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class _NoopKeeper implements BastionBackgroundKeeper {
  @override
  Future<void> keepAlive({required String radioName, required bool reconnecting}) async {}
  @override
  Future<void> release() async {}
}

void main() {
  final t0 = DateTime.utc(2026, 12, 18, 10);
  DateTime at(int minutes, [int seconds = 0]) => t0.add(Duration(minutes: minutes, seconds: seconds));

  test('nothing to watch until the link is up', () {
    final dog = BastionLinkWatchdog();
    expect(dog.silentAt(at(60)), isFalse);
    expect(dog.takeProbe(at(60)), isFalse);
    expect(dog.quietFor(at(60)), isNull);
  });

  test('asks the radio after a quiet spell, then reports silence', () {
    final dog = BastionLinkWatchdog()..start(t0);
    expect(dog.takeProbe(at(3)), isFalse);
    expect(dog.takeProbe(at(4)), isTrue);
    expect(dog.takeProbe(at(5)), isFalse, reason: 'one probe per ${BastionLinkWatchdog.probeEvery}');
    expect(dog.takeProbe(at(6)), isTrue);
    expect(dog.silentAt(at(5, 59)), isFalse);
    expect(dog.silentAt(at(6)), isTrue);
    expect(dog.quietFor(at(10)), const Duration(minutes: 10));
  });

  test('anything heard from the radio clears silence and the probe timer', () {
    final dog = BastionLinkWatchdog()..start(t0);
    expect(dog.takeProbe(at(4)), isTrue);
    expect(dog.silentAt(at(7)), isTrue);
    dog.heard(at(7));
    expect(dog.silentAt(at(8)), isFalse);
    expect(dog.takeProbe(at(10)), isFalse);
    expect(dog.takeProbe(at(11)), isTrue);
  });

  test('after the phone slept, it asks before calling the link silent', () {
    final dog = BastionLinkWatchdog()..start(t0);
    // No checks ran for 40 minutes (the app was suspended).
    expect(dog.silentAt(at(40)), isFalse, reason: 'never asked yet');
    expect(dog.takeProbe(at(40)), isTrue);
    expect(dog.silentAt(at(40, 30)), isFalse, reason: 'the radio gets a minute to answer');
    dog.heard(at(40, 5));
    expect(dog.silentAt(at(41, 30)), isFalse);
  });

  test('a dropped link is disconnected, not silent', () {
    final dog = BastionLinkWatchdog()..start(t0);
    dog.stop();
    dog.heard(at(1));
    expect(dog.silentAt(at(30)), isFalse);
    expect(dog.watching, isFalse);
  });

  group('coordinator', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

    test('a ready link that goes quiet is connected but silent, not disconnected', () async {
      final radio = MeshtasticRadioCoordinator(background: _NoopKeeper());
      addTearDown(radio.dispose);
      await pumpEventQueue();
      radio.checkLinkSilence(at(0));
      expect(radio.linkSilent, isFalse, reason: 'not connected');
      radio.connection
        ..beginConnect('Test radio')
        ..markConnected()
        ..beginSync()
        ..markReady();
      radio.checkLinkSilence(at(0));
      radio.checkLinkSilence(at(3));
      expect(radio.linkSilent, isFalse);
      radio.checkLinkSilence(at(5));
      radio.checkLinkSilence(at(7));
      expect(radio.linkSilent, isTrue);
      expect(radio.isReady, isTrue, reason: 'still connected');
      expect(radio.connectionLog.entries.last.text, contains('link silent'));
      radio.heardFromRadioForTest(at(8));
      radio.checkLinkSilence(at(8));
      expect(radio.linkSilent, isFalse);
    });

    test('a silent link reconnects by itself while an SOS is running', () async {
      final radio = MeshtasticRadioCoordinator(background: _NoopKeeper());
      addTearDown(radio.dispose);
      await pumpEventQueue();
      radio.connection
        ..beginConnect('Test radio')
        ..markConnected()
        ..beginSync()
        ..markReady();
      radio.checkLinkSilence(at(0));
      radio.checkLinkSilence(at(5));
      radio.checkLinkSilence(at(7));
      expect(radio.linkSilent, isTrue);
      expect(radio.connectionLog.entries.map((e) => e.text), isNot(contains('reconnecting a silent link for the SOS')),
          reason: 'without an SOS the user decides');
      await radio.trip.updatePlan(radio.trip.plan.copyWith(sosChannel: 1));
      await radio.trip.startSilentSos();
      radio.checkLinkSilence(at(7, 30));
      expect(radio.connectionLog.entries.map((e) => e.text), contains('reconnecting a silent link for the SOS'));
      await radio.trip.stopSos();
    });
  });
}
