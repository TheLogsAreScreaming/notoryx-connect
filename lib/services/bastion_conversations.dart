import 'bastion_channel_identity.dart';
import 'bastion_chat_marks.dart';
import 'bastion_chat_message.dart';
import 'meshtastic_text_codec.dart';

/// One chat: a channel everyone on it can read, or a direct chat with one node.
class BastionConversation {
  const BastionConversation.channel(this.channel, {this.channelKey}) : node = null;
  const BastionConversation.direct(int this.node, {this.channel = 0}) : channelKey = null;

  /// The channel slot. For a direct chat, the slot its messages travel on.
  /// For a channel that moved, the slot it was last seen in.
  final int channel;

  /// The channel's identity (name and key, [BastionChannelIdentity]); null
  /// for direct chats and for history saved before identities existed.
  final String? channelKey;

  /// The other node in a direct chat; null for a channel.
  final int? node;

  bool get isChannel => node == null;

  /// Matches [BastionChatMarks.conversationOf] and the draft keys.
  String get key => !isChannel
      ? 'dm$node'
      : channelKey != null
          ? BastionChannelIdentity.conversation(channelKey!)
          : BastionChannelIdentity.legacyConversation(channel);

  /// Where a message typed here is sent.
  int get destination => node ?? MeshtasticTextCodec.broadcastNode;

  bool includes(BastionChatMessage m) => BastionChatMarks.conversationOf(m) == key;

  /// The chat a message belongs to.
  static BastionConversation of(BastionChatMessage m) => m.isBroadcast
      ? BastionConversation.channel(m.channel, channelKey: m.channelKey)
      : BastionConversation.direct(
          m.direction == BastionMessageDirection.outgoing ? m.to : m.from,
          channel: m.channel,
        );

  @override
  bool operator ==(Object other) => other is BastionConversation && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

/// A row in the Chats list.
class BastionConversationSummary {
  const BastionConversationSummary(this.conversation, this.last, this.unread);

  final BastionConversation conversation;

  /// The newest message that isn't a reaction, or null for an empty channel.
  final BastionChatMessage? last;
  final int unread;
}

abstract final class BastionConversations {
  /// One row per active channel slot (in slot order, even with no messages
  /// yet, plus any channel that only appears in history), then one row per
  /// direct chat, newest first.
  ///
  /// [channelKeys] gives each active slot's identity, so a channel's history
  /// follows it to another slot; without it, rows are by slot as before.
  static ({List<BastionConversationSummary> channels, List<BastionConversationSummary> direct}) build({
    required List<BastionChatMessage> messages,
    required List<int> channelSlots,
    Map<int, String> channelKeys = const {},
    required int Function(String conversation) unread,
  }) {
    final newest = <String, BastionChatMessage>{};
    final direct = <String, BastionConversation>{};
    final historyChannels = <String, BastionConversation>{};
    for (final m in messages) {
      if (m.isReaction) continue;
      final c = BastionConversation.of(m);
      final seen = newest[c.key];
      if (seen == null || !m.timestamp.isBefore(seen.timestamp)) {
        newest[c.key] = m;
        if (!c.isChannel) direct[c.key] = c;
        if (c.isChannel) historyChannels[c.key] = c;
      }
    }
    final active = <String, BastionConversation>{
      for (final slot in channelSlots)
        BastionConversation.channel(slot, channelKey: channelKeys[slot]).key:
            BastionConversation.channel(slot, channelKey: channelKeys[slot]),
    };
    final rows = <BastionConversation>[
      ...active.values,
      for (final MapEntry(:key, :value) in historyChannels.entries)
        if (!active.containsKey(key)) value,
    ];
    // With no radio and no history there is still the primary channel to
    // write in; messages wait in the queue until a radio connects.
    if (rows.isEmpty) rows.add(const BastionConversation.channel(0));
    rows.sort((a, b) {
      final bySlot = a.channel.compareTo(b.channel);
      if (bySlot != 0) return bySlot;
      // Active channels before history-only ones in the same slot.
      return (active.containsKey(a.key) ? 0 : 1).compareTo(active.containsKey(b.key) ? 0 : 1);
    });
    final channels = [
      for (final c in rows)
        BastionConversationSummary(c, newest[c.key], unread(c.key)),
    ];
    final chats = [
      for (final c in direct.values) BastionConversationSummary(c, newest[c.key], unread(c.key)),
    ]..sort((a, b) => b.last!.timestamp.compareTo(a.last!.timestamp));
    return (channels: channels, direct: chats);
  }
}
