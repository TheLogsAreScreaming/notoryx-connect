import 'package:bastion/generated/meshtastic/admin.pb.dart';
import 'package:bastion/generated/meshtastic/mesh.pb.dart' as pb;
import 'package:bastion/generated/meshtastic/portnums.pbenum.dart';
import 'package:bastion/services/bastion_unheard_nodes.dart';
import 'package:bastion/services/meshtastic_admin_session.dart';
import 'package:bastion/services/meshtastic_node_database.dart';
import 'package:bastion/services/meshtastic_connection_controller.dart';
import 'package:bastion/services/meshtastic_radio_session.dart';
import 'package:bastion/services/meshtastic_radio_transport.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'meshtastic_admin_session_test.dart' show FakeAdminRadio, localNode;

class _IdleTransport implements MeshtasticRadioTransport {
  @override
  Stream<Uint8List> get fromRadio => const Stream.empty();
  @override
  bool get isConnected => false;
  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Future<void> sendToRadio(Uint8List envelope) async {}
}

final _heard = DateTime.utc(2026, 12, 1);

MeshtasticNode _node(int num, {bool onLora = false, bool mqtt = false, bool heard = true, bool fav = false, bool ignored = false}) =>
    MeshtasticNode(
      num: num,
      heardOnCurrentLora: onLora,
      viaMqtt: mqtt,
      lastHeard: heard ? _heard : null,
      radioFavorite: fav,
      radioIgnored: ignored,
    );

void main() {
  test('NodeInfo heard_on_current_lora is read and survives copies', () {
    final node = MeshtasticNodeInfoCodec.fromProto(pb.NodeInfo(num: 5, heardOnCurrentLora: true));
    expect(node.heardOnCurrentLora, isTrue);
    expect(node.withRadioFlags(favorite: true).heardOnCurrentLora, isTrue);
    expect(MeshtasticNodeInfoCodec.fromProto(pb.NodeInfo(num: 6)).heardOnCurrentLora, isFalse);
  });

  test('a packet heard over RF marks the node heard on the current settings', () {
    final db = MeshtasticNodeDatabase(
      MeshtasticRadioSession(transport: _IdleTransport(), connection: MeshtasticConnectionController()),
    );
    db.handleEnvelope(pb.FromRadio(nodeInfo: pb.NodeInfo(num: 9, lastHeard: 1)).writeToBuffer());
    expect(db.nodes.single.heardOnCurrentLora, isFalse);
    db.handleEnvelope(pb.FromRadio(
      packet: pb.MeshPacket(from: 9, viaMqtt: true, decoded: pb.Data(portnum: PortNum.TEXT_MESSAGE_APP)),
    ).writeToBuffer());
    expect(db.nodes.single.heardOnCurrentLora, isFalse, reason: 'MQTT is not this radio hearing it');
    db.handleEnvelope(pb.FromRadio(
      packet: pb.MeshPacket(from: 9, decoded: pb.Data(portnum: PortNum.TEXT_MESSAGE_APP)),
    ).writeToBuffer());
    expect(db.nodes.single.heardOnCurrentLora, isTrue);
    db.remove(9);
    expect(db.nodes, isEmpty);
  });

  test('only 2.8 radios that report the flag mark nodes', () {
    final nodes = [_node(1, onLora: true), _node(2), _node(3)];
    expect(BastionUnheardNodes.of(nodes, firmware: '2.8.3', localNum: 1).map((n) => n.num), [2, 3]);
    expect(BastionUnheardNodes.of(nodes, firmware: '2.7.15', localNum: 1), isEmpty);
    expect(BastionUnheardNodes.of(nodes, firmware: null), isEmpty);
    // No node marked heard at all: the radio doesn't report it.
    expect(BastionUnheardNodes.of([_node(2), _node(3)], firmware: '2.8.0'), isEmpty);
  });

  test('MQTT-only nodes, never-heard contacts and this radio are not marked', () {
    final nodes = [_node(1), _node(2, onLora: true), _node(3, mqtt: true), _node(4, heard: false), _node(5)];
    expect(BastionUnheardNodes.of(nodes, firmware: '2.8.3', localNum: 1).map((n) => n.num), [5]);
  });

  test('favourites and ignored nodes are kept when pruning', () {
    final unheard = [_node(2), _node(3, fav: true), _node(4, ignored: true), _node(5)];
    expect(BastionUnheardNodes.prunable(unheard, favorites: {5}), [2]);
    // Ignored only in the app (not on the radio) is kept too.
    expect(BastionUnheardNodes.prunable(unheard, favorites: {5}, ignored: {2}), isEmpty);
  });

  test('admin session removes a node by number', () async {
    final radio = FakeAdminRadio();
    final admin = MeshtasticAdminSession(
      incoming: radio.incoming.stream,
      send: radio.send,
      localNodeNum: localNode,
      timeout: const Duration(seconds: 2),
    );
    await admin.removeNode(0x42);
    final write = radio.received.lastWhere(
        (m) => m.whichPayloadVariant() == AdminMessage_PayloadVariant.removeByNodenum);
    expect(write.removeByNodenum, 0x42);
    await admin.dispose();
  });
}
