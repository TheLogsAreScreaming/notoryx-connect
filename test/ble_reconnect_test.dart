import 'package:bastion/services/bastion_ble_reconnect.dart';
import 'package:bastion/services/bastion_link_errors.dart';
import 'package:bastion/services/bastion_reconnect_supervisor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_ble/universal_ble.dart';

void main() {
  group('BastionBleReconnect', () {
    test('scans for the radio before every connect', () async {
      final events = <String>[];
      final reconnect = BastionBleReconnect(sighting: (id, _) async {
        events.add('scan $id');
        return true;
      });
      await reconnect.attempt(deviceId: 'AA', radioName: 'R', connect: () async => events.add('connect'));
      expect(events, ['scan AA', 'connect']);
      expect(reconnect.failures, 0);
    });

    test('still connects while the radio is unseen, until 6 failures in a row', () async {
      var connects = 0;
      final reconnect = BastionBleReconnect(sighting: (_, _) async => false);
      for (var i = 0; i < 6; i++) {
        expect(reconnect.scanOnly, isFalse);
        await expectLater(
          reconnect.attempt(deviceId: 'AA', radioName: 'R', connect: () async {
            connects++;
            throw StateError('timeout');
          }),
          throwsStateError,
        );
      }
      expect(connects, 6);
      expect(reconnect.scanOnly, isTrue);
      // Scan-only: no connect while the radio isn't seen.
      await expectLater(
        reconnect.attempt(deviceId: 'AA', radioName: 'R', connect: () async => connects++),
        throwsA(isA<BastionRadioNotSeen>()),
      );
      expect(connects, 6);
    });

    test('scan-only connects again once the radio is seen, and a success resets', () async {
      var seen = false;
      var connects = 0;
      final reconnect = BastionBleReconnect(sighting: (_, _) async => seen)..failures = 6;
      await expectLater(
        reconnect.attempt(deviceId: 'AA', radioName: 'R', connect: () async => connects++),
        throwsA(isA<BastionRadioNotSeen>()),
      );
      seen = true;
      await reconnect.attempt(deviceId: 'AA', radioName: 'R', connect: () async => connects++);
      expect(connects, 1);
      expect(reconnect.failures, 0);
      expect(reconnect.scanOnly, isFalse);
    });

    test('a scan that cannot run does not block a connect', () async {
      var connects = 0;
      final reconnect = BastionBleReconnect(sighting: (_, _) async => throw StateError('no permission'));
      await reconnect.attempt(deviceId: 'AA', radioName: 'R', connect: () async => connects++);
      expect(connects, 1);
    });

    test('a scan that cannot run still connects when tries are scan-only', () async {
      var connects = 0;
      final reconnect = BastionBleReconnect(sighting: (_, _) async => throw StateError('location off'))
        ..failures = 6;
      await reconnect.attempt(deviceId: 'AA', radioName: 'R', connect: () async => connects++);
      expect(connects, 1);
      expect(reconnect.failures, 0);
    });
  });

  group('lost pairing', () {
    test('is recognised from universal_ble codes and platform wording', () {
      expect(
        BastionBondLost.matches(StateError('BLE connection stage failed for AA: ${UniversalBleException(code: UniversalBleErrorCode.insufficientAuthentication, message: 'x')}')),
        isTrue,
      );
      expect(BastionBondLost.matches(Exception('Peer removed pairing information')), isTrue);
      expect(BastionBondLost.matches(Exception('status 137 GATT_AUTH_FAIL')), isTrue);
      expect(BastionBondLost.matches(UniversalBleException(code: UniversalBleErrorCode.notPaired, message: '')), isTrue);
    });

    test('ordinary failures are not taken for a lost pairing', () {
      expect(BastionBondLost.matches(StateError('Native BLE connect did not complete for AA')), isFalse);
      expect(BastionBondLost.matches(UniversalBleException(code: UniversalBleErrorCode.connectionTimeout, message: 'timeout')), isFalse);
      expect(BastionBondLost.matches(UniversalBleException(code: UniversalBleErrorCode.pairingCancelled, message: '')), isFalse);
      expect(BastionBondLost.matches(const BastionRadioNotSeen('R')), isFalse);
    });

    test('stops the reconnect supervisor for good', () async {
      var tries = 0;
      final supervisor = BastionReconnectSupervisor(
        reconnect: () async {
          tries++;
          throw const BastionBondLost('re-pair');
        },
        mayReconnect: () => true,
        wait: (_) async {},
      );
      expect(await supervisor.recover(), isFalse);
      expect(tries, 1);
      expect(supervisor.stoppedForGood, isTrue);
      expect(await supervisor.keepTrying(), isFalse);
      expect(tries, 1);
    });
  });
}
