import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/main.dart';
import 'package:bastion/services/bastion_conversations.dart';
import 'package:bastion/services/bastion_demo_radio.dart';
import 'package:bastion/services/bastion_scheduled_messages.dart';
import 'package:bastion/services/bastion_scheduled_sender.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  final t0 = DateTime(2026, 12, 10, 9);
  late BastionScheduledMessages store;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    store = BastionScheduledMessages();
  });

  test('due messages wait while the radio is not ready', () async {
    await store.add(text: 'hi', destination: 7, channel: 0, dueAt: t0);
    var ready = false;
    final sent = <String>[];
    final sender = BastionScheduledSender(
      store: store,
      ready: () => ready,
      send: (m) async => sent.add(m.text),
      clock: () => t0,
    );

    await sender.tick();
    expect(sent, isEmpty);
    expect(store.items, hasLength(1));

    ready = true;
    await sender.tick();
    expect(sent, ['hi']);
    expect(store.items, isEmpty);
  });

  test('a failed send keeps the message for the next check', () async {
    await store.add(text: 'hi', destination: 7, channel: 0, dueAt: t0);
    final sender = BastionScheduledSender(
      store: store,
      ready: () => true,
      send: (_) async => throw StateError('radio busy'),
      clock: () => t0,
    );

    await sender.tick();
    expect(store.items, hasLength(1));
  });

  test('the timer checks the list on its own', () async {
    await store.add(text: 'hi', destination: 7, channel: 0, dueAt: t0);
    final sent = <String>[];
    final sender = BastionScheduledSender(
      store: store,
      ready: () => true,
      send: (m) async => sent.add(m.text),
      every: const Duration(milliseconds: 20),
      clock: () => t0,
    )..start();
    addTearDown(sender.dispose);

    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(sent, ['hi']);
  });

  testWidgets('a demo chat offers no scheduling', (tester) async {
    final demo = BastionDemoRadio();
    addTearDown(demo.dispose);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ChatThreadPage(
          radio: demo,
          conversation: const BastionConversation.channel(0),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('chat-send')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-schedule')), findsNothing);
  });
}
