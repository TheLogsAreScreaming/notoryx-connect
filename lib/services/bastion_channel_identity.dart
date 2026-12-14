import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:protobuf/protobuf.dart';

import '../generated/meshtastic/channel.pb.dart';

/// Identifies a channel by what it is (its name and key) rather than by the
/// slot it happens to sit in.
///
/// Channel history used to be keyed by slot number, so moving, replacing or
/// re-adding a channel in another slot showed the old slot's history under
/// the wrong channel. Conversations are now keyed by [keyOf], following
/// Meshtastic-Apple #2942 (GPL-3.0). Slot-only history from older builds is
/// given the identity of the channel in that slot the first time the radio
/// reports its channels (see [legacyConversation]).
abstract final class BastionChannelIdentity {
  /// A short, stable identity for a channel with [name] and [psk]. The key
  /// itself can't be recovered from it.
  static String keyOf(String name, List<int> psk) {
    final digest = Sha256()
        .toSync()
        .hashSync([...utf8.encode(name), 0, ...psk])
        .bytes;
    return [
      for (final b in digest.take(6)) b.toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  /// Slot to identity for each active channel in [channelSnapshots] (raw
  /// Channel protobufs, newest last). Disabled slots are left out.
  static Map<int, String> slotKeys(Iterable<Uint8List> channelSnapshots) {
    final bySlot = <int, Channel>{};
    for (final bytes in channelSnapshots) {
      try {
        final channel = Channel.fromBuffer(bytes);
        if (channel.index < 0 || channel.index > 7) continue;
        bySlot[channel.index] = channel;
      } on InvalidProtocolBufferException {
        // Malformed frames are ignored.
      }
    }
    return {
      for (final MapEntry(key: slot, value: channel) in bySlot.entries)
        if (channel.role != Channel_Role.DISABLED)
          slot: keyOf(channel.settings.name, channel.settings.psk),
    };
  }

  /// Conversation key for a channel with identity [key].
  static String conversation(String key) => 'ck$key';

  /// Conversation key older builds used for slot [slot].
  static String legacyConversation(int slot) => 'ch$slot';
}
