import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bastion/generated/meshtastic/mesh.pb.dart' as pb;
import 'package:bastion/services/bastion_contact_refresh.dart';
import 'package:bastion/services/bastion_firmware.dart';
import 'package:bastion/services/meshtastic_connection_controller.dart';
import 'package:bastion/services/meshtastic_messaging_service.dart';
import 'package:bastion/services/meshtastic_radio_session.dart';
import 'package:bastion/services/meshtastic_radio_transport.dart';
import 'package:flutter_test/flutter_test.dart';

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

void main() {
  final now = DateTime(2026, 12, 13, 12);
  final key = base64Encode(List.filled(32, 7));

  group('BastionContactRefresh', () {
    test('only firmware 2.7.12 and newer gets add_contact', () {
      bool claim(String? fw) => BastionContactRefresh()
          .claim(nodeNum: 5, localNodeNum: 1, firmwareVersion: fw, now: now);
      expect(claim('2.7.11.abc'), isFalse);
      expect(claim('2.7.12.abc'), isTrue);
      expect(claim('2.8.3.65961e2'), isTrue);
      expect(claim(null), isFalse);
      expect(claim('garbage'), isFalse);
    });

    test('is rate-limited per recipient', () {
      final refresh = BastionContactRefresh();
      bool claim(int node, DateTime at) => refresh.claim(
          nodeNum: node, localNodeNum: 1, firmwareVersion: '2.8.3', now: at);
      expect(claim(5, now), isTrue);
      expect(claim(5, now.add(const Duration(minutes: 9))), isFalse);
      expect(claim(6, now.add(const Duration(minutes: 9))), isTrue);
      expect(claim(5, now.add(const Duration(minutes: 10))), isTrue);
      refresh.forget(5);
      expect(claim(5, now.add(const Duration(minutes: 11))), isTrue);
      refresh.reset();
      expect(claim(6, now.add(const Duration(minutes: 11))), isTrue);
    });

    test('never for broadcast, nobody, or this radio', () {
      final refresh = BastionContactRefresh();
      for (final n in [0, 0xffffffff, 1]) {
        expect(
            refresh.claim(
                nodeNum: n, localNodeNum: 1, firmwareVersion: '2.8.3', now: now),
            isFalse);
      }
    });

    test('sends only a remembered, unchanged, 32-byte key', () {
      expect(BastionContactRefresh.keyToSend(rememberedKey: key, keyChanged: false),
          hasLength(32));
      expect(BastionContactRefresh.keyToSend(rememberedKey: key, keyChanged: true),
          isNull);
      expect(BastionContactRefresh.keyToSend(rememberedKey: null, keyChanged: false),
          isNull);
      expect(
          BastionContactRefresh.keyToSend(
              rememberedKey: base64Encode([1, 2, 3]), keyChanged: false),
          isNull);
      expect(
          BastionContactRefresh.keyToSend(rememberedKey: '%%%', keyChanged: false),
          isNull);
    });
  });

  test('BastionFirmware.atLeast compares major, minor and patch', () {
    expect(BastionFirmware.atLeast('2.7.12.abc', (2, 7, 12)), isTrue);
    expect(BastionFirmware.atLeast('2.7.9', (2, 7, 12)), isFalse);
    expect(BastionFirmware.atLeast('3.0', (2, 7, 12)), isTrue);
    expect(BastionFirmware.atLeast(null, (2, 7, 12)), isFalse);
  });

  group('messaging hook', () {
    late _FakeTransport transport;
    late MeshtasticMessagingService messaging;
    final calls = <String>[];

    setUp(() async {
      calls.clear();
      transport = _FakeTransport();
      final connection = MeshtasticConnectionController();
      final session = MeshtasticRadioSession(transport: transport, connection: connection);
      messaging = MeshtasticMessagingService(
          session: session, connection: connection, packetIdFactory: () => 42);
      await session.connect(deviceName: 'Field Radio');
      await messaging.start();
      connection.markReady();
    });

    test('runs before a direct message goes to the radio', () async {
      messaging.beforeDirectSend = (node) async {
        calls.add('contact $node, sent ${transport.sent.length}');
      };
      await messaging.sendText(text: 'hi', destination: 0x22);
      expect(calls, ['contact 34, sent 0']);
      expect(transport.sent, hasLength(1));
      expect(pb.ToRadio.fromBuffer(transport.sent.single).packet.to, 0x22);
    });

    test('is skipped for channel messages', () async {
      messaging.beforeDirectSend = (node) async => calls.add('$node');
      await messaging.sendText(text: 'hi all');
      expect(calls, isEmpty);
      expect(transport.sent, hasLength(1));
    });

    test('a failing or slow refresh never stops the message', () async {
      messaging.beforeDirectSend = (_) async => throw StateError('refused');
      await messaging.sendText(text: 'one', destination: 0x22);
      expect(transport.sent, hasLength(1));

      messaging
        ..beforeDirectSendLimit = const Duration(milliseconds: 20)
        ..beforeDirectSend = (_) => Completer<void>().future;
      await messaging.sendText(text: 'two', destination: 0x22);
      expect(transport.sent, hasLength(2));
    });
  });
}
