import 'package:bastion/services/bastion_chat_message.dart';
import 'package:bastion/services/bastion_field_alerts.dart';
import 'package:bastion/services/bastion_trip.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const me = 0x10;
const alice = 0xa1;
const bob = 0xb2;

class FakeRadio implements TripRadio {
  @override
  bool isReady = true;
  @override
  int? localNodeNum = me;
  @override
  ({double? latitude, double? longitude, int? battery}) localStatus =
      (latitude: 35.12345, longitude: -83.5, battery: 80);
  @override
  final List<BastionChatMessage> messages = [];
  final Map<int, DateTime> heard = {};
  final List<({String text, int destination, int channel})> sent = [];
  final List<BastionFieldAlert> alerts = [];
  final Set<int> failTo = {};
  var _id = 1000;

  @override
  double? channelUtilization;
  @override
  bool linkSilent = false;
  @override
  DateTime? lastHeard(int node) => heard[node];
  @override
  String nodeName(int node) => switch (node) { alice => 'Alice', bob => 'Bob', _ => '!$node' };
  @override
  void alert(BastionFieldAlert alert) => alerts.add(alert);

  @override
  Future<int> sendText({required String text, required int destination, required int channel}) async {
    if (failTo.contains(destination)) throw StateError('queue full');
    sent.add((text: text, destination: destination, channel: channel));
    final id = _id++;
    messages.add(BastionChatMessage(packetId: id, from: me, to: destination, channel: channel, text: text,
        timestamp: DateTime.utc(2026), direction: BastionMessageDirection.outgoing,
        deliveryState: BastionDeliveryState.sent));
    return id;
  }

  void setState(int packetId, BastionDeliveryState state) {
    final i = messages.indexWhere((m) => m.packetId == packetId);
    messages[i] = messages[i].copyWith(deliveryState: state);
  }
}

void main() {
  late FakeRadio radio;
  late DateTime now;
  late BastionTripController trip;

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    radio = FakeRadio();
    now = DateTime.utc(2026, 10, 24, 9);
    trip = BastionTripController(radio: radio, clock: () => now);
    await trip.load();
  });
  tearDown(() => trip.dispose());

  group('messages', () {
    test('check-in carries label, UTC time, position and battery', () {
      expect(checkInText("I'm OK", DateTime.utc(2026, 10, 24, 9, 5), latitude: 35.1, longitude: -83.2, battery: 80),
          "[NOTORYX Check-in] I'm OK | 2026-10-24 09:05 UTC | Pos 35.10000,-83.20000 | Battery 80%");
    });

    test('external power and missing positions are left out of a check-in', () {
      expect(checkInText('At camp', DateTime.utc(2026), latitude: 0, longitude: 0, battery: 101),
          '[NOTORYX Check-in] At camp | 2026-01-01 00:00 UTC');
    });

    test('SOS always says whether a position is included', () {
      expect(sosText(DateTime.utc(2026)), '[NOTORYX SOS] Need help | 2026-01-01 00:00 UTC | No position');
      expect(sosAllClearText(DateTime.utc(2026)), '[NOTORYX SOS] All clear | 2026-01-01 00:00 UTC');
    });
  });

  test('a check-in goes to every trip contact and tracks delivery', () async {
    await trip.updatePlan(trip.plan.copyWith(members: [alice, bob]));
    await trip.checkIn("I'm OK");
    expect(radio.sent.map((s) => s.destination), [alice, bob]);
    expect(radio.sent.first.text, startsWith("[NOTORYX Check-in] I'm OK"));
    final record = trip.lastCheckIn!;
    radio.setState(record.packets[alice]!, BastionDeliveryState.delivered);
    radio.setState(record.packets[bob]!, BastionDeliveryState.failed);
    expect(trip.delivery(record), {alice: BastionDeliveryState.delivered, bob: BastionDeliveryState.failed});

    await trip.resendFailed();
    expect(radio.sent.last.destination, bob);
    expect(trip.delivery(trip.lastCheckIn!)[bob], BastionDeliveryState.sent);
    expect(trip.checkIns, hasLength(1));
  });

  test('check-in needs a radio and trip contacts', () async {
    expect(trip.checkInBlocked, 'Choose trip contacts first.');
    await trip.updatePlan(trip.plan.copyWith(members: [alice]));
    radio.isReady = false;
    expect(() => trip.checkIn("I'm OK"), throwsStateError);
  });

  test('a contact that cannot be queued is reported, others still get it', () async {
    await trip.updatePlan(trip.plan.copyWith(members: [alice, bob]));
    radio.failTo.add(alice);
    await trip.checkIn('Delayed');
    expect(radio.sent.map((s) => s.destination), [bob]);
    expect(trip.problem, contains('queue full'));
  });

  test('SOS keeps repeating with no limit, further apart over time', () async {
    await trip.updatePlan(trip.plan.copyWith(members: [alice], sosChannel: 2));
    await trip.startSos();
    expect(radio.sent.map((s) => (s.destination, s.channel)), [(alice, 0), (0xffffffff, 2)]);
    expect(radio.sent.first.text, contains('Pos 35.12345,-83.50000'));

    now = now.add(const Duration(minutes: 4));
    await trip.tick();
    expect(trip.sos.sends, 1);
    // Ten hours of ticks every 30 seconds.
    final gaps = <Duration>[];
    var last = now.subtract(const Duration(minutes: 4));
    for (var i = 0; i < 1200; i++) {
      now = now.add(const Duration(seconds: 30));
      final before = trip.sos.sends;
      await trip.tick();
      if (trip.sos.sends > before) {
        gaps.add(now.difference(last));
        last = now;
      }
    }
    expect(trip.sos.active, isTrue);
    expect(trip.sos.nextSendAt, isNotNull);
    // 6 in the first half hour, 6 in the next hour, 6 in the next two
    // hours, then every 30 minutes: far more than the old 12, far fewer
    // than every 5 minutes (120).
    expect(trip.sos.sends, inInclusiveRange(30, 32));
    expect(gaps.first, sosRepeatInterval);
    expect(gaps.last, sosMaxGap);
    for (var i = 1; i < gaps.length; i++) {
      expect(gaps[i] >= gaps[i - 1], isTrue, reason: 'gaps never shrink');
    }
  });

  test('busy channel backoff still stretches the growing gaps', () async {
    await trip.updatePlan(trip.plan.copyWith(members: [alice]));
    radio.channelUtilization = 45;
    await trip.startSos();
    await trip.tick();
    expect(trip.sos.intervalScale, 3);
    expect(trip.sos.nextSendAt, trip.sos.lastSentAt!.add(sosRepeatInterval * 3));
    expect(sosBaseGap(0), sosRepeatInterval);
    expect(sosBaseGap(6), sosRepeatInterval * 2);
    expect(sosBaseGap(12), sosRepeatInterval * 4);
    expect(sosBaseGap(100), sosMaxGap);
  });

  test('SOS resumes after a restart and sends once a radio is ready', () async {
    await trip.updatePlan(trip.plan.copyWith(members: [alice]));
    await trip.startSos();

    radio.isReady = false;
    now = now.add(const Duration(minutes: 20));
    final again = BastionTripController(radio: radio, clock: () => now);
    addTearDown(again.dispose);
    await again.load();
    expect(again.sos.active, isTrue);
    expect(again.sos.shown, isTrue);
    expect(again.sos.sends, 1);
    await again.tick();
    expect(again.sos.sends, 1, reason: 'no radio yet');
    radio.isReady = true;
    await again.tick();
    expect(again.sos.sends, 2);
    expect(radio.sent.last.text, startsWith('[NOTORYX SOS] Need help'));
  });

  test('a reply after a restart still acknowledges the resumed SOS', () async {
    await trip.updatePlan(trip.plan.copyWith(members: [alice]));
    await trip.startSos();
    final again = BastionTripController(radio: radio, clock: () => now);
    addTearDown(again.dispose);
    await again.load();
    radio.messages.add(BastionChatMessage(packetId: 9, from: alice, to: me, channel: 0, text: 'Coming',
        timestamp: now.add(const Duration(minutes: 1)), direction: BastionMessageDirection.incoming,
        deliveryState: BastionDeliveryState.received));
    now = now.add(const Duration(minutes: 2));
    await again.tick();
    expect(again.sos.acknowledgedBy, 'Alice');
    final third = BastionTripController(radio: radio, clock: () => now);
    addTearDown(third.dispose);
    await third.load();
    expect(third.sos.acknowledgedBy, 'Alice');
    expect(third.sos.nextSendAt, isNull);
  });

  test('a reply from a trip contact acknowledges the SOS and stops repeats', () async {
    await trip.updatePlan(trip.plan.copyWith(members: [alice]));
    await trip.startSos();
    radio.messages.add(BastionChatMessage(packetId: 1, from: alice, to: me, channel: 0, text: 'On my way',
        timestamp: now.add(const Duration(minutes: 1)), direction: BastionMessageDirection.incoming,
        deliveryState: BastionDeliveryState.received));
    now = now.add(const Duration(minutes: 6));
    await trip.tick();
    expect(trip.sos.acknowledgedBy, 'Alice');
    expect(trip.sos.sends, 1);
    expect(radio.alerts.single.kind, BastionAlertKind.sosAcknowledged);
  });

  test("I'm safe sends one all-clear and ends the SOS", () async {
    await trip.updatePlan(trip.plan.copyWith(members: [alice]));
    await trip.startSos();
    await trip.stopSos(allClear: true);
    expect(trip.sos.active, isFalse);
    expect(radio.sent.last.text, startsWith('[NOTORYX SOS] All clear'));
    now = now.add(const Duration(minutes: 10));
    await trip.tick();
    expect(radio.sent, hasLength(2));
  });

  test('SOS without contacts or channel is refused', () {
    expect(trip.sosBlocked, isNotNull);
    expect(trip.startSos, throwsStateError);
  });

  test('reminder fires once after the interval and rearms on check-in', () async {
    await trip.updatePlan(trip.plan.copyWith(members: [alice], reminderMinutes: 30, overdueMinutes: 0));
    await trip.startTrip();
    now = now.add(const Duration(minutes: 29));
    await trip.tick();
    expect(radio.alerts, isEmpty);
    now = now.add(const Duration(minutes: 2));
    await trip.tick();
    await trip.tick();
    expect(radio.alerts.map((a) => a.kind), [BastionAlertKind.checkInDue]);
    await trip.checkIn("I'm OK");
    now = now.add(const Duration(minutes: 31));
    await trip.tick();
    expect(radio.alerts.map((a) => a.kind), [BastionAlertKind.checkInDue, BastionAlertKind.checkInDue]);
  });

  test('overdue contacts alert once and rearm when heard again', () async {
    await trip.updatePlan(trip.plan.copyWith(members: [alice, bob], overdueMinutes: 60));
    await trip.startTrip();
    radio.heard[bob] = now.add(const Duration(minutes: 30));
    now = now.add(const Duration(minutes: 61));
    await trip.tick();
    await trip.tick();
    expect(trip.overdue, [alice]);
    expect(radio.alerts.map((a) => (a.kind, a.nodeNum)), [(BastionAlertKind.contactOverdue, alice)]);
    radio.heard[alice] = now;
    await trip.tick();
    expect(trip.overdue, isEmpty);
    now = now.add(const Duration(minutes: 61));
    radio.heard[bob] = now;
    await trip.tick();
    expect(radio.alerts, hasLength(2));
  });

  test('no overdue alerts without an active trip', () async {
    await trip.updatePlan(trip.plan.copyWith(members: [alice], overdueMinutes: 30));
    now = now.add(const Duration(hours: 5));
    await trip.tick();
    expect(radio.alerts, isEmpty);
  });

  test('plan, check-ins and the active SOS persist', () async {
    await trip.updatePlan(trip.plan.copyWith(name: 'Ridge loop', members: [alice], reminderMinutes: 60));
    await trip.startTrip();
    await trip.checkIn('At camp');
    await trip.startSos();

    final again = BastionTripController(radio: radio, clock: () => now);
    await again.load();
    addTearDown(again.dispose);
    expect(again.plan.name, 'Ridge loop');
    expect(again.plan.members, [alice]);
    expect(again.plan.active, isTrue);
    expect(again.plan.startedAt, now);
    expect(again.lastCheckIn!.label, 'At camp');
    expect(again.sos.active, isTrue);
    await again.stopSos();
    final third = BastionTripController(radio: radio, clock: () => now);
    addTearDown(third.dispose);
    await third.load();
    expect(third.sos.active, isFalse);
  });

  test('a trip has at most six contacts', () {
    expect(() => trip.updatePlan(trip.plan.copyWith(members: [1, 2, 3, 4, 5, 6, 7])), throwsArgumentError);
  });

  group('airtime-aware SOS', () {
    test('repeats stretch only on a busy channel', () {
      expect(sosIntervalScale(null), 1);
      expect(sosIntervalScale(10), 1);
      expect(sosIntervalScale(25), 2);
      expect(sosIntervalScale(45), 3);
    });

    test('the interval follows the scale and the repeat count is kept', () {
      final at = DateTime.utc(2026, 11, 8, 12);
      final state = SosState(active: true, startedAt: at).sent(at).withIntervalScale(2);
      expect(SosState.fromJson(state.toJson()).toJson(), state.toJson());
      expect(state.dueAt(at.add(sosRepeatInterval)), isFalse);
      expect(state.dueAt(at.add(sosRepeatInterval * 2)), isTrue);
      expect(state.nextSendAt, at.add(sosRepeatInterval * 2));
      expect(state.sent(at).intervalScale, 2);
      expect(state.sent(at).sends, 2);
    });
  });

  group('status buttons', () {
    test('Need help and Pick me up are offered and go out as plain check-ins', () async {
      expect(checkInLabels, containsAllInOrder(["I'm OK", 'At camp', 'Delayed', 'Heading back', 'Need help', 'Pick me up']));
      await trip.updatePlan(trip.plan.copyWith(members: [alice]));
      await trip.checkIn('Need help');
      expect(radio.sent.single.text, startsWith('[NOTORYX Check-in] Need help | '));
      expect(checkInLabelOf(radio.sent.single.text), 'Need help');
      expect(checkInLabelOf('hello'), isNull);
    });
  });

  group('are you OK sweep', () {
    BastionChatMessage from(int node, String text, {int id = 1, int minutes = 1}) => BastionChatMessage(
        packetId: id, from: node, to: me, channel: 0, text: text,
        timestamp: now.add(Duration(minutes: minutes)), direction: BastionMessageDirection.incoming,
        deliveryState: BastionDeliveryState.received);

    test('asks every contact and shows who answered with what', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice, bob]));
      await trip.startSweep();
      expect(radio.sent.map((s) => s.destination), [alice, bob]);
      expect(isOkRequest(radio.sent.first.text), isTrue);
      expect(checkInLabelOf(radio.sent.first.text), isNull, reason: 'a question is not a check-in');
      expect(trip.sweepAnswers, {alice: null, bob: null});

      radio.messages.add(from(alice, checkInText('Need help', now), id: 2));
      expect(trip.sweepAnswers, {alice: 'Need help', bob: null});
      radio.messages.add(from(bob, 'all good here', id: 3, minutes: 2));
      expect(trip.sweepAnswers, {alice: 'Need help', bob: 'all good here'});

      final again = BastionTripController(radio: radio, clock: () => now);
      addTearDown(again.dispose);
      await again.load();
      expect(again.sweep!.members, [alice, bob]);
      await again.clearSweep();
      expect(again.sweepAnswers, isEmpty);
    });

    test('answers from the other apps are read, whatever their capitals', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice, bob]));
      await trip.startSweep();
      radio.messages.add(from(alice, '[NOTORYX Check-in] At Camp | 2026-12-19 13:00 UTC', id: 2));
      radio.messages.add(from(bob, 'MECP/0/B01 fell on the ridge', id: 3));
      expect(trip.sweepAnswers, {alice: 'At camp', bob: 'MECP/0/B01 fell on the ridge'});
      expect(isUrgentAnswer(trip.sweepAnswers[bob]!), isTrue);
      expect(isUrgentAnswer(trip.sweepAnswers[alice]!), isFalse);

      // Their own question or a practice beacon is not an answer.
      radio.messages.add(from(alice, '[NOTORYX Check-in] Are you OK? | 2026-12-19 13:00 UTC', id: 4, minutes: 2));
      radio.messages.add(from(bob, 'MECP/0/B01 D01', id: 5, minutes: 2));
      expect(trip.sweepAnswers, {alice: 'At camp', bob: 'MECP/0/B01 fell on the ridge'});
    });

    test('a question in the form Connect first used is still a question', () async {
      radio.messages.add(from(bob, '[NOTORYX Check] Are you OK? | 2026-12-19 13:00 UTC', id: 5));
      expect(trip.okRequest?.from, bob);
    });

    test('messages from before the question do not count', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice]));
      radio.messages.add(from(alice, checkInText("I'm OK", now), id: 2, minutes: -5));
      await trip.startSweep();
      expect(trip.sweepAnswers, {alice: null});
    });

    test('an incoming question can be answered with one tap', () async {
      radio.messages.add(from(bob, okRequestText(now), id: 5));
      expect(trip.okRequest?.from, bob);
      await trip.answerOkRequest("I'm OK");
      expect(radio.sent.single.destination, bob);
      expect(checkInLabelOf(radio.sent.single.text), "I'm OK");
      expect(trip.okRequest, isNull);
    });

    test('a question is dismissed, answered or old enough drops off', () async {
      radio.messages.add(from(bob, okRequestText(now), id: 5));
      trip.dismissOkRequest();
      expect(trip.okRequest, isNull);
      radio.messages.add(from(alice, okRequestText(now), id: 6, minutes: 2));
      expect(trip.okRequest?.from, alice);
      now = now.add(okRequestShownFor + const Duration(minutes: 5));
      expect(trip.okRequest, isNull);
    });

    test('a question from a contact does not acknowledge an SOS', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice]));
      await trip.startSos();
      radio.messages.add(from(alice, okRequestText(now), id: 7));
      now = now.add(const Duration(minutes: 2));
      await trip.tick();
      expect(trip.sos.acknowledgedBy, isNull);
    });
  });

  group('silent SOS (duress)', () {
    test('sends like an SOS but is not shown and stays out of the chats', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice], sosChannel: 1));
      await trip.startSilentSos();
      expect(trip.sos.active, isTrue);
      expect(trip.sos.shown, isFalse);
      expect(radio.sent.map((s) => s.text.startsWith('[NOTORYX SOS] Need help')), [true, true]);
      for (final m in radio.messages) {
        expect(trip.isQuiet(m), isTrue);
      }
      expect(trip.problem, isNull);
    });

    test('survives a restart and is acknowledged without a notification', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice]));
      await trip.startSilentSos();
      final again = BastionTripController(radio: radio, clock: () => now);
      addTearDown(again.dispose);
      await again.load();
      expect(again.sos.silent, isTrue);
      expect(again.isQuiet(radio.messages.single), isTrue);
      radio.messages.add(BastionChatMessage(packetId: 9, from: alice, to: me, channel: 0, text: 'ok',
          timestamp: now.add(const Duration(minutes: 1)), direction: BastionMessageDirection.incoming,
          deliveryState: BastionDeliveryState.received));
      now = now.add(const Duration(minutes: 2));
      await again.tick();
      expect(again.sos.acknowledgedBy, 'Alice');
      expect(radio.alerts, isEmpty);
    });

    test('waits for a radio instead of failing', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice]));
      radio.isReady = false;
      await trip.startSilentSos();
      expect(radio.sent, isEmpty);
      expect(trip.sos.active, isTrue);
      radio.isReady = true;
      await trip.tick();
      expect(radio.sent, hasLength(1));
    });

    test('does nothing without anyone to alert', () async {
      await trip.startSilentSos();
      expect(trip.sos.active, isFalse);
    });

    test('a visible SOS takes over a silent one', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice]));
      await trip.startSilentSos();
      await trip.startSos();
      expect(trip.sos.shown, isTrue);
      expect(trip.isQuiet(radio.messages.last), isFalse);
    });

    test('a quiet alert message goes once, with time and position, hidden', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice, bob]));
      await trip.sendQuietAlert('Help quietly');
      expect(radio.sent.map((s) => s.destination), [alice, bob]);
      expect(radio.sent.first.text, 'Help quietly | 2026-10-24 09:00 UTC | Pos 35.12345,-83.50000 | Battery 80%');
      expect(radio.messages.every(trip.isQuiet), isTrue);
      expect(trip.sos.active, isFalse);
    });

    test('a quiet message stays hidden when it is resent under a new packet id', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice]));
      await trip.startSilentSos();
      // What the messaging service does after fetching a missing key.
      final sent = radio.messages.single;
      radio.messages[0] = BastionChatMessage(packetId: 777777, from: sent.from, to: sent.to, channel: sent.channel,
          text: sent.text, timestamp: sent.timestamp, direction: sent.direction,
          deliveryState: BastionDeliveryState.sent);
      expect(trip.isQuiet(radio.messages.single), isTrue);
      final again = BastionTripController(radio: radio, clock: () => now);
      addTearDown(again.dispose);
      await again.load();
      expect(again.isQuiet(radio.messages.single), isTrue, reason: 'after a restart too');
      expect(trip.isQuiet(BastionChatMessage(packetId: 1, from: me, to: alice, channel: 0, text: 'hello',
          timestamp: now, direction: BastionMessageDirection.outgoing, deliveryState: BastionDeliveryState.sent)), isFalse);
    });

    test('every duress unlock sends, even after an earlier SOS was answered', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice]));
      await trip.startSilentSos();
      radio.messages.add(BastionChatMessage(packetId: 9, from: alice, to: me, channel: 0, text: 'ok',
          timestamp: now.add(const Duration(minutes: 1)), direction: BastionMessageDirection.incoming,
          deliveryState: BastionDeliveryState.received));
      now = now.add(const Duration(minutes: 2));
      await trip.tick();
      expect(trip.sos.acknowledgedBy, 'Alice');

      now = now.add(const Duration(hours: 1));
      await trip.startSilentSos();
      expect(radio.sent, hasLength(2), reason: 'the second duress unlock sends at once');
      expect(trip.sos.acknowledgedBy, isNull, reason: 'the old reply does not answer the new SOS');
      expect(trip.sos.silent, isTrue);
      now = now.add(const Duration(minutes: 5));
      await trip.tick();
      expect(radio.sent, hasLength(3), reason: 'and it repeats');
    });

    test('a duress unlock during a visible SOS turns it into a fresh silent one', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice]));
      await trip.startSos();
      await trip.startSilentSos();
      expect(radio.sent, hasLength(2));
      expect((trip.sos.silent, trip.sos.sends), (true, 1));
    });

    test('a duress message without a radio waits outside the send queue', () async {
      await trip.updatePlan(trip.plan.copyWith(sosChannel: 3));
      radio.isReady = false;
      await trip.sendQuietAlert('Code red');
      expect(radio.sent, isEmpty, reason: 'nothing queued, so no queued count shows');
      expect(trip.pendingAlert, startsWith('Code red'));
      final again = BastionTripController(radio: radio, clock: () => now);
      addTearDown(again.dispose);
      await again.load();
      expect(again.pendingAlert, trip.pendingAlert, reason: 'it survives a restart');
      radio.isReady = true;
      await again.tick();
      expect(radio.sent.map((s) => (s.destination, s.channel)), [(0xffffffff, 3)],
          reason: 'with only an SOS channel set, it goes there');
      expect(radio.messages.every(again.isQuiet), isTrue);
      expect(again.pendingAlert, isNull);
      await again.tick();
      expect(radio.sent, hasLength(1));
    });
  });

  group('SOS acknowledgment', () {
    BastionChatMessage from(int node, String text, {int id = 50}) => BastionChatMessage(
        packetId: id, from: node, to: me, channel: 0, text: text,
        timestamp: now.add(const Duration(minutes: 1)), direction: BastionMessageDirection.incoming,
        deliveryState: BastionDeliveryState.received);

    test("a contact's own check-in, SOS or question does not stop my SOS", () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice]));
      await trip.startSos();
      radio.messages
        ..add(from(alice, checkInText("I'm OK", now), id: 51))
        ..add(from(alice, sosText(now), id: 52))
        ..add(from(alice, okRequestText(now), id: 53))
        ..add(from(alice, 'MECP/0/B01 P05 51.5007,-0.1246', id: 55))
        ..add(from(alice, 'MECP/3/B03', id: 56));
      now = now.add(const Duration(minutes: 6));
      await trip.tick();
      expect(trip.sos.acknowledgedBy, isNull);
      expect(trip.sos.sends, 2, reason: 'repeats carry on');
      radio.messages.add(from(alice, 'Seen it, on my way', id: 54));
      await trip.tick();
      expect(trip.sos.acknowledgedBy, 'Alice');
    });

    test('nothing is sent into a silent link, and the send is not counted', () async {
      await trip.updatePlan(trip.plan.copyWith(members: [alice]));
      await trip.startSos();
      radio.linkSilent = true;
      now = now.add(const Duration(minutes: 30));
      await trip.tick();
      expect(trip.sos.sends, 1);
      radio.linkSilent = false;
      await trip.tick();
      expect(trip.sos.sends, 2);
      expect(trip.sos.interval, sosRepeatInterval, reason: 'the gap did not grow while silent');
    });

    test('a clock that jumped back does not stall the SOS', () {
      final at = DateTime.utc(2026, 11, 8, 12);
      final state = SosState(active: true, startedAt: at).sent(at);
      expect(state.dueAt(at.subtract(const Duration(hours: 2))), isTrue);
      expect(state.dueAt(at.add(const Duration(minutes: 1))), isFalse);
    });
  });
}
