import '../generated/meshtastic/config.pbenum.dart';
import 'bastion_radio_policy.dart';
import 'meshtastic_node_database.dart';

/// The one security mark shown for a node, strongest first.
enum NodeTrust {
  /// The node's key changed from the one this phone remembers.
  keyMismatch,

  /// The radio's owner verified the node's key.
  verified,

  /// The node signs its packets (firmware 2.8+).
  signed,

  /// The node shared a key, so direct messages are end-to-end encrypted.
  encrypted,

  none,
}

/// Picks a node's mark with the precedence key mismatch > verified contact >
/// signed node > lock. Radios before firmware 2.8 report neither verified
/// nor signed reliably, so their nodes keep the lock only.
abstract final class BastionNodeTrust {
  static NodeTrust of(MeshtasticNode node, {required bool keyChanged, required String? firmware}) {
    if (keyChanged) return NodeTrust.keyMismatch;
    if (BastionRadioPolicy.firmwareAtLeast28(firmware)) {
      if (node.keyVerified) return NodeTrust.verified;
      if (node.signs) return NodeTrust.signed;
    }
    return node.publicKey != null ? NodeTrust.encrypted : NodeTrust.none;
  }
}

/// The radio's packet signing policy (firmware 2.8+; after Meshtastic-Android
/// #5976/#6178 and the web client, which confirm before Strict).
abstract final class BastionSigningPolicy {
  /// Whether the radio has the setting.
  static bool supported(String? firmware) => BastionRadioPolicy.firmwareAtLeast28(firmware);

  static const choices = [
    Config_SecurityConfig_PacketSignaturePolicy.PACKET_SIGNATURE_POLICY_COMPATIBLE,
    Config_SecurityConfig_PacketSignaturePolicy.PACKET_SIGNATURE_POLICY_BALANCED,
    Config_SecurityConfig_PacketSignaturePolicy.PACKET_SIGNATURE_POLICY_STRICT,
  ];

  /// Strict drops every unsigned packet, so choosing it is confirmed first.
  static bool needsConfirmation(Config_SecurityConfig_PacketSignaturePolicy policy) =>
      policy == Config_SecurityConfig_PacketSignaturePolicy.PACKET_SIGNATURE_POLICY_STRICT;
}
