import 'dart:typed_data';

import 'package:bastion/generated/meshtastic/config.pb.dart';
import 'package:bastion/generated/meshtastic/mesh.pb.dart' as pb;
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/proto_form.dart';
import 'package:bastion/services/bastion_node_trust.dart';
import 'package:bastion/services/meshtastic_node_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _key = Uint8List(32)..[0] = 1;

Widget _host(Widget child) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

void main() {
  group('node marks', () {
    final full = MeshtasticNode(num: 1, publicKey: _key, keyVerified: true, signs: true);

    test('key mismatch > verified contact > signed node > lock', () {
      expect(BastionNodeTrust.of(full, keyChanged: true, firmware: '2.8.3'), NodeTrust.keyMismatch);
      expect(BastionNodeTrust.of(full, keyChanged: false, firmware: '2.8.3'), NodeTrust.verified);
      expect(
        BastionNodeTrust.of(MeshtasticNode(num: 1, publicKey: _key, signs: true), keyChanged: false, firmware: '2.8.3'),
        NodeTrust.signed,
      );
      expect(BastionNodeTrust.of(MeshtasticNode(num: 1, publicKey: _key), keyChanged: false, firmware: '2.8.3'),
          NodeTrust.encrypted);
      expect(BastionNodeTrust.of(const MeshtasticNode(num: 1), keyChanged: false, firmware: '2.8.3'), NodeTrust.none);
    });

    test('radios before 2.8 keep the lock', () {
      expect(BastionNodeTrust.of(full, keyChanged: false, firmware: '2.7.15'), NodeTrust.encrypted);
      expect(BastionNodeTrust.of(full, keyChanged: true, firmware: '2.7.15'), NodeTrust.keyMismatch);
      expect(BastionNodeTrust.of(full, keyChanged: false, firmware: null), NodeTrust.encrypted);
    });

    test('NodeInfo verified and signed flags are read', () {
      final node = MeshtasticNodeInfoCodec.fromProto(pb.NodeInfo(num: 3, isKeyManuallyVerified: true, hasXeddsaSigned: true));
      expect(node.keyVerified, isTrue);
      expect(node.signs, isTrue);
      expect(node.withRadioFlags(favorite: true).signs, isTrue);
    });
  });

  group('signing policy', () {
    testWidgets('Strict asks first; cancelling keeps the policy', (tester) async {
      final draft = Config_SecurityConfig();
      var changes = 0;
      await tester.pumpWidget(_host(StatefulBuilder(
        builder: (context, setState) => ProtoFieldList(
          message: draft,
          writable: () => draft,
          changed: () => setState(() => changes++),
          firmwareVersion: '2.8.3',
        ),
      )));
      expect(find.byKey(const ValueKey('signing-policy')), findsOneWidget);
      expect(find.text('Compatible'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('signing-2')));
      await tester.tap(find.byKey(const ValueKey('signing-2')));
      await tester.pumpAndSettle();
      expect(find.text('Drop all unsigned packets?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(draft.packetSignaturePolicy,
          Config_SecurityConfig_PacketSignaturePolicy.PACKET_SIGNATURE_POLICY_COMPATIBLE);
      expect(changes, 0);

      await tester.ensureVisible(find.byKey(const ValueKey('signing-2')));
      await tester.tap(find.byKey(const ValueKey('signing-2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('signing-strict-confirm')));
      await tester.pumpAndSettle();
      expect(draft.packetSignaturePolicy,
          Config_SecurityConfig_PacketSignaturePolicy.PACKET_SIGNATURE_POLICY_STRICT);

      // Balanced needs no confirmation.
      await tester.ensureVisible(find.byKey(const ValueKey('signing-1')));
      await tester.tap(find.byKey(const ValueKey('signing-1')));
      await tester.pumpAndSettle();
      expect(find.text('Drop all unsigned packets?'), findsNothing);
      expect(draft.packetSignaturePolicy,
          Config_SecurityConfig_PacketSignaturePolicy.PACKET_SIGNATURE_POLICY_BALANCED);
      expect(changes, 2);
    });

    testWidgets('is not offered before firmware 2.8', (tester) async {
      final draft = Config_SecurityConfig();
      await tester.pumpWidget(_host(ProtoFieldList(
        message: draft,
        writable: () => draft,
        changed: () {},
        firmwareVersion: '2.7.15',
      )));
      expect(find.byKey(const ValueKey('signing-policy')), findsNothing);
      expect(find.byKey(const ValueKey('signing-policy-unsupported')), findsOneWidget);
      expect(find.text('Needs firmware 2.8 or later.'), findsOneWidget);
    });
  });
}
