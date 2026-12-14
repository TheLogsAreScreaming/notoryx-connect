import 'dart:convert';
import 'dart:typed_data';

import 'bastion_firmware.dart';

/// Decides when to hand the radio a direct-message recipient's contact and
/// public key (AdminMessage.add_contact) before sending to them.
///
/// Firmware 2.8 keeps a smaller NodeDB and can drop a node the phone still
/// knows. A direct message to it then fails with "no public key" until the
/// key is fetched again. Re-sending the contact first lets the first try
/// succeed. Reimplemented after meshtastic/web #1554 (GPL-3.0), with a
/// per-recipient rate limit so a chatty conversation costs at most one
/// local admin write every [interval]. add_contact never goes over the air.
class BastionContactRefresh {
  BastionContactRefresh({this.interval = const Duration(minutes: 10)});

  /// The first firmware that accepts add_contact from the phone.
  static const minimumFirmware = (2, 7, 12);

  /// Shortest gap between two refreshes for the same recipient.
  final Duration interval;

  final Map<int, DateTime> _lastPushed = {};

  /// The 32-byte key to send for a recipient, or null when there is none to
  /// send: no remembered key, a key change the person hasn't accepted, or a
  /// key of the wrong length.
  static Uint8List? keyToSend({
    required String? rememberedKey,
    required bool keyChanged,
  }) {
    if (keyChanged || rememberedKey == null) return null;
    try {
      final bytes = base64Decode(rememberedKey);
      return bytes.length == 32 ? bytes : null;
    } on FormatException {
      return null;
    }
  }

  /// Whether to refresh [nodeNum] now; records the refresh when it says yes.
  bool claim({
    required int nodeNum,
    required int? localNodeNum,
    required String? firmwareVersion,
    required DateTime now,
  }) {
    if (nodeNum == 0 || nodeNum == 0xffffffff || nodeNum == localNodeNum) {
      return false;
    }
    if (!BastionFirmware.atLeast(firmwareVersion, minimumFirmware)) {
      return false;
    }
    final last = _lastPushed[nodeNum];
    if (last != null && now.difference(last).abs() < interval) return false;
    _lastPushed[nodeNum] = now;
    return true;
  }

  /// Lets the next direct message to [nodeNum] refresh it again, e.g. after
  /// the radio said it had no key for it.
  void forget(int nodeNum) => _lastPushed.remove(nodeNum);

  /// Forgets everything; another radio may not have any of these contacts.
  void reset() => _lastPushed.clear();
}
