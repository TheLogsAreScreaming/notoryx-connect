import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bastion/generated/meshtastic/mesh.pb.dart' as pb;
import 'package:bastion/generated/meshtastic/portnums.pbenum.dart';
import 'package:bastion/services/bastion_bot_guard.dart';
import 'package:bastion/services/meshtastic_connection_controller.dart';
import 'package:bastion/services/meshtastic_messaging_service.dart';
import 'package:bastion/services/meshtastic_radio_session.dart';
import 'package:bastion/services/meshtastic_radio_transport.dart';
import 'package:bastion/services/meshtastic_text_codec.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class _FakeTransport implements MeshtasticRadioTransport {
  final sent = <Uint8List>[];
  final controller = StreamController<Uint8List>.broadcast();
  bool connected = false;

  @override
  Stream<Uint8List> get fromRadio => controller.stream;
  @override
  bool get isConnected => connected;
  @override
  Future<void> connect() async => connected = true;
  @override
  Future<void> disconnect() async => connected = false;
  @override
  Future<void> sendToRadio(Uint8List envelope) async => sent.add(envelope);
}

const me = 0x10;

pb.MeshPacket _dm(String text, {required int id, int bitfield = 0}) =>
    pb.MeshPacket(
      from: 0x22,
      to: me,
      id: id,
      rxTime: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      decoded: pb.Data(
        portnum: PortNum.TEXT_MESSAGE_APP,
        payload: utf8.encode(text),
        bitfield: bitfield == 0 ? null : bitfield,
      ),
    );

void main() {
  test('the codec sets bit 2 of Data.bitfield only for automated sends', () {
    final bot = pb.ToRadio.fromBuffer(MeshtasticTextCodec.toRadioText(
            text: 'auto', destination: 1, packetId: 3, automation: true))
        .packet;
    expect(bot.decoded.bitfield, 4);
    final person = pb.ToRadio.fromBuffer(
            MeshtasticTextCodec.toRadioText(text: 'hi', destination: 1, packetId: 3))
        .packet;
    expect(person.decoded.hasBitfield(), isFalse);
  });

  test('the decoder reads is_automation and ignores the other bits', () {
    expect(
        MeshtasticTextCodec.decodeMeshPacket(
                _dm('x', id: 1, bitfield: 4 | 1).writeToBuffer())!
            .isAutomation,
        isTrue);
    expect(
        MeshtasticTextCodec.decodeMeshPacket(
                _dm('x', id: 1, bitfield: 1 | 2).writeToBuffer())!
            .isAutomation,
        isFalse);
  });

  test('the flag survives saving a message and a queued send', () {
    final message = BastionChatMessage(
        packetId: 1, from: 2, to: 3, channel: 0, text: 'auto',
        timestamp: DateTime.utc(2026), direction: BastionMessageDirection.incoming,
        deliveryState: BastionDeliveryState.received, isAutomation: true);
    final copy = BastionChatMessage.fromJson(
        jsonDecode(jsonEncode(message.toJson())) as Map<String, Object?>);
    expect(copy.isAutomation, isTrue);
    expect(copy.copyWith(deliveryState: BastionDeliveryState.failed).isAutomation, isTrue);
    final pending = PendingTextMessage.fromJson(jsonDecode(jsonEncode(
            const PendingTextMessage(
                    text: 'a', destination: 2, channel: 0, packetId: 5, isAutomation: true)
                .toJson()))
        as Map<String, Object?>);
    expect(pending.isAutomation, isTrue);
    expect(pending.copyWith(held: true).isAutomation, isTrue);
  });

  group('Bot Mode', () {
    late _FakeTransport transport;
    late MeshtasticConnectionController connection;
    late MeshtasticMessagingService messaging;

    setUp(() async {
      SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
      await BastionBotGuard.instance.update(quiet: false);
      transport = _FakeTransport();
      connection = MeshtasticConnectionController();
      final session = MeshtasticRadioSession(transport: transport, connection: connection);
      var nextId = 100;
      messaging = MeshtasticMessagingService(
          session: session, connection: connection, packetIdFactory: () => nextId++);
      await session.connect(deviceName: 'Field Radio');
      await messaging.start();
      connection.markReady();
      messaging.configureBot(enabled: true, reply: 'Away', nodeNum: me);
    });

    Future<void> receive(pb.MeshPacket packet) async {
      transport.controller.add(pb.FromRadio(packet: packet).writeToBuffer());
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    test('never answers a message flagged as automated, and shows it as one',
        () async {
      await receive(_dm('anyone there?', id: 7, bitfield: 4));
      expect(transport.sent, isEmpty);
      expect(messaging.messages.single.isAutomation, isTrue);
    });

    test('marks its own reply as automated', () async {
      await receive(_dm('anyone there?', id: 8));
      expect(transport.sent, hasLength(1));
      final reply = pb.ToRadio.fromBuffer(transport.sent.single).packet;
      expect(utf8.decode(reply.decoded.payload), startsWith('NOTORYX:'));
      expect(reply.decoded.bitfield & 4, 4);
      final stored = messaging.messages.last;
      expect(stored.direction, BastionMessageDirection.outgoing);
      expect(stored.isAutomation, isTrue);
    });
  });
}
