import 'package:bastion/generated/meshtastic/admin.pb.dart';
import 'package:bastion/generated/meshtastic/mesh.pb.dart' as pb;
import 'package:bastion/services/bastion_radio_lists.dart';
import 'package:bastion/services/meshtastic_admin_session.dart';
import 'package:bastion/services/meshtastic_node_database.dart';
import 'package:flutter_test/flutter_test.dart';

import 'meshtastic_admin_session_test.dart' show FakeAdminRadio, localNode;

void main() {
  test('NodeInfo is_favorite and is_ignored are read', () {
    final node = MeshtasticNodeInfoCodec.fromProto(
        pb.NodeInfo(num: 5, isFavorite: true, isIgnored: true));
    expect(node.radioFavorite, isTrue);
    expect(node.radioIgnored, isTrue);
    final plain = MeshtasticNodeInfoCodec.fromProto(pb.NodeInfo(num: 6));
    expect(plain.radioFavorite, isFalse);
    final flipped = node.withRadioFlags(favorite: false);
    expect(flipped.radioFavorite, isFalse);
    expect(flipped.radioIgnored, isTrue);
  });

  test('firmware gates for favourite and ignore writes', () {
    expect(BastionRadioLists.supports(RadioListChange.favorite, '2.4.3'), isFalse);
    expect(BastionRadioLists.supports(RadioListChange.favorite, '2.5.0'), isTrue);
    expect(BastionRadioLists.supports(RadioListChange.ignore, '2.5.20'), isFalse);
    expect(BastionRadioLists.supports(RadioListChange.unignore, '2.6.0'), isTrue);
    expect(BastionRadioLists.supports(RadioListChange.favorite, null), isFalse);
  });

  test('reconcile only adds what the radio is missing', () {
    const fw = '2.8.3';
    final nodes = [
      const MeshtasticNode(num: 1),
      const MeshtasticNode(num: 2),
      const MeshtasticNode(num: 3, radioFavorite: true),
      const MeshtasticNode(num: 4),
      const MeshtasticNode(num: 5, radioIgnored: true),
      const MeshtasticNode(num: 6, radioFavorite: true),
    ];
    final writes = BastionRadioLists.reconcile(
      radioNodes: nodes,
      favorites: {1, 2, 3, 99},
      ignored: {4, 5},
      localNodeNum: 1,
      firmwareVersion: fw,
    );
    // 1 is this radio; 3 and 5 are already set; 6 is a radio-only favourite
    // set elsewhere and is left alone; 99 isn't on the radio.
    expect(writes, [(2, RadioListChange.favorite), (4, RadioListChange.ignore)]);

    expect(
        BastionRadioLists.reconcile(
            radioNodes: nodes,
            favorites: {2},
            ignored: {4},
            localNodeNum: 1,
            firmwareVersion: '2.5.3'),
        [(2, RadioListChange.favorite)]);
  });

  test('reconcile stops at the write cap', () {
    final nodes = [for (var i = 10; i < 100; i++) MeshtasticNode(num: i)];
    final writes = BastionRadioLists.reconcile(
      radioNodes: nodes,
      favorites: {for (final n in nodes) n.num},
      ignored: const {},
      localNodeNum: 1,
      firmwareVersion: '2.8.3',
    );
    expect(writes, hasLength(BastionRadioLists.maxReconcileWrites));
  });

  test('admin session sends the favourite and ignore messages', () async {
    final radio = FakeAdminRadio();
    final admin = MeshtasticAdminSession(
      incoming: radio.incoming.stream,
      send: radio.send,
      localNodeNum: localNode,
      timeout: const Duration(seconds: 2),
    );
    await admin.setFavoriteNode(7);
    await admin.removeFavoriteNode(7);
    await admin.setIgnoredNode(8);
    await admin.removeIgnoredNode(8);
    final writes = radio.received
        .where((m) => m.whichPayloadVariant() != AdminMessage_PayloadVariant.getOwnerRequest)
        .toList();
    expect(writes.map((m) => m.whichPayloadVariant()), [
      AdminMessage_PayloadVariant.setFavoriteNode,
      AdminMessage_PayloadVariant.removeFavoriteNode,
      AdminMessage_PayloadVariant.setIgnoredNode,
      AdminMessage_PayloadVariant.removeIgnoredNode,
    ]);
    expect(writes.first.setFavoriteNode, 7);
    expect(writes.last.removeIgnoredNode, 8);
    expect(writes.every((m) => m.sessionPasskey.isNotEmpty), isTrue);
    await admin.dispose();
  });

  test('admin session sends remove_by_nodenum for one node', () async {
    final radio = FakeAdminRadio();
    final admin = MeshtasticAdminSession(
      incoming: radio.incoming.stream,
      send: radio.send,
      localNodeNum: localNode,
      timeout: const Duration(seconds: 2),
    );
    await admin.removeNode(0x1234abcd);
    final writes = radio.received
        .where((m) => m.whichPayloadVariant() != AdminMessage_PayloadVariant.getOwnerRequest)
        .toList();
    expect(writes, hasLength(1));
    expect(writes.single.whichPayloadVariant(), AdminMessage_PayloadVariant.removeByNodenum);
    expect(writes.single.removeByNodenum, 0x1234abcd);
    expect(writes.single.sessionPasskey, isNotEmpty);
    await admin.dispose();
  });
}
