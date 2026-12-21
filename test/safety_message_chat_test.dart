import 'dart:convert';

import 'package:bastion/main.dart';
import 'package:bastion/services/bastion_chat_message.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

BastionChatMessage _dm(int id, String text) => BastionChatMessage(
      packetId: id,
      from: 0x55,
      to: 1,
      channel: 0,
      text: text,
      timestamp: DateTime.now().subtract(Duration(minutes: 20 - id)),
      direction: BastionMessageDirection.incoming,
      deliveryState: BastionDeliveryState.received,
    );

void main() {
  setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

  testWidgets('a beacon shows as an SOS, its cancel as an all clear, a drill as a drill', (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await SharedPreferencesAsync().setString('bastion.comms.archive.v1', jsonEncode({
      'messages': [
        _dm(1, 'MECP/0/B01 D01 P05 51.5007,-0.1246').toJson(),
        _dm(2, 'plain words').toJson(),
        _dm(3, 'MECP/3/B03').toJson(),
        _dm(4, 'MECP/0/B01 P05 51.5007,-0.1246 fell on the ridge').toJson(),
      ],
      'pending': [],
    }));
    await tester.pumpWidget(const BastionApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.chat_bubble_outline).last);
    await tester.pumpAndSettle();
    expect(find.textContaining('SOS: fell on the ridge'), findsOneWidget, reason: 'the chat list says it in words');
    await tester.tap(find.byKey(const ValueKey('conversation-dm85')));
    await tester.pumpAndSettle();

    Finder inBubble(int id, Finder f) => find.descendant(of: find.byKey(ValueKey('bubble-85-$id')), matching: f);
    expect(inBubble(4, find.byKey(const ValueKey('chat-safety-sos'))), findsOneWidget);
    expect(inBubble(4, find.byIcon(Icons.sos)), findsOneWidget);
    expect(inBubble(4, find.text('SOS')), findsOneWidget);
    expect(inBubble(4, find.text('MECP/0/B01 P05 51.5007,-0.1246 fell on the ridge')), findsOneWidget,
        reason: 'the message as sent stays readable');
    expect(inBubble(3, find.text('All clear')), findsOneWidget);
    expect(inBubble(1, find.text('Drill, not a real emergency')), findsOneWidget);
    expect(inBubble(1, find.byIcon(Icons.sos)), findsNothing);
    expect(find.byKey(const ValueKey('chat-safety-sos')), findsOneWidget);
    expect(inBubble(2, find.byKey(const ValueKey('chat-safety-allClear'))), findsNothing);
  });
}
