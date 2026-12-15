/// A connection failure that retrying cannot fix. The reconnect supervisor
/// stops at once on one of these instead of trying again, and the person is
/// told what to do. [toString] is the plain sentence shown to them.
abstract class BastionTerminalLinkError implements Exception {
  const BastionTerminalLinkError();

  /// The plain sentence shown to the person.
  String get message;

  @override
  String toString() => message;
}

/// The radio's firmware is too old for this app to talk to safely.
class BastionFirmwareRefused extends BastionTerminalLinkError {
  const BastionFirmwareRefused(this.message);

  @override
  final String message;
}

/// The radio no longer recognises this phone: its Bluetooth pairing was
/// removed on one side (the radio was reset or re-flashed, or the phone
/// forgot it). Retrying cannot fix that; the person has to pair again.
class BastionBondLost extends BastionTerminalLinkError {
  const BastionBondLost(this.message);

  @override
  final String message;

  /// Whether [error], from a Bluetooth connect, says the pairing is gone
  /// rather than that the radio is out of reach. Matches universal_ble's
  /// error codes and the platforms' own wording; anything unclear is not
  /// treated as a lost pairing, so ordinary retries carry on.
  static bool matches(Object error) {
    final text = error.toString().toLowerCase();
    const signs = [
      // universal_ble codes, also inside the transport's wrapped errors.
      'universalbleerrorcode.notpaired',
      'universalbleerrorcode.authenticationfailure',
      'universalbleerrorcode.insufficientauthentication',
      'universalbleerrorcode.insufficientencryption',
      // iOS: CBError.peerRemovedPairingInformation and friends.
      'peer removed pairing',
      'removed pairing information',
      'encryption is insufficient',
      'authentication is insufficient',
      // Android GATT status names.
      'gatt_insuf_authentication',
      'gatt_insuf_encryption',
      'gatt_auth_fail',
      'insufficient authentication',
      'insufficient encryption',
    ];
    return signs.any(text.contains);
  }
}
