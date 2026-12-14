import 'dart:typed_data';

import 'package:bastion/services/meshtastic_radio_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_ble/universal_ble.dart';

/// Scriptable stand-in for the native Bluetooth plugin.
class _FakeBle extends UniversalBlePlatform {
  bool reportConnect = true;
  bool failDiscovery = false;
  bool failSubscribe = false;
  Duration? lastConnectTimeout;
  int disconnects = 0;
  int reads = 0;

  @override
  Future<void> connect(
    String deviceId, {
    Duration? connectionTimeout,
    bool autoConnect = false,
    ConnectionPlatformConfig? platformConfig,
  }) async {
    lastConnectTimeout = connectionTimeout;
    if (reportConnect) updateConnection(deviceId, true);
  }

  @override
  Future<void> disconnect(String deviceId) async {
    disconnects++;
    updateConnection(deviceId, false);
  }

  @override
  Future<BleConnectionState> getConnectionState(String deviceId) async =>
      BleConnectionState.connected;

  @override
  Future<List<BleService>> discoverServices(
    String deviceId,
    bool withDescriptors, {
    DiscoverServicesPlatformConfig? platformConfig,
  }) async {
    if (failDiscovery) throw StateError('GATT error 133');
    return [BleService(MeshtasticBleGatt.service, [])];
  }

  @override
  Future<void> setNotifiable(
    String deviceId,
    String service,
    String characteristic,
    BleInputProperty bleInputProperty,
  ) async {
    if (failSubscribe && bleInputProperty != BleInputProperty.disabled) {
      throw StateError('CCCD write failed');
    }
  }

  @override
  Future<Uint8List> readValue(
    String deviceId,
    String service,
    String characteristic, {
    Duration? timeout,
  }) async {
    reads++;
    return Uint8List(0);
  }

  @override
  Future<void> writeValue(
    String deviceId,
    String service,
    String characteristic,
    Uint8List value,
    BleOutputProperty bleOutputProperty,
  ) async {}

  @override
  Future<int> requestMtu(String deviceId, int expectedMtu) async => expectedMtu;

  @override
  Future<void> stopScan() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _id = 'aa:bb:cc:dd:ee:ff';

void main() {
  late _FakeBle ble;

  setUp(() {
    ble = _FakeBle();
    UniversalBle.setInstance(ble);
  });

  test('a connect that never completes is cancelled natively', () async {
    ble.reportConnect = false;
    const deadline = Duration(milliseconds: 100);
    final transport = MeshtasticUniversalBleTransport(
      deviceId: _id,
      connectTimeout: deadline,
    );

    await expectLater(transport.connect(), throwsStateError);

    expect(ble.lastConnectTimeout, deadline);
    expect(ble.disconnects, 1);
    expect(transport.isConnected, isFalse);
  });

  test(
    'a failed service discovery disconnects and reports the cause',
    () async {
      ble.failDiscovery = true;
      final transport = MeshtasticUniversalBleTransport(deviceId: _id);

      await expectLater(
        transport.connect(),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('GATT error 133'),
          ),
        ),
      );
      expect(ble.disconnects, 1);
      expect(transport.isConnected, isFalse);
    },
  );

  test('a failed notification subscription leaves nothing listening', () async {
    ble.failSubscribe = true;
    final transport = MeshtasticUniversalBleTransport(deviceId: _id);

    await expectLater(transport.connect(), throwsStateError);
    ble.updateCharacteristicValue(
      _id,
      MeshtasticBleGatt.fromNum,
      Uint8List.fromList([1]),
      null,
    );
    await Future<void>.delayed(Duration.zero);

    expect(ble.reads, 0);
    expect(ble.disconnects, 1);
    expect(transport.isConnected, isFalse);
  });

  test('a connected link reports the radio dropping it', () async {
    final transport = MeshtasticUniversalBleTransport(deviceId: _id);
    await transport.connect();
    expect(transport.isConnected, isTrue);

    final lost = transport.linkLost.first;
    ble.updateConnection(_id, false);
    await lost.timeout(const Duration(seconds: 2));

    expect(transport.isConnected, isFalse);
  });
}
