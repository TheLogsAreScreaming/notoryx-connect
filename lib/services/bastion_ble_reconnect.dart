import 'dart:async';

import 'package:universal_ble/universal_ble.dart';

import 'bastion_link_errors.dart';
import 'meshtastic_radio_transport.dart';

/// Looks for one radio in a short Bluetooth scan: whether [deviceId] was seen
/// within [timeout].
typedef BastionBleSighting = Future<bool> Function(String deviceId, Duration timeout);

/// The radio did not show up in the scan before a reconnect try.
class BastionRadioNotSeen implements Exception {
  const BastionRadioNotSeen(this.radioName);
  final String radioName;
  @override
  String toString() => "$radioName wasn't seen nearby.";
}

/// Reconnect hygiene for a paired Bluetooth radio (after Meshtastic-Android
/// #5912/#6871/#5967 and Meshtastic-Apple #2442):
///
/// * every automatic try starts with a short scan for that radio, so the
///   phone's view of it is fresh before connecting;
/// * after [scanOnlyAfter] failures in a row, tries only scan, and connect
///   once the radio is seen again, instead of opening connections to a radio
///   that is off or out of range;
/// * a lost pairing ([BastionBondLost]) ends the tries; the person re-pairs.
class BastionBleReconnect {
  BastionBleReconnect({
    BastionBleSighting? sighting,
    this.scanOnlyAfter = 6,
    this.scanFor = const Duration(seconds: 8),
  }) : _sighting = sighting ?? universalBleSighting;

  final BastionBleSighting _sighting;
  final int scanOnlyAfter;
  final Duration scanFor;

  /// Failed tries in a row since the last good connection.
  int failures = 0;

  /// Whether tries now only scan until the radio is seen.
  bool get scanOnly => failures >= scanOnlyAfter;

  /// Scans for [deviceId], then runs [connect] unless tries are scan-only and
  /// the radio wasn't seen. Errors from [connect] are rethrown.
  Future<void> attempt({
    required String deviceId,
    required String radioName,
    required Future<void> Function() connect,
  }) async {
    bool seen;
    try {
      seen = await _sighting(deviceId, scanFor);
    } catch (_) {
      // Scanning unavailable (permissions, location off, another scan):
      // don't let that block a connect the phone may still manage, even
      // when tries are scan-only.
      seen = true;
    }
    if (!seen && scanOnly) {
      failures++;
      throw BastionRadioNotSeen(radioName);
    }
    try {
      await connect();
      failures = 0;
    } catch (_) {
      failures++;
      rethrow;
    }
  }

  void reset() => failures = 0;

  /// A scan filtered to the Meshtastic service that ends as soon as
  /// [deviceId] shows up. When a scan is already running (the person is on
  /// the radio list), it doesn't interfere and reports the radio as seen.
  static Future<bool> universalBleSighting(String deviceId, Duration timeout) async {
    if (await UniversalBle.isScanning()) return true;
    final found = Completer<bool>();
    final subscription = UniversalBle.scanStream.listen((device) {
      if (device.deviceId == deviceId && !found.isCompleted) found.complete(true);
    });
    try {
      await UniversalBle.startScan(
        scanFilter: ScanFilter(withServices: [MeshtasticBleGatt.service]),
      );
      return await found.future.timeout(timeout, onTimeout: () => false);
    } finally {
      await subscription.cancel();
      try {
        await UniversalBle.stopScan();
      } catch (_) {
        // Already stopped.
      }
    }
  }
}
