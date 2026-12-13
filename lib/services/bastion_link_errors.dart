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
