import 'dart:async';
import 'dart:typed_data';

import 'package:bastion/services/bastion_background_service.dart';
import 'package:bastion/services/bastion_bluetooth_state.dart';
import 'package:bastion/services/meshtastic_ble_discovery.dart';
import 'package:bastion/services/meshtastic_connection_controller.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:bastion/services/meshtastic_radio_transport.dart';
import 'package:flutter_test/flutter_test.dart';

class _BluetoothOn implements BluetoothAvailability {
  @override
  Future<bool> isOn() async => true;

  @override
  Stream<bool> get changes => const Stream.empty();
}

class _NoKeeper implements BastionBackgroundKeeper {
  @override
  Future<void> keepAlive({
    required String radioName,
    required bool reconnecting,
  }) async {}

  @override
  Future<void> release() async {}
}

/// A radio whose link only comes up when the test opens [gate], and which
/// answers the config request so the handshake can finish.
class _GatedTransport implements MeshtasticLinkTransport {
  final gate = Completer<void>();
  final connectStarted = Completer<void>();
  final _inbound = StreamController<Uint8List>.broadcast();
  final _linkLost = StreamController<void>.broadcast();
  bool connected = false;
  int disconnects = 0;

  @override
  Stream<Uint8List> get fromRadio => _inbound.stream;

  @override
  Stream<void> get linkLost => _linkLost.stream;

  @override
  bool get isConnected => connected;

  @override
  Future<void> connect() async {
    connectStarted.complete();
    await gate.future;
    connected = true;
  }

  @override
  Future<void> disconnect() async {
    disconnects++;
    connected = false;
  }

  @override
  Future<void> sendToRadio(Uint8List envelope) async {
    // want_config_id (field 3) → reply with config_complete_id (field 7).
    if (envelope.length >= 2 && envelope.first == 0x18) {
      final id = _decodeVarint(envelope, 1);
      scheduleMicrotask(
        () => _inbound.add(Uint8List.fromList([0x38, ..._encodeVarint(id)])),
      );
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
  while (remaining >= 0x80) {
    out.add((remaining & 0x7f) | 0x80);
    remaining >>= 7;
  }
  out.add(remaining);
  return out;
}

const _device = MeshtasticBleDevice(
  id: 'AA:BB',
  name: 'Trail Radio',
  rssi: -60,
  advertisedServices: [],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'disconnect pressed while connecting closes the link once it opens',
    () async {
      final transport = _GatedTransport();
      final radio = MeshtasticRadioCoordinator(
        background: _NoKeeper(),
        bluetooth: _BluetoothOn(),
        transportFactory: (_) => transport,
      );
      addTearDown(radio.dispose);

      final connecting = radio.connect(_device);
      await transport.connectStarted.future;

      await radio.disconnect();
      transport.gate.complete();
      await connecting;

      expect(transport.connected, isFalse);
      expect(transport.disconnects, greaterThan(0));
      expect(radio.connection.state, MeshtasticConnectionState.disconnected);
    },
  );
}
