import 'package:bastion/services/bastion_connection_doctor.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('reconnect messages', () {
    test('give up message is plain and still reads as gave up', () {
      final m = MeshtasticRadioCoordinator.giveUpMessage(
        'Test Radio',
        6,
        const Duration(minutes: 2),
      );
      expect(
        m,
        "Can't reach Test Radio. Reconnect gave up after 6 tries; "
        'it may be off or out of range. Still trying: next try in about 2 min.',
      );
      expect(m, isNot(contains('Bad state')));
      expect(m, isNot(contains('Exception')));
      expect(
        m,
        isNot(
          matches(
            RegExp(r'([0-9a-f]{2}:){5}[0-9a-f]{2}', caseSensitive: false),
          ),
        ),
      );
      expect(BastionConnectionDoctor.classify(m), FailureCause.gaveUp);
    });

    test('short waits are in seconds', () {
      final m = MeshtasticRadioCoordinator.giveUpMessage(
        'Test Radio',
        6,
        const Duration(seconds: 30),
      );
      expect(m, endsWith('next try in 30 s.'));
    });

    test('Bluetooth off message has no Bad state prefix', () {
      final m = MeshtasticRadioCoordinator.bluetoothOffMessage('Test Radio');
      expect(m, startsWith('Bluetooth is off.'));
      expect(BastionConnectionDoctor.classify(m), FailureCause.bluetoothOff);
    });
  });
}
