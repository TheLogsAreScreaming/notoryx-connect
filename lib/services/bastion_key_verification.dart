import 'dart:typed_data';

import 'package:fixnum/fixnum.dart';
import 'package:protobuf/protobuf.dart';

import '../generated/meshtastic/admin.pb.dart';
import '../generated/meshtastic/mesh.pb.dart';

/// One step of Meshtastic key verification that needs the person (firmware
/// KeyVerificationModule, fw #6892 and later).
///
/// Verifying someone (outgoing): the app asks the radio to start; the radio
/// asks for the 6-digit security number shown on the other radio
/// ([KeyVerificationEnterNumber]); then both sides show the same
/// verification characters to compare in person or by voice
/// ([KeyVerificationCompare]), and the person confirms or rejects.
///
/// Being verified (incoming): the radio shows a security number to read to
/// the other person ([KeyVerificationShowNumber]), then the characters to
/// compare.
sealed class KeyVerificationStep {
  const KeyVerificationStep({required this.nonce, required this.remoteName});

  /// Ties the steps of one verification together.
  final Int64 nonce;

  /// The other node's long name as the radio knows it.
  final String remoteName;

  /// Decodes the step a ClientNotification carries, or null when it carries
  /// none.
  static KeyVerificationStep? fromPayload(Uint8List payload) {
    final ClientNotification n;
    try {
      n = ClientNotification.fromBuffer(payload);
    } on InvalidProtocolBufferException {
      return null;
    }
    return switch (n.whichPayloadVariant()) {
      ClientNotification_PayloadVariant.keyVerificationNumberInform => KeyVerificationShowNumber(
          nonce: n.keyVerificationNumberInform.nonce,
          remoteName: n.keyVerificationNumberInform.remoteLongname,
          securityNumber: n.keyVerificationNumberInform.securityNumber,
        ),
      ClientNotification_PayloadVariant.keyVerificationNumberRequest => KeyVerificationEnterNumber(
          nonce: n.keyVerificationNumberRequest.nonce,
          remoteName: n.keyVerificationNumberRequest.remoteLongname,
        ),
      ClientNotification_PayloadVariant.keyVerificationFinal => KeyVerificationCompare(
          nonce: n.keyVerificationFinal.nonce,
          remoteName: n.keyVerificationFinal.remoteLongname,
          characters: n.keyVerificationFinal.verificationCharacters,
          outgoing: n.keyVerificationFinal.isSender,
        ),
      _ => null,
    };
  }
}

/// Read this number to the person verifying you.
class KeyVerificationShowNumber extends KeyVerificationStep {
  const KeyVerificationShowNumber({required super.nonce, required super.remoteName, required this.securityNumber});
  final int securityNumber;

  /// Six digits in two groups ("012 345"), as the radios show it: the
  /// firmware picks a number from 1 to 999999.
  String get digits {
    final d = securityNumber.toString().padLeft(6, '0');
    return '${d.substring(0, d.length - 3)} ${d.substring(d.length - 3)}';
  }
}

/// Type the number the other radio shows.
class KeyVerificationEnterNumber extends KeyVerificationStep {
  const KeyVerificationEnterNumber({required super.nonce, required super.remoteName});
}

/// Check that the other person sees the same characters, then confirm.
class KeyVerificationCompare extends KeyVerificationStep {
  const KeyVerificationCompare({
    required super.nonce,
    required super.remoteName,
    required this.characters,
    required this.outgoing,
  });
  final String characters;

  /// This phone's radio started the verification.
  final bool outgoing;
}

/// Admin messages for each answer.
abstract final class BastionKeyVerification {
  static KeyVerificationAdmin start(int remoteNode) => KeyVerificationAdmin(
        messageType: KeyVerificationAdmin_MessageType.INITIATE_VERIFICATION,
        remoteNodenum: remoteNode,
      );

  static KeyVerificationAdmin provideNumber(Int64 nonce, int securityNumber) => KeyVerificationAdmin(
        messageType: KeyVerificationAdmin_MessageType.PROVIDE_SECURITY_NUMBER,
        nonce: nonce,
        securityNumber: securityNumber,
      );

  static KeyVerificationAdmin finish(Int64 nonce, {required bool matches}) => KeyVerificationAdmin(
        messageType: matches
            ? KeyVerificationAdmin_MessageType.DO_VERIFY
            : KeyVerificationAdmin_MessageType.DO_NOT_VERIFY,
        nonce: nonce,
      );

  /// A typed security number: up to six digits, spaces ignored ("012 345"
  /// and "12345" are the same number). Zero is never a valid number.
  static int? parseNumber(String text) {
    final t = text.replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^\d{1,6}$').hasMatch(t)) return null;
    final n = int.parse(t);
    return n == 0 ? null : n;
  }
}
