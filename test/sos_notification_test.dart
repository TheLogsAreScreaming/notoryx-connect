import 'dart:convert';

import 'package:bastion/services/bastion_background_service.dart';
import 'package:bastion/services/bastion_trip.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _sending = 'NOTORYX Connect keeps sending your SOS until a contact replies.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

  test('the notification stops saying the SOS is being sent once someone replies', () {
    final service = BastionForegroundService()..showSos(active: true);
    expect(service.title, 'SOS active');
    expect(service.text, _sending);

    service.showSos(active: true, answeredBy: 'Alice');
    expect(service.title, 'SOS answered');
    expect(service.text, 'Alice replied. Repeats stopped.');

    service.showSos(active: false, answeredBy: 'Alice');
    expect(service.title, startsWith('Connected to'));

    // The old reply never answers a new SOS.
    service.showSos(active: true);
    expect(service.title, 'SOS active');
    expect(service.text, _sending);
  });

  Future<BastionForegroundService> load(SosState sos) async {
    await SharedPreferencesAsync().setString('bastion.trip.v1', jsonEncode({
      'plan': const TripPlan(members: [0xa1]).toJson(),
      'checkIns': <Object?>[],
      'sos': sos.toJson(),
    }));
    final service = BastionForegroundService();
    final radio = MeshtasticRadioCoordinator(background: service);
    addTearDown(radio.dispose);
    await radio.trip.load();
    return service;
  }

  final at = DateTime.now().toUtc();

  test('the radio passes on who replied, also after a restart', () async {
    final waiting = await load(SosState(active: true, startedAt: at, lastSentAt: at, sends: 1));
    expect(waiting.title, 'SOS active');
    final answered = await load(
        SosState(active: true, startedAt: at, lastSentAt: at, sends: 2, acknowledgedBy: 'Alice'));
    expect(answered.title, 'SOS answered');
    expect(answered.text, 'Alice replied. Repeats stopped.');
  });

  test('a silent SOS never shows, answered or not', () async {
    for (final by in [null, 'Alice']) {
      final service = await load(SosState(
          active: true, startedAt: at, lastSentAt: at, sends: 1, silent: true, acknowledgedBy: by));
      expect(service.title, startsWith('Connected to'));
      expect(service.text, isNot(contains('SOS')));
    }
  });
}
