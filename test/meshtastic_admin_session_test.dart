import 'dart:async';
import 'dart:typed_data';

import 'package:bastion/generated/meshtastic/admin.pb.dart';
import 'package:bastion/generated/meshtastic/config.pb.dart';
import 'package:bastion/generated/meshtastic/channel.pb.dart';
import 'package:bastion/generated/meshtastic/module_config.pb.dart';
import 'package:bastion/generated/meshtastic/mesh.pb.dart';
import 'package:bastion/generated/meshtastic/portnums.pbenum.dart';
import 'package:bastion/services/meshtastic_admin_session.dart';
import 'package:flutter_test/flutter_test.dart';

const localNode = 0x1234;

/// Answers admin packets the way local firmware 2.5+ does.
class FakeAdminRadio {
  FakeAdminRadio({this.passkey = const [9, 9, 9, 9]});

  final List<int> passkey;

  /// Key the radio accepts on writes; differs from [passkey] after rotation.
  late List<int> acceptedPasskey = passkey;
  final incoming = StreamController<Uint8List>.broadcast();
  final received = <AdminMessage>[];
  Config lora = Config(
    lora: Config_LoRaConfig(region: Config_LoRaConfig_RegionCode.US, hopLimit: 3),
  );
  bool silent = false;
  AdminMessage? readReply;
  int sender = localNode;

  Future<void> send(Uint8List bytes) async {
    final packet = ToRadio.fromBuffer(bytes).packet;
    expect(packet.to, localNode);
    expect(packet.decoded.portnum, PortNum.ADMIN_APP);
    final admin = AdminMessage.fromBuffer(packet.decoded.payload);
    received.add(admin);
    if (silent) return;
    scheduleMicrotask(() => _answer(packet.id, admin));
  }

  void _answer(int id, AdminMessage admin) {
    if (readReply != null) {
      _reply(id, readReply!);
      return;
    }
    switch (admin.whichPayloadVariant()) {
      case AdminMessage_PayloadVariant.getOwnerRequest:
        _reply(id, AdminMessage(
          getOwnerResponse: User(longName: 'Trail', shortName: 'TR'),
          sessionPasskey: passkey,
        ));
      case AdminMessage_PayloadVariant.getConfigRequest:
        _reply(id, AdminMessage(getConfigResponse: lora, sessionPasskey: passkey));
      case AdminMessage_PayloadVariant.setConfig:
        if (!_listEquals(admin.sessionPasskey, acceptedPasskey)) {
          _routing(id, Routing_Error.ADMIN_BAD_SESSION_KEY);
        } else {
          lora = admin.setConfig;
          _routing(id, Routing_Error.NONE);
        }
      default:
        _routing(id, Routing_Error.NONE);
    }
  }

  void _reply(int requestId, AdminMessage admin) => _emit(Data(
        portnum: PortNum.ADMIN_APP,
        payload: admin.writeToBuffer(),
        requestId: requestId,
      ));

  void _routing(int requestId, Routing_Error error) => _emit(Data(
        portnum: PortNum.ROUTING_APP,
        payload: Routing(errorReason: error).writeToBuffer(),
        requestId: requestId,
      ));

  void _emit(Data data) => incoming.add(FromRadio(
        packet: MeshPacket(from: sender, to: localNode, decoded: data),
      ).writeToBuffer());

  static bool _listEquals(List<int> a, List<int> b) =>
      a.length == b.length && Iterable.generate(a.length).every((i) => a[i] == b[i]);
}

MeshtasticAdminSession sessionFor(FakeAdminRadio radio, {Duration? timeout}) =>
    MeshtasticAdminSession(
      incoming: radio.incoming.stream,
      send: radio.send,
      localNodeNum: localNode,
      timeout: timeout ?? const Duration(seconds: 2),
    );

/// Rejects the first write with ADMIN_BAD_SESSION_KEY, then accepts.
class ExpiringKeyRadio extends FakeAdminRadio {
  int writes = 0;
  @override
  Future<void> send(Uint8List bytes) async {
    final packet = ToRadio.fromBuffer(bytes).packet;
    final admin = AdminMessage.fromBuffer(packet.decoded.payload);
    if (admin.whichPayloadVariant() == AdminMessage_PayloadVariant.setConfig) {
      received.add(admin);
      writes++;
      final error = writes == 1 ? Routing_Error.ADMIN_BAD_SESSION_KEY : Routing_Error.NONE;
      scheduleMicrotask(() => incoming.add(FromRadio(
            packet: MeshPacket(
              from: localNode,
              to: localNode,
              decoded: Data(
                portnum: PortNum.ROUTING_APP,
                payload: Routing(errorReason: error).writeToBuffer(),
                requestId: packet.id,
              ),
            ),
          ).writeToBuffer()));
      return;
    }
    return super.send(bytes);
  }
}

/// Refuses every write with [error], as firmware 2.8.3+ does (fw #12225).
class NakRadio extends FakeAdminRadio {
  NakRadio(this.error);
  final Routing_Error error;
  @override
  Future<void> send(Uint8List bytes) async {
    final packet = ToRadio.fromBuffer(bytes).packet;
    final admin = AdminMessage.fromBuffer(packet.decoded.payload);
    if (admin.whichPayloadVariant() == AdminMessage_PayloadVariant.getOwnerRequest) {
      return super.send(bytes);
    }
    received.add(admin);
    scheduleMicrotask(() => incoming.add(FromRadio(
          packet: MeshPacket(
            from: localNode,
            to: localNode,
            decoded: Data(
              portnum: PortNum.ROUTING_APP,
              payload: Routing(errorReason: error).writeToBuffer(),
              requestId: packet.id,
            ),
          ),
        ).writeToBuffer()));
  }
}

void main() {
  for (final error in [
    Routing_Error.ADMIN_PUBLIC_KEY_UNAUTHORIZED,
    Routing_Error.NOT_AUTHORIZED,
    Routing_Error.ADMIN_BAD_SESSION_KEY,
    Routing_Error.RATE_LIMIT_EXCEEDED,
  ]) {
    test('a 2.8.3 NAK (${error.name}) fails the write with plain words', () async {
      final radio = NakRadio(error);
      final admin = sessionFor(radio);
      final failure = await admin
          .setConfig(Config(lora: Config_LoRaConfig(hopLimit: 4)))
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(failure, isA<MeshtasticAdminException>());
      final e = failure! as MeshtasticAdminException;
      expect(e.refused, isTrue);
      expect(e.routingError, error);
      expect(e.plainReason, startsWith('Refused:'));
      expect(e.plainReason, isNot(contains('_')));
      await admin.dispose();
    });
  }

  test('an expired session key is refreshed and the write sent once more', () async {
    final radio = ExpiringKeyRadio();
    final admin = sessionFor(radio);
    await admin.setConfig(Config(lora: Config_LoRaConfig(hopLimit: 4)));
    expect(radio.writes, 2);
    final owners = radio.received
        .where((m) => m.whichPayloadVariant() == AdminMessage_PayloadVariant.getOwnerRequest)
        .length;
    expect(owners, 2, reason: 'a fresh key is fetched before the retry');
    await admin.dispose();
  });

  test('reads config and captures the session passkey', () async {
    final radio = FakeAdminRadio();
    final admin = sessionFor(radio);
    final config = await admin.getConfig(AdminMessage_ConfigType.LORA_CONFIG);
    expect(config.lora.region, Config_LoRaConfig_RegionCode.US);
    expect(admin.hasFreshPasskey, isTrue);
    await admin.dispose();
  });

  for (final type in [AdminMessage_ModuleConfigType.TAK_CONFIG,
      AdminMessage_ModuleConfigType.MESHBEACON_CONFIG]) {
    test('empty ${type.name} reply is unavailable, not a timeout', () async {
      final radio = FakeAdminRadio()..readReply = AdminMessage(
        getModuleConfigResponse: ModuleConfig());
      addTearDown(radio.incoming.close);
      final admin = sessionFor(radio);
      addTearDown(admin.dispose);
      await expectLater(admin.getModuleConfig(type),
          throwsA(isA<MeshtasticSettingsUnavailable>()));
    });
  }

  for (final entry in [
    (AdminMessage_ModuleConfigType.TAK_CONFIG, ModuleConfig(tak: ModuleConfig_TAKConfig())),
    (AdminMessage_ModuleConfigType.MESHBEACON_CONFIG, ModuleConfig(meshBeacon: ModuleConfig_MeshBeaconConfig())),
  ]) {
    test('a radio returning ${entry.$1.name} opens a valid section', () async {
      final radio = FakeAdminRadio()..readReply = AdminMessage(getModuleConfigResponse: entry.$2);
      addTearDown(radio.incoming.close);
      final admin = sessionFor(radio); addTearDown(admin.dispose);
      final section = await admin.getModuleConfig(entry.$1);
      expect(section.whichPayloadVariant().index, entry.$1.value);
    });
  }

  test('matching request ID cannot substitute a different response kind', () async {
    final radio = FakeAdminRadio()..readReply = AdminMessage(getOwnerResponse: User());
    addTearDown(radio.incoming.close);
    final admin = sessionFor(radio);
    addTearDown(admin.dispose);
    await expectLater(admin.getConfig(AdminMessage_ConfigType.LORA_CONFIG),
        throwsA(isA<MeshtasticAdminException>()));
  });

  test('wrong configuration section fails before a draft can be edited', () async {
    final radio = FakeAdminRadio()..readReply = AdminMessage(
        getConfigResponse: Config(device: Config_DeviceConfig()));
    addTearDown(radio.incoming.close);
    final admin = sessionFor(radio);
    addTearDown(admin.dispose);
    await expectLater(admin.getConfig(AdminMessage_ConfigType.LORA_CONFIG),
        throwsA(isA<MeshtasticAdminException>()));
  });

  test('wrong module section fails instead of opening another editor', () async {
    final radio = FakeAdminRadio()..readReply = AdminMessage(
        getModuleConfigResponse: ModuleConfig(mqtt: ModuleConfig_MQTTConfig()));
    addTearDown(radio.incoming.close);
    final admin = sessionFor(radio);
    addTearDown(admin.dispose);
    await expectLater(admin.getModuleConfig(AdminMessage_ModuleConfigType.TAK_CONFIG),
        throwsA(isA<MeshtasticAdminException>()));
  });

  test('channel response preserves slot zero and checks the requested slot', () async {
    final radio = FakeAdminRadio()..readReply = AdminMessage(
        getChannelResponse: Channel(role: Channel_Role.PRIMARY));
    addTearDown(radio.incoming.close);
    final admin = sessionFor(radio);
    addTearDown(admin.dispose);
    expect((await admin.getChannel(0)).index, 0);
    await expectLater(admin.getChannel(1), throwsA(isA<MeshtasticAdminException>()));
  });

  test('a different sender cannot complete a local settings read', () async {
    final radio = FakeAdminRadio()..sender = 0x9999;
    addTearDown(radio.incoming.close);
    final admin = sessionFor(radio, timeout: const Duration(milliseconds: 50));
    addTearDown(admin.dispose);
    await expectLater(admin.getOwner(), throwsA(isA<MeshtasticAdminException>()));
    expect(admin.hasFreshPasskey, isFalse);
  });

  test('write fetches a passkey first and attaches it', () async {
    final radio = FakeAdminRadio();
    final admin = sessionFor(radio);
    await admin.setConfig(Config(
      lora: Config_LoRaConfig(region: Config_LoRaConfig_RegionCode.EU_868, hopLimit: 5),
    ));
    expect(radio.received.first.whichPayloadVariant(),
        AdminMessage_PayloadVariant.getOwnerRequest);
    expect(radio.received.last.sessionPasskey, [9, 9, 9, 9]);
    expect(radio.lora.lora.region, Config_LoRaConfig_RegionCode.EU_868);
    expect(radio.lora.lora.hopLimit, 5);
    await admin.dispose();
  });

  test('negative acknowledgement fails the write and drops the passkey', () async {
    final radio = FakeAdminRadio()..acceptedPasskey = const [1, 2, 3, 4];
    final admin = sessionFor(radio);
    await expectLater(
      admin.setConfig(Config(lora: Config_LoRaConfig(hopLimit: 4))),
      throwsA(isA<MeshtasticAdminException>().having(
          (e) => e.message, 'message', contains('ADMIN_BAD_SESSION_KEY'))),
    );
    expect(admin.hasFreshPasskey, isFalse);
    expect(radio.lora.lora.hopLimit, 3);
    await admin.dispose();
  });

  test('times out when the radio does not answer', () async {
    final radio = FakeAdminRadio()..silent = true;
    final admin = sessionFor(radio, timeout: const Duration(milliseconds: 50));
    await expectLater(
      admin.getOwner(),
      throwsA(isA<MeshtasticAdminException>()),
    );
    await admin.dispose();
  });

  test('ignores responses to other requests and malformed frames', () async {
    final radio = FakeAdminRadio();
    final admin = sessionFor(radio);
    radio.incoming.add(Uint8List.fromList([0xff, 0xff, 0xff]));
    radio._reply(424242, AdminMessage(getOwnerResponse: User(longName: 'Other')));
    final owner = await admin.getOwner();
    expect(owner.longName, 'Trail');
    await admin.dispose();
  });

  test('an unasked admin packet cannot replace the session passkey', () async {
    final radio = FakeAdminRadio();
    final admin = sessionFor(radio);
    await admin.getOwner();
    expect(admin.hasFreshPasskey, isTrue);
    // A reply to a request this session never sent, carrying another key.
    radio._reply(424242, AdminMessage(
      getOwnerResponse: User(longName: 'Other'),
      sessionPasskey: const [6, 6, 6, 6],
    ));
    // Nor does a packet with no request ID at all.
    radio._emit(Data(
      portnum: PortNum.ADMIN_APP,
      payload: AdminMessage(sessionPasskey: const [7, 7, 7, 7]).writeToBuffer(),
    ));
    await Future<void>.delayed(Duration.zero);
    await admin.setConfig(Config(lora: Config_LoRaConfig(hopLimit: 4)));
    expect(radio.received.last.sessionPasskey, [9, 9, 9, 9]);
    await admin.dispose();
  });

  test('editTransaction wraps writes in begin and commit', () async {
    final radio = FakeAdminRadio();
    final admin = sessionFor(radio);
    await admin.editTransaction(() => admin.setConfig(
          Config(lora: Config_LoRaConfig(hopLimit: 2)),
        ));
    final kinds = radio.received.map((m) => m.whichPayloadVariant()).toList();
    expect(kinds, [
      AdminMessage_PayloadVariant.getOwnerRequest,
      AdminMessage_PayloadVariant.beginEditSettings,
      AdminMessage_PayloadVariant.setConfig,
      AdminMessage_PayloadVariant.commitEditSettings,
    ]);
    await admin.dispose();
  });
}
