import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bastion/services/meshtastic_stream_transport.dart';
import 'package:bastion/services/meshtastic_usb_transport.dart';
import 'package:flutter_test/flutter_test.dart';

const _beatEvery = Duration(milliseconds: 40);

final _beatFrame = MeshtasticStreamFramer.frame(meshtasticHeartbeat);

/// Counts complete heartbeat frames in raw bytes sent to the radio.
int _beats(List<int> bytes) {
  var count = 0;
  for (final payload in MeshtasticStreamFramer().add(bytes)) {
    if (_sameBytes(payload, meshtasticHeartbeat)) count++;
  }
  return count;
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class _FakePort implements UsbSerialPortHandle {
  final input$ = StreamController<Uint8List>();
  final written = <int>[];
  Object? writeError;

  @override
  Stream<Uint8List> get input => input$.stream;

  @override
  Future<void> write(Uint8List data) async {
    if (writeError != null) throw writeError!;
    written.addAll(data);
  }

  @override
  Future<void> close() async {}
}

class _FakeUsb implements UsbSerialGateway {
  final port = _FakePort();

  @override
  Future<List<UsbRadioInfo>> list() async => const [];

  @override
  Future<UsbSerialPortHandle> open(int deviceId) async => port;

  @override
  Stream<int> get detached => const Stream.empty();
}

void main() {
  test('the heartbeat is a ToRadio heartbeat', () {
    // Field 7 (heartbeat), length-delimited, empty message.
    expect(meshtasticHeartbeat, [0x3a, 0x00]);
    expect(_beatFrame, [0x94, 0xC3, 0, 2, 0x3a, 0x00]);
  });

  group('TCP', () {
    test('sends heartbeats while open and stops after disconnect', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final fromClient = <int>[];
      server.listen((peer) => peer.listen(fromClient.addAll));

      final transport = MeshtasticTcpTransport(
        host: '127.0.0.1',
        port: server.port,
        heartbeatEvery: _beatEvery,
      );
      await transport.connect();
      await Future<void>.delayed(_beatEvery * 4);
      expect(_beats(fromClient), greaterThanOrEqualTo(2));

      await transport.disconnect();
      await Future<void>.delayed(_beatEvery);
      final afterClose = _beats(fromClient);
      await Future<void>.delayed(_beatEvery * 3);
      expect(_beats(fromClient), afterClose);
    });
  });

  group('USB', () {
    test('sends heartbeats while open and stops after disconnect', () async {
      final usb = _FakeUsb();
      final transport = MeshtasticUsbTransport(
        deviceId: 7,
        gateway: usb,
        wakeDelay: Duration.zero,
        heartbeatEvery: _beatEvery,
      );
      await transport.connect();
      await Future<void>.delayed(_beatEvery * 4);
      expect(_beats(usb.port.written), greaterThanOrEqualTo(2));

      await transport.disconnect();
      final afterClose = _beats(usb.port.written);
      await Future<void>.delayed(_beatEvery * 3);
      expect(_beats(usb.port.written), afterClose);
    });

    test(
      'a heartbeat that cannot be written reports the link as lost',
      () async {
        final usb = _FakeUsb();
        final transport = MeshtasticUsbTransport(
          deviceId: 7,
          gateway: usb,
          wakeDelay: Duration.zero,
          heartbeatEvery: _beatEvery,
        );
        final lost = transport.linkLost.first;
        await transport.connect();

        usb.port.writeError = StateError('cable fault');
        await lost.timeout(const Duration(seconds: 2));
        expect(transport.isConnected, isFalse);
      },
    );
  });
}
