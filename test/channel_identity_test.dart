import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bastion/generated/meshtastic/channel.pb.dart';
import 'package:bastion/generated/meshtastic/mesh.pb.dart' as pb;
import 'package:bastion/generated/meshtastic/portnums.pbenum.dart';
import 'package:bastion/services/bastion_channel_identity.dart';
import 'package:bastion/services/bastion_chat_drafts.dart';
import 'package:bastion/services/bastion_chat_marks.dart';
import 'package:bastion/services/bastion_conversations.dart';
import 'package:bastion/services/bastion_pinned_conversations.dart';
import 'package:bastion/services/meshtastic_connection_controller.dart';
import 'package:bastion/services/meshtastic_messaging_service.dart';
import 'package:bastion/services/meshtastic_radio_session.dart';
import 'package:bastion/services/meshtastic_radio_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class _FakeTransport implements MeshtasticRadioTransport {
  final sent = <Uint8List>[];
  final controller = StreamController<Uint8List>.broadcast();
  bool connected = false;
  @override
  Stream<Uint8List> get fromRadio => controller.stream;
  @override
  bool get isConnected => connected;
  @override
  Future<void> connect() async => connected = true;
  @override
  Future<void> disconnect() async => connected = false;
  @override
  Future<void> sendToRadio(Uint8List envelope) async => sent.add(envelope);
}

Uint8List _channel(int index, String name, List<int> psk,
        {Channel_Role role = Channel_Role.SECONDARY}) =>
    Channel(index: index, role: role, settings: ChannelSettings(name: name, psk: psk))
        .writeToBuffer();

BastionChatMessage _msg(int id, {int channel = 0, String? key, int minutes = 0}) =>
    BastionChatMessage(
      packetId: id,
      from: 7,
      to: 0xffffffff,
      channel: channel,
      text: 'm$id',
      timestamp: DateTime(2026, 12, 1).add(Duration(minutes: minutes)),
      direction: BastionMessageDirection.incoming,
      deliveryState: BastionDeliveryState.received,
      channelKey: key,
    );

void main() {
  setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

  test('identity depends on name and key, not on slot', () {
    final a = BastionChannelIdentity.keyOf('Team', [1, 2, 3]);
    expect(a, hasLength(12));
    expect(BastionChannelIdentity.keyOf('Team', [1, 2, 3]), a);
    expect(BastionChannelIdentity.keyOf('Team', [1, 2, 4]), isNot(a));
    expect(BastionChannelIdentity.keyOf('Teams', [1, 2, 3]), isNot(a));
    final keys = BastionChannelIdentity.slotKeys([
      _channel(0, '', [1], role: Channel_Role.PRIMARY),
      _channel(1, 'Team', [1, 2, 3]),
      _channel(2, 'Old', [9], role: Channel_Role.DISABLED),
    ]);
    expect(keys, {0: BastionChannelIdentity.keyOf('', [1]), 1: a});
  });

  test('the newest snapshot for a slot wins', () {
    final keys = BastionChannelIdentity.slotKeys([
      _channel(1, 'Team', [1]),
      _channel(1, 'Hike', [2]),
    ]);
    expect(keys[1], BastionChannelIdentity.keyOf('Hike', [2]));
  });

  test('a channel that moved slots keeps its history; a new channel in the old slot starts empty', () {
    final team = BastionChannelIdentity.keyOf('Team', [1, 2, 3]);
    final hike = BastionChannelIdentity.keyOf('Hike', [4]);
    // Team used to be in slot 1 and is now in slot 3; Hike took slot 1.
    final lists = BastionConversations.build(
      messages: [_msg(1, channel: 1, key: team, minutes: 1)],
      channelSlots: [0, 1, 3],
      channelKeys: {1: hike, 3: team},
      unread: (_) => 0,
    );
    final byKey = {for (final s in lists.channels) s.conversation.key: s};
    expect(byKey['ck$hike']!.last, isNull, reason: 'Hike does not inherit Team history');
    expect(byKey['ck$team']!.last!.packetId, 1);
    expect(byKey['ck$team']!.conversation.channel, 3, reason: 'sends go to the current slot');
    expect(lists.channels, hasLength(3));
  });

  test('history of a removed channel stays as its own row', () {
    final gone = BastionChannelIdentity.keyOf('Gone', [5]);
    final now = BastionChannelIdentity.keyOf('Now', [6]);
    final lists = BastionConversations.build(
      messages: [_msg(1, channel: 1, key: gone)],
      channelSlots: [1],
      channelKeys: {1: now},
      unread: (_) => 0,
    );
    expect([for (final s in lists.channels) s.conversation.key], ['ck$now', 'ck$gone']);
    expect(BastionChatMarks.conversationOf(_msg(1, channel: 1, key: gone)), 'ck$gone');
    expect(BastionChatMarks.conversationOf(_msg(2, channel: 1)), 'ch1');
  });

  test('the identity survives saving', () {
    final m = _msg(1, key: 'abc123abc123');
    final copy = BastionChatMessage.fromJson(jsonDecode(jsonEncode(m.toJson())) as Map<String, Object?>);
    expect(copy.channelKey, 'abc123abc123');
    expect(copy.copyWith(deliveryState: BastionDeliveryState.failed).channelKey, 'abc123abc123');
  });

  group('messaging', () {
    late _FakeTransport transport;
    late MeshtasticMessagingService messaging;
    final team = BastionChannelIdentity.keyOf('Team', [1, 2, 3]);

    setUp(() async {
      transport = _FakeTransport();
      final connection = MeshtasticConnectionController();
      final session = MeshtasticRadioSession(transport: transport, connection: connection);
      messaging = MeshtasticMessagingService(session: session, connection: connection, packetIdFactory: () => 42)
        ..channelKeyFor = (slot) => slot == 1 ? team : null;
      await session.connect(deviceName: 'Radio');
      await messaging.start();
      connection.markReady();
    });

    test('channel messages record their channel identity; direct ones do not', () async {
      transport.controller.add(pb.FromRadio(
              packet: pb.MeshPacket(
                  from: 7, to: 0xffffffff, channel: 1, id: 9,
                  decoded: pb.Data(portnum: PortNum.TEXT_MESSAGE_APP, payload: utf8.encode('hi'))))
          .writeToBuffer());
      await Future<void>.delayed(Duration.zero);
      expect(messaging.messages.single.channelKey, team);
      await messaging.sendText(text: 'to all', channel: 1);
      expect(messaging.messages.last.channelKey, team);
      await messaging.sendText(text: 'to you', destination: 7, channel: 1);
      expect(messaging.messages.last.channelKey, isNull);
    });

    test('migration gives slot-only history the identity of the channel now in its slot', () async {
      final other = BastionChannelIdentity.keyOf('Other', [8]);
      messaging.channelKeyFor = null;
      await messaging.sendText(text: 'old one', channel: 1);
      await messaging.sendText(text: 'old two', channel: 4);
      await messaging.sendText(text: 'dm', destination: 7);
      final renames = await messaging.assignChannelKeys({1: team, 2: other});
      expect(renames, {'ch1': 'ck$team'});
      expect(messaging.messages[0].channelKey, team);
      expect(messaging.messages[1].channelKey, isNull, reason: 'no channel in slot 4 now');
      expect(messaging.messages[2].channelKey, isNull);
      expect(await messaging.assignChannelKeys({1: team}), isEmpty, reason: 'runs once');
    });
  });

  test('read marks, pins and drafts follow the renamed conversation', () async {
    final marks = BastionChatMarks();
    final at = DateTime(2026, 12, 1, 12);
    await marks.markConversationRead('ch1', at);
    await marks.renameConversations({'ch1': 'ckabc'});
    expect(marks.readSince('ckabc'), at);

    final pins = BastionPinnedConversations();
    await pins.pin('ch1');
    await pins.rename({'ch1': 'ckabc'});
    expect(pins.isPinned('ckabc'), isTrue);
    expect(pins.isPinned('ch1'), isFalse);

    final store = SharedPreferencesAsync();
    await store.setString(BastionChatDrafts.key, jsonEncode({'ch1': 'half typed', 'dm7': 'x'}));
    await BastionChatDrafts.rename({'ch1': 'ckabc'});
    expect(jsonDecode((await store.getString(BastionChatDrafts.key))!), {'ckabc': 'half typed', 'dm7': 'x'});
  });
}
