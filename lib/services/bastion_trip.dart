import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'bastion_chat_message.dart';
import 'bastion_field_alerts.dart';
import '../l10n/bastion_text.dart';

/// Check-in choices, in the order the buttons show them. These exact words
/// go on air and other NOTORYX apps read them, so they are never translated
/// ("Need help" matches the status other NOTORYX apps already receive).
const checkInLabels = ["I'm OK", 'At camp', 'Delayed', 'Heading back', 'Need help', 'Pick me up'];

/// Check-ins that ask for help, shown in the danger colour.
const urgentCheckInLabels = {'Need help', 'Pick me up'};

/// Time between the first SOS repeats.
const sosRepeatInterval = Duration(minutes: 5);

/// The longest base gap between SOS repeats, reached after about 3.5 hours.
const sosMaxGap = Duration(minutes: 30);

/// Base gap before the next SOS once [sends] have gone out. Close together at
/// first, when help is most likely nearby, then further apart, so an SOS that
/// runs for hours can't crowd the mesh: every 5 minutes for the first half
/// hour, every 10 for the next hour, every 20 for two hours, then every 30.
/// Busy channel backoff ([sosIntervalScale]) multiplies this.
Duration sosBaseGap(int sends) => switch (sends) {
  < 6 => sosRepeatInterval,
  < 12 => sosRepeatInterval * 2,
  < 18 => sosRepeatInterval * 4,
  _ => sosMaxGap,
};

/// Channel utilization (percent) above which SOS repeats are spaced out.
const sosBusyUtilization = 25.0;
const sosVeryBusyUtilization = 40.0;

/// Check-in reminder choices in minutes; 0 is off.
const reminderChoices = [0, 30, 60, 120, 240];

/// Overdue alert choices in minutes; 0 is off.
const overdueChoices = [0, 30, 60, 120, 240, 480];

/// Field messages stay well inside Meshtastic's text payload.
const fieldMessageLimit = 200;

/// A planned trip: who gets check-ins and SOS, and when to warn.
@immutable
class TripPlan {
  const TripPlan({
    this.name = 'My trip',
    this.members = const [],
    this.active = false,
    this.startedAt,
    this.overdueMinutes = 60,
    this.reminderMinutes = 0,
    this.sosChannel = -1,
  });

  final String name;

  /// Node numbers of the trip contacts (at most [maxMembers]).
  final List<int> members;
  final bool active;
  final DateTime? startedAt;

  /// Warn when a trip contact is silent this long; 0 is off.
  final int overdueMinutes;

  /// Remind me to check in this long after my last check-in; 0 is off.
  final int reminderMinutes;

  /// Channel an SOS is also broadcast on, or -1 for trip contacts only.
  final int sosChannel;

  static const maxMembers = 6;

  TripPlan copyWith({
    String? name,
    List<int>? members,
    bool? active,
    DateTime? startedAt,
    bool clearStartedAt = false,
    int? overdueMinutes,
    int? reminderMinutes,
    int? sosChannel,
  }) => TripPlan(
    name: name ?? this.name,
    members: members ?? this.members,
    active: active ?? this.active,
    startedAt: clearStartedAt ? null : startedAt ?? this.startedAt,
    overdueMinutes: overdueMinutes ?? this.overdueMinutes,
    reminderMinutes: reminderMinutes ?? this.reminderMinutes,
    sosChannel: sosChannel ?? this.sosChannel,
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'members': members,
    'active': active,
    'startedAt': startedAt?.millisecondsSinceEpoch,
    'overdueMinutes': overdueMinutes,
    'reminderMinutes': reminderMinutes,
    'sosChannel': sosChannel,
  };

  static TripPlan fromJson(Map<String, Object?> json) => TripPlan(
    name: json['name'] as String? ?? 'My trip',
    members: [for (final m in json['members'] as List? ?? const []) m as int],
    active: json['active'] as bool? ?? false,
    startedAt: json['startedAt'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(json['startedAt']! as int, isUtc: true),
    overdueMinutes: json['overdueMinutes'] as int? ?? 60,
    reminderMinutes: json['reminderMinutes'] as int? ?? 0,
    sosChannel: json['sosChannel'] as int? ?? -1,
  );
}

/// One check-in and the direct message sent to each trip contact.
@immutable
class CheckInRecord {
  const CheckInRecord({required this.label, required this.at, required this.text, required this.packets});

  final String label;
  final DateTime at;
  final String text;

  /// Packet id of the latest message to each contact (a resend replaces it).
  final Map<int, int> packets;

  CheckInRecord withPackets(Map<int, int> update) =>
      CheckInRecord(label: label, at: at, text: text, packets: {...packets, ...update});

  Map<String, Object?> toJson() => {
    'label': label,
    'at': at.millisecondsSinceEpoch,
    'text': text,
    'packets': {for (final e in packets.entries) '${e.key}': e.value},
  };

  static CheckInRecord fromJson(Map<String, Object?> json) => CheckInRecord(
    label: json['label']! as String,
    at: DateTime.fromMillisecondsSinceEpoch(json['at']! as int, isUtc: true),
    text: json['text'] as String? ?? '',
    packets: {
      for (final e in (json['packets'] as Map? ?? const {}).entries)
        int.parse(e.key as String): e.value as int,
    },
  );
}

/// How much to stretch SOS repeats for the channel's utilization (percent).
/// A busy channel loses more packets to collisions, and more repeats make
/// that worse for everyone, including this SOS. Never skips the first send.
int sosIntervalScale(double? channelUtilization) {
  final u = channelUtilization;
  if (u == null || u < sosBusyUtilization) return 1;
  return u < sosVeryBusyUtilization ? 2 : 3;
}

/// The SOS. It is saved, so it carries on after the app is closed or the
/// phone restarts, and it repeats until a trip contact replies or it is
/// stopped.
@immutable
class SosState {
  const SosState({
    this.active = false,
    this.startedAt,
    this.lastSentAt,
    this.sends = 0,
    this.acknowledgedBy,
    this.intervalScale = 1,
    this.silent = false,
  });

  final bool active;
  final DateTime? startedAt;
  final DateTime? lastSentAt;
  final int sends;

  /// Name of the trip contact whose reply acknowledged the SOS.
  final String? acknowledgedBy;

  /// 1 normally; 2 or 3 while the channel is busy.
  final int intervalScale;

  /// Started by the duress PIN: it is sent like any SOS, but nothing on
  /// screen shows it and the sent messages stay out of the chats.
  final bool silent;

  /// Time between repeats right now.
  Duration get interval => sosBaseGap(sends) * intervalScale;

  /// Whether the SOS banner shows it.
  bool get shown => active && !silent;

  static const idle = SosState();

  /// Whether another transmission is due at [now].
  /// A clock that jumped back (last send "in the future") counts as due, so
  /// a wrong phone clock can never stall an SOS.
  bool dueAt(DateTime now) {
    if (!active || acknowledgedBy != null) return false;
    final last = lastSentAt;
    if (last == null) return true;
    final since = now.difference(last);
    return since.isNegative || since >= interval;
  }

  /// When the next repeat goes out, or null when none will.
  DateTime? get nextSendAt => !active || acknowledgedBy != null ? null : lastSentAt?.add(interval);

  SosState _copy({DateTime? lastSentAt, int? sends, String? acknowledgedBy, int? intervalScale}) => SosState(
    active: active,
    startedAt: startedAt,
    lastSentAt: lastSentAt ?? this.lastSentAt,
    sends: sends ?? this.sends,
    acknowledgedBy: acknowledgedBy ?? this.acknowledgedBy,
    intervalScale: intervalScale ?? this.intervalScale,
    silent: silent,
  );

  SosState sent(DateTime at) => _copy(lastSentAt: at, sends: sends + 1);

  SosState acknowledged(String by) => _copy(acknowledgedBy: by);

  SosState withIntervalScale(int scale) => _copy(intervalScale: scale);

  Map<String, Object?> toJson() => {
    'active': active,
    'startedAt': startedAt?.millisecondsSinceEpoch,
    'lastSentAt': lastSentAt?.millisecondsSinceEpoch,
    'sends': sends,
    'acknowledgedBy': acknowledgedBy,
    'intervalScale': intervalScale,
    'silent': silent,
  };

  static SosState fromJson(Map<String, Object?> json) {
    DateTime? at(Object? ms) => ms is int ? DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true) : null;
    return SosState(
      active: json['active'] as bool? ?? false,
      startedAt: at(json['startedAt']),
      lastSentAt: at(json['lastSentAt']),
      sends: json['sends'] as int? ?? 0,
      acknowledgedBy: json['acknowledgedBy'] as String?,
      intervalScale: json['intervalScale'] as int? ?? 1,
      silent: json['silent'] as bool? ?? false,
    );
  }
}

/// An "Are you OK?" request sent to the trip contacts.
@immutable
class OkSweep {
  const OkSweep({required this.at, required this.members});

  final DateTime at;

  /// Who was asked.
  final List<int> members;

  Map<String, Object?> toJson() => {'at': at.millisecondsSinceEpoch, 'members': members};

  static OkSweep fromJson(Map<String, Object?> json) => OkSweep(
    at: DateTime.fromMillisecondsSinceEpoch(json['at']! as int, isUtc: true),
    members: [for (final m in json['members'] as List? ?? const []) m as int],
  );
}

/// How long an unanswered "Are you OK?" stays on Home.
const okRequestShownFor = Duration(hours: 6);

/// An "Are you OK?" someone sent to this radio, waiting for an answer.
typedef OkRequest = ({int from, int packetId, DateTime at});

String _stamp(DateTime at) => at.toUtc().toIso8601String().substring(0, 16).replaceFirst('T', ' ');

bool _usablePosition(double? lat, double? lon) =>
    lat != null && lon != null && lat.isFinite && lon.isFinite &&
    lat.abs() <= 90 && lon.abs() <= 180 && (lat.abs() > 0.000001 || lon.abs() > 0.000001);

String _withExtras(String text, {double? latitude, double? longitude, int? battery, bool sayNoPosition = false}) {
  if (_usablePosition(latitude, longitude)) {
    text += ' | Pos ${latitude!.toStringAsFixed(5)},${longitude!.toStringAsFixed(5)}';
  } else if (sayNoPosition) {
    text += ' | No position';
  }
  // 101 means external power, not a battery level.
  if (battery != null && battery >= 0 && battery <= 100) text += ' | Battery $battery%';
  if (utf8.encode(text).length > fieldMessageLimit) {
    throw ArgumentError('Message exceeds the $fieldMessageLimit-byte limit.');
  }
  return text;
}

/// A check-in message, as sent to each trip contact.
String checkInText(String label, DateTime at, {double? latitude, double? longitude, int? battery}) =>
    _withExtras('[NOTORYX Check-in] $label | ${_stamp(at)} UTC',
        latitude: latitude, longitude: longitude, battery: battery);

/// The SOS message. It always says whether a position is included, because
/// that is what responders need first.
String sosText(DateTime at, {double? latitude, double? longitude, int? battery}) =>
    _withExtras('[NOTORYX SOS] Need help | ${_stamp(at)} UTC',
        latitude: latitude, longitude: longitude, battery: battery, sayNoPosition: true);

const _checkInTag = '[NOTORYX Check-in] ';
const _sosTag = '[NOTORYX SOS]';
const _okRequestTag = '[NOTORYX Check] Are you OK?';

/// The "Are you OK?" request. Its own tag, so apps that read check-ins never
/// mistake the question for an answer.
String okRequestText(DateTime at) => '$_okRequestTag | ${_stamp(at)} UTC';

/// Whether [text] is an "Are you OK?" request.
bool isOkRequest(String text) => text.startsWith(_okRequestTag);

/// The status word of a check-in message, or null for any other text.
String? checkInLabelOf(String text) {
  if (!text.startsWith(_checkInTag)) return null;
  final label = text.substring(_checkInTag.length).split(' | ').first.trim();
  return label.isEmpty ? null : label;
}

/// Sent once when an SOS is stopped and the sender said they are safe.
String sosAllClearText(DateTime at) => '[NOTORYX SOS] All clear | ${_stamp(at)} UTC';

/// Trip contacts not heard for [overdue]. Time before the trip started
/// doesn't count, so nobody is overdue the moment a trip starts.
List<int> overdueMembers({
  required List<int> members,
  required DateTime? Function(int) lastHeard,
  required DateTime tripStarted,
  required DateTime now,
  required Duration overdue,
}) => members.where((member) {
  final heard = lastHeard(member);
  final since = heard == null || heard.isBefore(tripStarted) ? tripStarted : heard;
  return now.difference(since) >= overdue;
}).toList();

/// What the trip controller needs from the radio; faked in tests.
abstract interface class TripRadio {
  bool get isReady;
  int? get localNodeNum;
  ({double? latitude, double? longitude, int? battery}) get localStatus;
  List<BastionChatMessage> get messages;
  DateTime? lastHeard(int node);

  /// This radio's reading of how busy the channel is (percent), if known.
  double? get channelUtilization;

  /// The link is up but nothing has come in from the radio for a while.
  /// SOS sends wait instead of going into a link that passes nothing.
  bool get linkSilent;
  String nodeName(int node);
  Future<int> sendText({required String text, required int destination, required int channel});
  void alert(BastionFieldAlert alert);
}

/// Trip contacts, check-ins with per-contact delivery, SOS with repeats,
/// check-in reminders and overdue alerts. Alerts are phone notifications;
/// only check-ins and SOS are transmitted.
class BastionTripController extends ChangeNotifier {
  BastionTripController({required TripRadio radio, DateTime Function()? clock, SharedPreferencesAsync? preferences})
      : _radio = radio,
        _clock = clock ?? DateTime.now,
        _preferences = preferences;

  static const _storeName = 'bastion.trip.v1';
  static const _keptCheckIns = 20;

  final TripRadio _radio;
  final DateTime Function() _clock;
  SharedPreferencesAsync? _preferences;
  Timer? _timer;

  TripPlan _plan = const TripPlan();
  List<CheckInRecord> _checkIns = const [];
  SosState _sos = SosState.idle;
  OkSweep? _sweep;
  final Set<int> _okRequestsDone = {};
  List<String> _quietSends = const [];
  String? _pendingAlert;
  bool _reminderShown = false;
  final Set<int> _overdueAlerted = {};
  String? _problem;

  SharedPreferencesAsync get _store => _preferences ??= SharedPreferencesAsync();

  TripPlan get plan => _plan;

  /// Check-ins, newest first.
  List<CheckInRecord> get checkIns => _checkIns;
  CheckInRecord? get lastCheckIn => _checkIns.isEmpty ? null : _checkIns.first;
  SosState get sos => _sos;

  /// Messages sent for a silent (duress) SOS or alert, as recipient and
  /// text. They are kept out of the chats so nothing on screen shows them.
  /// Marked by recipient and text rather than packet id, because a resend
  /// (for example after fetching a missing key) gets a new id. Every such
  /// text carries the time to the minute, so nothing else matches.
  static String _quietKey(int to, String text) => '$to|$text';
  static const _keptQuietSends = 200;

  /// Whether [m] was sent quietly and must stay out of the chats.
  bool isQuiet(BastionChatMessage m) =>
      m.direction == BastionMessageDirection.outgoing && _quietSends.contains(_quietKey(m.to, m.text));

  /// A duress message waiting for a radio. It is held here, not in the
  /// send queue, so no queued count shows it.
  @visibleForTesting
  String? get pendingAlert => _pendingAlert;

  /// The latest "Are you OK?" sent to the trip contacts, or null.
  OkSweep? get sweep => _sweep;

  /// The latest send or storage problem, for the user; null when fine.
  String? get problem => _problem;

  /// Trip contacts currently overdue.
  List<int> get overdue {
    final started = _plan.startedAt;
    if (!_plan.active || started == null || _plan.overdueMinutes == 0) return const [];
    return overdueMembers(
      members: _plan.members,
      lastHeard: _radio.lastHeard,
      tripStarted: started,
      now: _clock(),
      overdue: Duration(minutes: _plan.overdueMinutes),
    );
  }

  Future<void> load() async {
    try {
      final raw = await _store.getString(_storeName);
      if (raw != null) {
        final json = (jsonDecode(raw) as Map).cast<String, Object?>();
        _plan = TripPlan.fromJson((json['plan'] as Map).cast<String, Object?>());
        _checkIns = [
          for (final c in json['checkIns'] as List? ?? const [])
            CheckInRecord.fromJson((c as Map).cast<String, Object?>()),
        ];
        if (json['sos'] case final Map sos) {
          // An SOS the app was killed or restarted during carries on.
          _sos = SosState.fromJson(sos.cast<String, Object?>());
        }
        if (json['sweep'] case final Map sweep) {
          _sweep = OkSweep.fromJson(sweep.cast<String, Object?>());
        }
        _quietSends = [for (final p in json['quiet'] as List? ?? const []) p as String];
        _pendingAlert = json['pendingAlert'] as String?;
      }
    } catch (_) {
      _problem = 'Saved trip details could not be read; the trip starts empty.';
    }
    _updateTimer();
    notifyListeners();
  }

  /// Checks run only while a trip or an SOS needs them.
  void _updateTimer() {
    final needed = _plan.active || _sos.active || _pendingAlert != null;
    if (needed) {
      _timer ??= Timer.periodic(const Duration(seconds: 30), (_) => tick());
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> _save() async {
    try {
      await _store.setString(_storeName, jsonEncode({
        'plan': _plan.toJson(),
        'checkIns': [for (final c in _checkIns) c.toJson()],
        if (_sos.active) 'sos': _sos.toJson(),
        if (_sweep case final sweep?) 'sweep': sweep.toJson(),
        if (_quietSends.isNotEmpty) 'quiet': _quietSends,
        if (_pendingAlert != null) 'pendingAlert': _pendingAlert,
      }));
    } catch (error) {
      _problem = 'Trip details could not be saved ($error).';
    }
  }

  Future<void> updatePlan(TripPlan plan) async {
    if (plan.members.length > TripPlan.maxMembers) {
      throw ArgumentError('A trip has at most ${TripPlan.maxMembers} contacts.');
    }
    _plan = plan;
    _updateTimer();
    await _save();
    notifyListeners();
  }

  Future<void> startTrip() async {
    _overdueAlerted.clear();
    _reminderShown = false;
    await updatePlan(_plan.copyWith(active: true, startedAt: _clock().toUtc()));
  }

  Future<void> stopTrip() => updatePlan(_plan.copyWith(active: false, clearStartedAt: true));

  /// Why a check-in can't be sent now, or null when it can.
  String? get checkInBlocked {
    if (!_radio.isReady) return BastionText.l.svcConnectToCheckIn;
    if (_plan.members.isEmpty) return BastionText.l.svcChooseContacts;
    return null;
  }

  /// Why an SOS can't be sent now, or null when it can.
  String? get sosBlocked {
    if (!_radio.isReady) return BastionText.l.svcConnectToSos;
    if (_plan.members.isEmpty && _plan.sosChannel < 0) {
      return BastionText.l.svcChooseSosTargets;
    }
    return null;
  }

  /// Sends [label] as a direct message to every trip contact.
  Future<void> checkIn(String label) async {
    final blocked = checkInBlocked;
    if (blocked != null) throw StateError(blocked);
    final now = _clock().toUtc();
    final status = _radio.localStatus;
    final text = checkInText(label, now,
        latitude: status.latitude, longitude: status.longitude, battery: status.battery);
    final packets = await _sendToMembers(text, _plan.members);
    _checkIns = [CheckInRecord(label: label, at: now, text: text, packets: packets), ..._checkIns]
        .take(_keptCheckIns).toList();
    _reminderShown = false;
    await _save();
    notifyListeners();
  }

  /// Delivery of [record] per contact, from the radio's acknowledgments.
  Map<int, BastionDeliveryState> delivery(CheckInRecord record) {
    final byPacket = {for (final m in _radio.messages) m.packetId: m.deliveryState};
    return {
      for (final e in record.packets.entries) e.key: byPacket[e.value] ?? BastionDeliveryState.queued,
    };
  }

  /// Sends the latest check-in again to contacts it did not reach.
  Future<void> resendFailed() async {
    final record = lastCheckIn;
    if (record == null) return;
    final failed = [
      for (final e in delivery(record).entries)
        if (e.value == BastionDeliveryState.failed) e.key,
    ];
    if (failed.isEmpty) return;
    final packets = await _sendToMembers(record.text, failed);
    _checkIns = [record.withPackets(packets), ..._checkIns.skip(1)];
    await _save();
    notifyListeners();
  }

  Future<Map<int, int>> _sendToMembers(String text, List<int> members, {bool quiet = false}) async {
    final packets = <int, int>{};
    Object? lastError;
    // Marked before sending, so the message never flashes up in a chat. A
    // shown send of the same words (a visible SOS in the same minute as a
    // silent one) is shown.
    final keys = [for (final m in members) _quietKey(m, text)];
    if (quiet) {
      _hide(keys);
    } else if (_quietSends.isNotEmpty) {
      _quietSends = [for (final k in _quietSends) if (!keys.contains(k)) k];
    }
    for (final member in members) {
      try {
        packets[member] = await _radio.sendText(text: text, destination: member, channel: 0);
      } catch (error) {
        lastError = error;
      }
    }
    if (!quiet) {
      // A silent send leaves no trace, not even a problem banner.
      _problem = lastError == null ? null : 'Not every message could be queued ($lastError).';
    }
    return packets;
  }

  void _hide(Iterable<String> keys) {
    final all = [..._quietSends, ...keys];
    _quietSends = all.length > _keptQuietSends ? all.sublist(all.length - _keptQuietSends) : all;
  }

  /// Starts an SOS: sends now, then repeats until a trip contact replies or
  /// it is stopped, further apart over time (see [sosBaseGap]). It is saved,
  /// so it resumes after the app is closed or the phone restarts.
  ///
  /// A visible SOS started during a silent one takes it over and shows.
  Future<void> startSos() async {
    final blocked = sosBlocked;
    if (blocked != null) throw StateError(blocked);
    if (_sos.shown) return;
    final now = _clock().toUtc();
    _sos = SosState(active: true, startedAt: now);
    notifyListeners();
    // The first send is marked before the repeat timer starts, so the two
    // can never both send.
    await _sendSos(now);
    _updateTimer();
  }

  /// Starts an SOS that nothing on screen shows, for the duress PIN. It
  /// needs no radio right now: it goes out as soon as one is ready.
  /// Does nothing without trip contacts or an SOS channel.
  ///
  /// Every duress unlock is a new emergency: it replaces any SOS already
  /// open (acknowledged or not, silent or shown) with a fresh silent one
  /// that sends now and repeats until a contact answers this one.
  Future<void> startSilentSos() async {
    if (_plan.members.isEmpty && _plan.sosChannel < 0) return;
    final now = _clock().toUtc();
    _sos = SosState(active: true, startedAt: now, silent: true);
    notifyListeners();
    if (_radio.isReady && !_radio.linkSilent) {
      await _sendSos(now);
    } else {
      await _save();
    }
    _updateTimer();
  }

  /// Sends [text] once to the trip contacts and the SOS channel, kept out
  /// of the chats. For the duress PIN's own alert message. Without a ready
  /// radio it waits here, saved, and goes out once one is ready.
  Future<void> sendQuietAlert(String text) async {
    if ((_plan.members.isEmpty && _plan.sosChannel < 0) || text.trim().isEmpty) return;
    final status = _radio.localStatus;
    String message;
    try {
      // Stamped, so each alert is its own message and can be told apart.
      message = _withExtras('${text.trim()} | ${_stamp(_clock())} UTC',
          latitude: status.latitude, longitude: status.longitude, battery: status.battery);
    } on ArgumentError {
      message = text.trim();
    }
    _pendingAlert = message;
    if (_radio.isReady && !_radio.linkSilent) {
      await _sendPendingAlert();
    } else {
      await _save();
      _updateTimer();
    }
  }

  Future<void> _sendPendingAlert() async {
    final message = _pendingAlert;
    if (message == null) return;
    _pendingAlert = null;
    await _sendToMembers(message, _plan.members, quiet: true);
    if (_plan.sosChannel >= 0) await _broadcast(message, _plan.sosChannel, quiet: true);
    await _save();
    _updateTimer();
  }

  /// Stops the SOS. With [allClear] the recipients are told you are safe.
  Future<void> stopSos({bool allClear = false}) async {
    if (!_sos.active) return;
    final quiet = _sos.silent;
    _sos = SosState.idle;
    _updateTimer();
    await _save();
    notifyListeners();
    if (allClear && _radio.isReady) {
      final text = sosAllClearText(_clock().toUtc());
      await _sendToMembers(text, _plan.members, quiet: quiet);
      if (_plan.sosChannel >= 0) await _broadcast(text, _plan.sosChannel, quiet: quiet);
      if (quiet) await _save();
      notifyListeners();
    }
  }

  Future<void> _sendSos(DateTime now) async {
    final status = _radio.localStatus;
    final text = sosText(now, latitude: status.latitude, longitude: status.longitude, battery: status.battery);
    _sos = _sos.sent(now);
    final quiet = _sos.silent;
    await _sendToMembers(text, _plan.members, quiet: quiet);
    if (_plan.sosChannel >= 0) await _broadcast(text, _plan.sosChannel, quiet: quiet);
    await _save();
    notifyListeners();
  }

  Future<void> _broadcast(String text, int channel, {bool quiet = false}) async {
    final key = _quietKey(0xffffffff, text);
    if (quiet) {
      _hide([key]);
    } else {
      _quietSends = [for (final k in _quietSends) if (k != key) k];
    }
    try {
      await _radio.sendText(text: text, destination: 0xffffffff, channel: channel);
    } catch (error) {
      if (!quiet) _problem = 'SOS could not be queued on channel $channel ($error).';
    }
  }

  /// Why an "Are you OK?" can't be sent now, or null when it can.
  String? get sweepBlocked => checkInBlocked;

  /// Asks every trip contact "Are you OK?". Answers are their check-ins or
  /// any direct message back; see [sweepAnswers].
  Future<void> startSweep() async {
    final blocked = sweepBlocked;
    if (blocked != null) throw StateError(blocked);
    final now = _clock().toUtc();
    await _sendToMembers(okRequestText(now), _plan.members);
    _sweep = OkSweep(at: now, members: List.of(_plan.members));
    await _save();
    notifyListeners();
  }

  /// Clears the "Are you OK?" results.
  Future<void> clearSweep() async {
    _sweep = null;
    await _save();
    notifyListeners();
  }

  /// Each asked contact's answer: the check-in status they sent, their own
  /// words for any other reply, or null while they haven't answered.
  Map<int, String?> get sweepAnswers {
    final sweep = _sweep;
    if (sweep == null) return const {};
    final me = _radio.localNodeNum;
    final answers = <int, String?>{for (final m in sweep.members) m: null};
    for (final m in _radio.messages) {
      if (m.direction != BastionMessageDirection.incoming || m.to != me) continue;
      if (!answers.containsKey(m.from) || m.timestamp.isBefore(sweep.at)) continue;
      if (isOkRequest(m.text)) continue;
      // The latest answer wins: "I'm OK" then "Need help" means help.
      answers[m.from] = checkInLabelOf(m.text) ?? m.text;
    }
    return answers;
  }

  /// The newest "Are you OK?" sent to this radio that hasn't been answered
  /// or dismissed, or null.
  OkRequest? get okRequest {
    final me = _radio.localNodeNum;
    if (me == null) return null;
    final oldest = _clock().toUtc().subtract(okRequestShownFor);
    // Nodes this radio wrote to after their request: already answered.
    final answered = <int>{};
    for (final m in _radio.messages.reversed) {
      if (m.timestamp.isBefore(oldest)) return null;
      if (m.direction == BastionMessageDirection.outgoing) {
        answered.add(m.to);
      } else if (m.to == me && isOkRequest(m.text)) {
        if (_okRequestsDone.contains(m.packetId) || answered.contains(m.from)) return null;
        return (from: m.from, packetId: m.packetId, at: m.timestamp);
      }
    }
    return null;
  }

  /// Answers the open "Are you OK?" with a check-in to whoever asked.
  Future<void> answerOkRequest(String label) async {
    final request = okRequest;
    if (request == null) return;
    if (!_radio.isReady) throw StateError(BastionText.l.svcConnectToCheckIn);
    final now = _clock().toUtc();
    final status = _radio.localStatus;
    final text = checkInText(label, now,
        latitude: status.latitude, longitude: status.longitude, battery: status.battery);
    await _sendToMembers(text, [request.from]);
    _okRequestsDone.add(request.packetId);
    notifyListeners();
  }

  /// Hides the open "Are you OK?" without answering.
  void dismissOkRequest() {
    final request = okRequest;
    if (request == null) return;
    _okRequestsDone.add(request.packetId);
    notifyListeners();
  }

  /// Runs SOS repeats and acknowledgment, check-in reminders and overdue
  /// alerts. Called every 30 seconds while the app runs.
  @visibleForTesting
  Future<void> tick() async {
    final now = _clock().toUtc();
    if (_sos.active) {
      final scale = sosIntervalScale(_radio.channelUtilization);
      if (scale != _sos.intervalScale) {
        _sos = _sos.withIntervalScale(scale);
        notifyListeners();
      }
      final by = _sosReply();
      if (by != null && _sos.acknowledgedBy == null) {
        _sos = _sos.acknowledged(by);
        // A silent SOS stays silent: the reply itself is the only sign.
        if (!_sos.silent) {
          _radio.alert(BastionFieldAlert(BastionAlertKind.sosAcknowledged, 0,
              'SOS acknowledged', '$by replied to your SOS.'));
        }
        await _save();
        notifyListeners();
      } else if (_sos.dueAt(now) && _radio.isReady && !_radio.linkSilent) {
        // On a silent link the send waits (and isn't counted) until the
        // link works again; the app reconnects it meanwhile.
        await _sendSos(now);
      }
    }
    if (_pendingAlert != null && _radio.isReady && !_radio.linkSilent) await _sendPendingAlert();
    if (!_plan.active) return;
    if (_plan.reminderMinutes > 0 && !_reminderShown) {
      final since = lastCheckIn?.at ?? _plan.startedAt;
      if (since != null && now.difference(since) >= Duration(minutes: _plan.reminderMinutes)) {
        _reminderShown = true;
        _radio.alert(const BastionFieldAlert(BastionAlertKind.checkInDue, 0,
            'Time to check in', 'Open NOTORYX Connect and send a check-in to your trip contacts.'));
      }
    }
    final late = overdue.toSet();
    _overdueAlerted.removeWhere((m) => !late.contains(m));
    for (final member in late.difference(_overdueAlerted)) {
      _overdueAlerted.add(member);
      _radio.alert(BastionFieldAlert(BastionAlertKind.contactOverdue, member,
          '${_radio.nodeName(member)} is overdue',
          'Not heard for over ${_plan.overdueMinutes} minutes during ${_plan.name}.'));
    }
  }

  /// The trip contact who answered the SOS: a direct message after it
  /// started that is not one of their own automatic messages (a check-in,
  /// their own SOS, an "Are you OK?").
  String? _sosReply() {
    final started = _sos.startedAt;
    final me = _radio.localNodeNum;
    if (started == null || me == null) return null;
    for (final m in _radio.messages.reversed) {
      if (m.direction == BastionMessageDirection.incoming &&
          m.to == me &&
          _plan.members.contains(m.from) &&
          !m.timestamp.isBefore(started) &&
          !isOkRequest(m.text) &&
          checkInLabelOf(m.text) == null &&
          !m.text.startsWith(_sosTag)) {
        return _radio.nodeName(m.from);
      }
    }
    return null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
