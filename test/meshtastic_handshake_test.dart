import 'dart:async';
import 'dart:typed_data';

import 'package:bastion/services/meshtastic_connection_controller.dart';
import 'package:bastion/services/meshtastic_handshake.dart';
import 'package:bastion/services/meshtastic_phoneapi_codec.dart';
import 'package:bastion/services/meshtastic_radio_session.dart';
import 'package:bastion/services/meshtastic_radio_transport.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

class HandshakeTransport implements MeshtasticRadioTransport {
  final inbound = StreamController<Uint8List>.broadcast();
  final sent = <Uint8List>[];
  bool connected = false;

  @override
  Stream<Uint8List> get fromRadio => inbound.stream;
  @override
  bool get isConnected => connected;
  @override
  Future<void> connect() async => connected = true;
  @override
  Future<void> disconnect() async => connected = false;

  @override
  Future<void> sendToRadio(Uint8List envelope) async {
    sent.add(envelope);
    if (envelope.length >= 2 && envelope.first == 0x18) {
      final id = _decodeVarint(envelope, 1);
      scheduleMicrotask(() {
        inbound.add(Uint8List.fromList([0x38, ..._encodeVarint(id)]));
      });
    }
  }
}

int _decodeVarint(Uint8List bytes, int offset) {
  var value = 0;
  var shift = 0;
  while (offset < bytes.length) {
    final byte = bytes[offset++];
    value |= (byte & 0x7f) << shift;
    if ((byte & 0x80) == 0) return value;
    shift += 7;
  }
  throw StateError('bad varint');
}

List<int> _encodeVarint(int value) {
  final out = <int>[];
  var remaining = value;
  do {
    var byte = remaining & 0x7f;
    remaining >>= 7;
    if (remaining != 0) byte |= 0x80;
    out.add(byte);
  } while (remaining != 0);
  return out;
}

/// A radio scripted by the test: it records writes and only answers what the
/// test pushes into [inbound].
class ScriptedTransport implements MeshtasticRadioTransport {
  final inbound = StreamController<Uint8List>.broadcast(sync: true);
  final sent = <Uint8List>[];
  void Function(Uint8List envelope)? onSend;
  bool connected = false;

  @override
  Stream<Uint8List> get fromRadio => inbound.stream;
  @override
  bool get isConnected => connected;
  @override
  Future<void> connect() async => connected = true;
  @override
  Future<void> disconnect() async => connected = false;
  @override
  Future<void> sendToRadio(Uint8List envelope) async {
    sent.add(envelope);
    onSend?.call(envelope);
  }

  int countWantConfig(int nonce) => sent
      .where((e) => _listEquals(e, MeshtasticPhoneApiCodec.wantConfig(nonce)))
      .length;
}

bool _listEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Uint8List _complete(int nonce) =>
    Uint8List.fromList([0x38, ..._encodeVarint(nonce)]);
// FromRadio.my_info (field 3) carrying my_node_num = 1.
final _myInfo = Uint8List.fromList([0x1a, 0x02, 0x08, 0x01]);
// FromRadio.node_info (field 4) with an empty NodeInfo.
final _nodeInfo = Uint8List.fromList([0x22, 0x00]);
final _rebooted = Uint8List.fromList([0x40, 0x01]);
// A FromRadio with an empty mesh packet: traffic, not part of the dump.
final _meshPacket = Uint8List.fromList([0x12, 0x00]);

class _DrainableTransport extends HandshakeTransport
    implements MeshtasticDrainableTransport {
  int drains = 0;
  @override
  void drainNow() => drains++;
}

void main() {
  test('a BLE-style transport is drained once more after the handshake', () async {
    final transport = _DrainableTransport();
    final connection = MeshtasticConnectionController();
    final session = MeshtasticRadioSession(transport: transport, connection: connection);
    await session.connect(deviceName: 'Radio');
    final handshake = MeshtasticHandshake(
        session: session, connection: connection, settleDelay: Duration.zero);
    await handshake.synchronize();
    expect(connection.state, MeshtasticConnectionState.ready);
    expect(transport.drains, 1);
    await handshake.dispose();
  });

  group('handshake watchdog', () {
    late ScriptedTransport transport;
    late MeshtasticConnectionController connection;
    late MeshtasticRadioSession session;

    MeshtasticHandshake build() => MeshtasticHandshake(
          session: session,
          connection: connection,
          settleDelay: Duration.zero,
        );

    void setUpRadio(FakeAsync async) {
      transport = ScriptedTransport();
      connection = MeshtasticConnectionController();
      session = MeshtasticRadioSession(
        transport: transport,
        connection: connection,
      );
      session.connect(deviceName: 'Test');
      async.flushMicrotasks();
    }

    test('a long node dump that keeps arriving is not cut off', () {
      fakeAsync((async) {
        setUpRadio(async);
        transport.onSend = (e) {
          if (_listEquals(e, MeshtasticPhoneApiCodec.wantConfig(69420))) {
            scheduleMicrotask(() {
              transport.inbound
                ..add(_myInfo)
                ..add(_complete(69420));
            });
          }
        };
        Object? error;
        var done = false;
        build().synchronize().then((_) => done = true, onError: (e) => error = e);
        async.flushMicrotasks();
        // Stream a node every 5 s for 90 s: far longer than the 20 s stall
        // timeout, but never silent for 20 s.
        for (var i = 0; i < 18; i++) {
          async.elapse(const Duration(seconds: 5));
          transport.inbound.add(_nodeInfo);
        }
        transport.inbound.add(_complete(69421));
        async.elapse(const Duration(milliseconds: 10));
        expect(error, isNull);
        expect(done, isTrue);
        expect(connection.state, MeshtasticConnectionState.ready);
      });
    });

    test('a silent stage fails after the stall timeout', () {
      fakeAsync((async) {
        setUpRadio(async);
        Object? error;
        build().synchronize().catchError((Object e) => error = e);
        async.elapse(const Duration(seconds: 19));
        expect(error, isNull);
        async.elapse(const Duration(seconds: 2));
        expect(error, isA<TimeoutException>());
        expect(connection.state, MeshtasticConnectionState.error);
      });
    });

    test('want_config is re-sent every 3 s until my_info arrives', () {
      fakeAsync((async) {
        setUpRadio(async);
        final handshake = build();
        var done = false;
        handshake.synchronize().then((_) => done = true);
        async.flushMicrotasks();
        expect(transport.countWantConfig(69420), 1);
        async.elapse(const Duration(seconds: 3));
        expect(transport.countWantConfig(69420), 2);
        async.elapse(const Duration(seconds: 3));
        expect(transport.countWantConfig(69420), 3);
        // The radio finally answers: re-sends stop.
        transport.inbound.add(_myInfo);
        async.elapse(const Duration(seconds: 9));
        expect(transport.countWantConfig(69420), 3);
        transport.inbound.add(_complete(69420));
        async.elapse(const Duration(milliseconds: 10));
        transport.inbound.add(_complete(69421));
        async.elapse(const Duration(milliseconds: 10));
        expect(done, isTrue);
        expect(handshake.resends, 2);
      });
    });

    test('a dump already arriving without my_info is not restarted', () {
      fakeAsync((async) {
        setUpRadio(async);
        final handshake = build();
        handshake.synchronize().ignore();
        async.flushMicrotasks();
        // my_info was lost on a slow link, but the rest of the dump comes.
        transport.inbound.add(_nodeInfo);
        async.elapse(const Duration(seconds: 12));
        expect(transport.countWantConfig(69420), 1);
        expect(handshake.resends, 0);
      });
    });

    test('a resend waits while the radio is still sending something', () {
      fakeAsync((async) {
        setUpRadio(async);
        final handshake = build();
        handshake.synchronize().ignore();
        async.flushMicrotasks();
        // Mesh traffic left in the mailbox keeps arriving for 5 s.
        for (var i = 0; i < 5; i++) {
          async.elapse(const Duration(seconds: 1));
          transport.inbound.add(_meshPacket);
        }
        // The ticks at 3 s and 6 s each saw something arrive, so neither asked.
        async.elapse(const Duration(seconds: 1, milliseconds: 500));
        expect(transport.countWantConfig(69420), 1);
        // Then 3 s of silence: the tick at 9 s asks again.
        async.elapse(const Duration(seconds: 3));
        expect(transport.countWantConfig(69420), 2);
      });
    });

    test('a reboot notice before my_info asks again instead of failing', () {
      fakeAsync((async) {
        setUpRadio(async);
        Object? error;
        build().synchronize().catchError((Object e) => error = e);
        async.flushMicrotasks();
        transport.inbound.add(_rebooted);
        async.flushMicrotasks();
        expect(error, isNull);
        expect(transport.countWantConfig(69420), 2);
      });
    });

    test('a reboot after my_info still fails the handshake', () {
      fakeAsync((async) {
        setUpRadio(async);
        Object? error;
        build().synchronize().catchError((Object e) => error = e);
        async.flushMicrotasks();
        transport.inbound
          ..add(_myInfo)
          ..add(_rebooted);
        async.flushMicrotasks();
        expect(error, isA<StateError>());
      });
    });

    test('a stream that never completes stops at the overall cap', () {
      fakeAsync((async) {
        setUpRadio(async);
        Object? error;
        build().synchronize().catchError((Object e) => error = e);
        async.flushMicrotasks();
        transport.inbound.add(_myInfo);
        for (var i = 0; i < 40 && error == null; i++) {
          async.elapse(const Duration(seconds: 5));
          transport.inbound.add(_nodeInfo);
        }
        expect(error, isA<TimeoutException>());
        expect('$error', contains('within 180 s'));
      });
    });
  });

  test('PhoneAPI codec encodes config request and decodes completion', () {
    expect(
      MeshtasticPhoneApiCodec.wantConfig(69420),
      orderedEquals([0x18, 0xac, 0x9e, 0x04]),
    );

    final decoded = MeshtasticPhoneApiCodec.decodeFromRadio(
      Uint8List.fromList([0x08, 0x09, 0x38, 0xad, 0x9e, 0x04]),
    );
    expect(decoded.id, 9);
    expect(decoded.kind, FromRadioPayloadKind.configCompleteId);
    expect(decoded.configCompleteId, 69421);
  });

  test('two-stage handshake reaches ready state', () async {
    final transport = HandshakeTransport();
    final connection = MeshtasticConnectionController();
    final session = MeshtasticRadioSession(
      transport: transport,
      connection: connection,
    );
    await session.connect(deviceName: 'Bastion Test Radio');

    final handshake = MeshtasticHandshake(
      session: session,
      connection: connection,
      settleDelay: Duration.zero,
      timeout: const Duration(seconds: 1),
    );
    await handshake.synchronize();

    expect(connection.state, MeshtasticConnectionState.ready);
    expect(transport.sent.length, 3);
    expect(transport.sent.first,
        orderedEquals(MeshtasticPhoneApiCodec.wantConfig(69420)));
    expect(transport.sent.last,
        orderedEquals(MeshtasticPhoneApiCodec.wantConfig(69421)));

    await handshake.dispose();
    await session.dispose();
    await transport.inbound.close();
  });

  test('codec decodes local node number from MyNodeInfo', () {
    final nodeNum = MeshtasticPhoneApiCodec.decodeMyNodeNum(
      Uint8List.fromList([0x08, 0x96, 0x01]),
    );
    expect(nodeNum, 150);
  });

  test('codec recognizes rebooted signal', () {
    final decoded = MeshtasticPhoneApiCodec.decodeFromRadio(
      Uint8List.fromList([0x40, 0x01]),
    );
    expect(decoded.rebooted, isTrue);
  });
}
