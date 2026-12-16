import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/main.dart';
import 'package:bastion/services/bastion_chat_message.dart';
import 'package:bastion/services/bastion_conversations.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// A radio holding one message that failed on channel "A" while it was in
/// slot 1, with [channelKeys] giving where the channels are now.
class _Radio extends MeshtasticRadioCoordinator {
  _Radio(this.channelKeys);

  @override
  final Map<int, String> channelKeys;
  final sent = <({int channel, String? key, String text})>[];

  @override
  List<BastionChatMessage> get messages => [
    BastionChatMessage(
      packetId: 7,
      from: 1,
      to: 0xffffffff,
      channel: 1,
      channelKey: 'A',
      text: 'for channel A',
      timestamp: DateTime.now(),
      direction: BastionMessageDirection.outgoing,
      deliveryState: BastionDeliveryState.failed,
    ),
  ];

  @override
  Future<int> sendText({
    required String text,
    int destination = 0xffffffff,
    int channel = 0,
    int? replyId,
    bool automation = false,
    String? channelKey,
  }) async {
    sent.add((channel: channel, key: channelKey, text: text));
    return 9;
  }
}

Future<void> _resend(WidgetTester tester, _Radio radio) async {
  addTearDown(radio.dispose);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ChatThreadPage(
        radio: radio,
        conversation: const BastionConversation.channel(1, channelKey: 'A'),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.longPress(find.text('for channel A'));
  await tester.pumpAndSettle();
  final resend = find.byKey(const ValueKey('chat-resend'));
  await tester.ensureVisible(resend);
  await tester.tap(resend);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

  testWidgets('resend follows a channel that moved to another slot', (tester) async {
    final radio = _Radio({0: 'P', 1: 'B', 2: 'A'});
    await _resend(tester, radio);
    expect(radio.sent, [(channel: 2, key: 'A', text: 'for channel A')]);
  });

  testWidgets('resend sends nothing when the channel is gone', (tester) async {
    final radio = _Radio({0: 'P', 1: 'B'});
    await _resend(tester, radio);
    expect(radio.sent, isEmpty);
    expect(find.textContaining('no longer on your radio'), findsOneWidget);
  });
}
