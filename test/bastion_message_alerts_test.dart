import 'package:bastion/services/bastion_field_alerts.dart';
import 'package:bastion/services/bastion_background_service.dart';
import 'package:bastion/services/bastion_message_alerts.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:bastion/services/meshtastic_text_codec.dart';
import 'package:flutter_test/flutter_test.dart';

class _NoKeeper implements BastionBackgroundKeeper {
  @override
  Future<void> keepAlive({required String radioName, required bool reconnecting}) async {}
  @override
  Future<void> release() async {}
}

class _RecordingAlerts implements BastionMessageAlerts {
  final shown = <String>[];

  @override
  Future<void> show({
    required int packetId,
    required String sender,
    required String text,
    required bool isDirect,
    required int channel,
    int? replyDestination,
  }) async =>
      shown.add('${isDirect ? 'DM' : 'ch$channel'} $sender: $text');

  @override
  Future<void> showFieldAlert(BastionFieldAlert alert) async => shown.add('alert ${alert.title}');
}

void main() {
  group('notification replies', () {
    test('round-trip to the original sender and channel', () {
      final reply = BastionNotificationReply.parse('reply', BastionNotificationReply.payload(0xabc, 3), ' on my way ')!;
      expect((reply.destination, reply.channel, reply.text), (0xabc, 3, 'on my way'));
    });

    test('tapping the notification or an empty reply sends nothing', () {
      expect(BastionNotificationReply.parse(null, '1:0', 'hi'), isNull);
      expect(BastionNotificationReply.parse('reply', '1:0', '   '), isNull);
      expect(BastionNotificationReply.parse('other', '1:0', 'hi'), isNull);
    });

    test('a damaged target sends nothing', () {
      expect(BastionNotificationReply.parse('reply', null, 'hi'), isNull);
      expect(BastionNotificationReply.parse('reply', 'x:y', 'hi'), isNull);
    });
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  late _RecordingAlerts alerts;
  late MeshtasticRadioCoordinator radio;

  setUp(() {
    alerts = _RecordingAlerts();
    radio = MeshtasticRadioCoordinator(background: _NoKeeper(), alerts: alerts);
  });

  tearDown(() => radio.dispose());

  MeshtasticTextMessage message({required int to, int channel = 0}) => MeshtasticTextMessage(
        packetId: 5,
        from: 0xabcdef01,
        to: to,
        channel: channel,
        text: 'Camp at the ridge',
      );

  test('stays quiet while the app is in the foreground', () {
    radio.inForeground = true;
    radio.alertIncomingForTest(message(to: 0x1234));
    expect(alerts.shown, isEmpty);
  });

  test('notifies direct and channel messages in the background', () {
    radio.inForeground = false;
    radio.alertIncomingForTest(message(to: 0x1234));
    radio.alertIncomingForTest(message(to: MeshtasticTextCodec.broadcastNode, channel: 2));
    expect(alerts.shown, [
      'DM !abcdef01: Camp at the ridge',
      'ch2 !abcdef01: Camp at the ridge',
    ]);
  });

  test('a store-and-forward replay never alerts, even an old SOS', () {
    radio.inForeground = false;
    radio.alertIncomingForTest(const MeshtasticTextMessage(
      packetId: 6,
      from: 0xabcdef01,
      to: 0x1234,
      channel: 0,
      text: 'SOS need help at the ridge',
      replayed: true,
    ));
    expect(alerts.shown, isEmpty);
  });

  MeshtasticTextMessage safety(String text, {int to = 0x1234, int channel = 0, bool replayed = false}) =>
      MeshtasticTextMessage(
          packetId: 7, from: 0xabcdef01, to: to, channel: channel, text: text, replayed: replayed);

  test('a received SOS notifies urgently and says it is one, even with the app open', () {
    radio.inForeground = true;
    radio.alertIncomingForTest(safety('MECP/0/B01 P05 51.5007,-0.1246 fell on the ridge'));
    radio.alertIncomingForTest(safety('[NOTORYX SOS] Need help | 2026-12-19 14:05 UTC | No position',
        to: MeshtasticTextCodec.broadcastNode, channel: 2));
    expect(alerts.shown, [
      'DM SOS from !abcdef01: Distress beacon. The sender may not be able to answer.\n'
          'MECP/0/B01 P05 51.5007,-0.1246 fell on the ridge',
      'DM SOS from !abcdef01 • channel 2: [NOTORYX SOS] Need help | 2026-12-19 14:05 UTC | No position',
    ]);
  });

  test('a drill never reads as an SOS, and an all clear says so', () {
    radio.inForeground = true;
    radio.alertIncomingForTest(safety('MECP/0/B01 D01 P05 51.5007,-0.1246'));
    radio.alertIncomingForTest(safety('MECP/3/B03'));
    expect(alerts.shown, isEmpty, reason: 'only a real SOS notifies with the app open');
    radio.inForeground = false;
    radio.alertIncomingForTest(safety('MECP/0/B01 D01 P05 51.5007,-0.1246',
        to: MeshtasticTextCodec.broadcastNode, channel: 2));
    radio.alertIncomingForTest(safety('MECP/3/B03'));
    expect(alerts.shown, [
      startsWith('ch2 Drill from !abcdef01, not a real emergency: A practice beacon.'),
      startsWith('DM All clear from !abcdef01: The sender stopped their beacon'),
    ]);
  });

  test('a replayed beacon never alerts', () {
    radio.inForeground = false;
    radio.alertIncomingForTest(safety('MECP/0/B01', replayed: true));
    expect(alerts.shown, isEmpty);
  });

  test('local alerts are a no-op off Android', () async {
    await BastionLocalMessageAlerts().show(
      packetId: 1, sender: 'A', text: 'b', isDirect: true, channel: 0);
  });
}
