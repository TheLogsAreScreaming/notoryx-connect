import 'dart:async';

import 'bastion_scheduled_messages.dart';

/// Sends scheduled messages when they fall due.
///
/// It is owned by the app shell and wired to the real radio, so scheduled
/// messages go out whichever tab is open and are never handed to the demo
/// radio (which would drop them from the list as if they had been sent).
class BastionScheduledSender {
  BastionScheduledSender({
    required this.store,
    required this.ready,
    required this.send,
    this.every = const Duration(seconds: 20),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final BastionScheduledMessages store;

  /// Whether the radio can take a message right now.
  final bool Function() ready;

  /// Puts one message on the air. Throwing keeps it listed for a retry.
  final Future<void> Function(BastionScheduledMessage message) send;

  /// How often the list is checked.
  final Duration every;

  final DateTime Function() _clock;
  Timer? _timer;

  void start() {
    _timer ??= Timer.periodic(every, (_) => unawaited(tick()));
  }

  /// Sends whatever is due now, if the radio is ready.
  Future<void> tick() async {
    if (!ready()) return;
    await store.flushDue(_clock(), send);
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}
