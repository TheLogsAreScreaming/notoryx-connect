import 'package:flutter_test/flutter_test.dart';
import 'package:bastion/services/bastion_chat_export.dart';
import 'package:bastion/services/bastion_chat_message.dart';
import 'package:bastion/services/meshtastic_text_codec.dart';

BastionChatMessage msg({
  int id = 1,
  int from = 0xa1b2c3d4,
  int to = MeshtasticTextCodec.broadcastNode,
  String text = 'hello',
  DateTime? at,
  BastionMessageDirection direction = BastionMessageDirection.incoming,
  int? hops,
  int? relay,
  double? snr,
  int? rssi,
  bool mqtt = false,
  bool replayed = false,
  bool signed = false,
  bool reaction = false,
  int? replyId,
}) =>
    BastionChatMessage(
      packetId: id,
      from: from,
      to: to,
      channel: 0,
      text: text,
      timestamp: at ?? DateTime.utc(2026, 12, 14, 18, 30),
      direction: direction,
      deliveryState: direction == BastionMessageDirection.incoming
          ? BastionDeliveryState.received
          : BastionDeliveryState.delivered,
      hops: hops,
      relayNode: relay,
      rxSnr: snr,
      rxRssi: rssi,
      viaMqtt: mqtt,
      replayed: replayed,
      signed: signed,
      isReaction: reaction,
      replyId: replyId,
    );

List<List<String>> parse(String csv) => [
      for (final line in csv.trimRight().split('\r\n'))
        [
          for (final m in RegExp(r'"((?:[^"]|"")*)"').allMatches(line))
            m.group(1)!.replaceAll('""', '"'),
        ],
    ];

void main() {
  String name(int n) => n == 0xa1b2c3d4 ? 'Base' : 'Other';

  test('header lists hop, relay and signal columns', () {
    final rows = parse(ChatExport.csv([msg()], nodeName: name));
    expect(rows.first, ChatExport.columns);
    expect(rows.first, containsAll(['hops', 'relay', 'snr_db', 'rssi_dbm', 'via']));
  });

  test('a relayed LoRa message keeps its path and signal', () {
    final rows = parse(ChatExport.csv(
      [msg(hops: 2, relay: 0x0f, snr: -7.5, rssi: -112, signed: true)],
      nodeName: name,
    ));
    final row = Map.fromIterables(rows[0], rows[1]);
    expect(row['time_utc'], '2026-12-14T18:30:00.000Z');
    expect(row['from_id'], '!a1b2c3d4');
    expect(row['from_name'], 'Base');
    expect(row['to_id'], 'broadcast');
    expect(row['hops'], '2');
    expect(row['relay'], '0f');
    expect(row['snr_db'], '-7.5');
    expect(row['rssi_dbm'], '-112');
    expect(row['via'], 'lora');
    expect(row['signed'], 'yes');
  });

  test('marks MQTT and store-and-forward replays, blanks unknown hops', () {
    final rows = parse(ChatExport.csv(
      [msg(id: 1, mqtt: true), msg(id: 2, replayed: true, mqtt: true)],
      nodeName: name,
    ));
    final via = rows[0].indexOf('via');
    final hops = rows[0].indexOf('hops');
    expect(rows[1][via], 'mqtt');
    expect(rows[2][via], 'replay');
    expect(rows[1][hops], '');
  });

  test('rows are oldest first and reactions point at their message', () {
    final rows = parse(ChatExport.csv([
      msg(id: 2, text: '👍', reaction: true, replyId: 1, at: DateTime.utc(2026, 12, 14, 19)),
      msg(id: 1, text: 'first', at: DateTime.utc(2026, 12, 14, 18)),
    ], nodeName: name));
    final text = rows[0].indexOf('text');
    expect(rows[1][text], 'first');
    expect(rows[2][text], '👍');
    expect(rows[2][rows[0].indexOf('reaction')], 'yes');
    expect(rows[2][rows[0].indexOf('reply_to')], '1');
  });

  test('quotes, commas and formulas in text stay safe', () {
    final csv = ChatExport.csv([msg(text: '=HYPERLINK("x"), ok')], nodeName: name);
    final rows = parse(csv);
    expect(rows[1][rows[0].indexOf('text')], "'=HYPERLINK(\"x\"), ok");
    expect(rows[1].length, ChatExport.columns.length);
  });

  test('file name is a slug with a local timestamp', () {
    final at = DateTime(2026, 12, 14, 18, 5);
    expect(ChatExport.fileName('Base Camp #2', at), 'chat-base-camp-2-20261214-1805.csv');
    expect(ChatExport.fileName('🔥', at), 'chat-20261214-1805.csv');
  });
}
