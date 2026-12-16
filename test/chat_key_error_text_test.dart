import 'dart:typed_data';


import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/main.dart';
import 'package:bastion/services/bastion_chat_message.dart';
import 'package:bastion/services/bastion_conversations.dart';
import 'package:bastion/services/meshtastic_node_database.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// A radio holding one direct message to node 5 that failed with NO_CHANNEL,
/// knowing node 5's key or not.
class _Radio extends MeshtasticRadioCoordinator {
  _Radio({required this.hasKey});
  final bool hasKey;

  @override
  List<MeshtasticNode> get allNodes => [
    MeshtasticNode(
      num: 5,
      longName: 'Five',
      hopsAway: 0,
      lastHeard: DateTime.now(),
      publicKey: hasKey ? Uint8List(32) : null,
    ),
  ];

  @override
  List<MeshtasticNode> get nodes => allNodes;

  @override
  List<BastionChatMessage> get messages => [
    BastionChatMessage(
      packetId: 7,
      from: 1,
      to: 5,
      channel: 0,
      text: 'hello five',
      timestamp: DateTime.now(),
      direction: BastionMessageDirection.outgoing,
      deliveryState: BastionDeliveryState.failed,
      failureCode: 6,
    ),
  ];
}

Future<void> _open(WidgetTester tester, _Radio radio) async {
  addTearDown(radio.dispose);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ChatThreadPage(radio: radio, conversation: const BastionConversation.direct(5)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

  testWidgets('a keyed direct message the other radio cannot open blames the key', (tester) async {
    await _open(tester, _Radio(hasKey: true));
    expect(find.textContaining("couldn't decrypt it"), findsOneWidget);
    expect(find.textContaining('share the same channel'), findsNothing);

    final why = find.byKey(const ValueKey('chat-why-7'));
    await tester.ensureVisible(why);
    await tester.tap(why);
    await tester.pumpAndSettle();
    expect(find.textContaining('Radios keep an old key'), findsOneWidget);
    expect(find.textContaining('Send it again. Mesh messages'), findsNothing);
  });

  testWidgets('without their key the message went on a channel, so the channel is blamed', (tester) async {
    await _open(tester, _Radio(hasKey: false));
    expect(find.textContaining('share the same channel'), findsOneWidget);
    expect(find.textContaining("couldn't decrypt it"), findsNothing);
  });
}
