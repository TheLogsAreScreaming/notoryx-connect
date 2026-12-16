import 'bastion_chat_message.dart';

/// A spreadsheet of one conversation's messages, with how each one travelled:
/// hops, last relay, signal, and whether it came over MQTT or from a
/// store-and-forward replay. Times are ISO 8601 UTC so the file means the
/// same thing wherever it is opened.
abstract final class ChatExport {
  static const columns = [
    'time_utc', 'direction', 'from_id', 'from_name', 'to_id', 'channel', 'text',
    'reply_to', 'reaction', 'delivery', 'hops', 'relay', 'snr_db', 'rssi_dbm',
    'via', 'signed', 'pki_encrypted', 'received_utc',
  ];

  /// One row per message, oldest first. [nodeName] names a node number.
  static String csv(Iterable<BastionChatMessage> messages, {required String Function(int node) nodeName}) {
    String? utc(DateTime? t) => t?.toUtc().toIso8601String();
    String yes(bool v) => v ? 'yes' : 'no';
    final sorted = messages.toList()..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final rows = [
      columns,
      for (final m in sorted)
        [
          utc(m.timestamp),
          m.direction.name,
          nodeId(m.from),
          safe(nodeName(m.from)),
          m.isBroadcast ? 'broadcast' : nodeId(m.to),
          '${m.channel}',
          safe(m.text),
          m.replyId?.toString(),
          yes(m.isReaction),
          m.deliveryState.name,
          m.hops?.toString(),
          m.relayNode?.toRadixString(16).padLeft(2, '0'),
          m.rxSnr?.toString(),
          m.rxRssi?.toString(),
          m.replayed ? 'replay' : m.viaMqtt ? 'mqtt' : 'lora',
          yes(m.signed),
          yes(m.pkiEncrypted),
          utc(m.receivedAt),
        ],
    ];
    return '${rows.map((r) => r.map(cell).join(',')).join('\r\n')}\r\n';
  }

  /// A quoted CSV cell.
  static String cell(String? value) => '"${(value ?? '').replaceAll('"', '""')}"';

  /// Text people typed, with a leading quote mark when it starts like a
  /// formula, so spreadsheets show it instead of running it. Numbers such as
  /// a negative SNR don't go through here.
  static String safe(String text) =>
      text.isNotEmpty && '=+-@\t\r'.contains(text[0]) ? "'$text" : text;

  /// A node number as Meshtastic writes it, such as `!a1b2c3d4`.
  static String nodeId(int node) => '!${node.toRadixString(16).padLeft(8, '0')}';

  /// A safe file name such as `chat-base-camp-20261214-1830.csv`.
  static String fileName(String title, DateTime at) {
    final t = at.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final slug = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    final base = slug.isEmpty ? 'chat' : 'chat-$slug';
    return '$base-${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}.csv';
  }
}
