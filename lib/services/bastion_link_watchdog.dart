/// Notices a radio link that is up but has gone quiet.
///
/// Transports send heartbeats out, but a radio that has hung, or a link that
/// stopped passing data without dropping, still looks connected. This counts
/// the time since anything at all came in from the radio. After [probeAfter]
/// the app asks the radio something it always answers; if nothing arrives by
/// [silentAfter], the link is reported as connected but silent.
class BastionLinkWatchdog {
  BastionLinkWatchdog({
    this.probeAfter = const Duration(minutes: 4),
    this.silentAfter = const Duration(minutes: 6),
  }) : assert(silentAfter > probeAfter);

  /// Quiet time before the radio is asked for an answer.
  final Duration probeAfter;

  /// Quiet time after which the link counts as silent.
  final Duration silentAfter;

  /// How often to ask again while the link stays quiet.
  static const probeEvery = Duration(minutes: 2);

  /// How often the app checks.
  static const checkEvery = Duration(seconds: 30);

  DateTime? _lastHeard;
  DateTime? _lastProbe;
  bool _watching = false;

  bool get watching => _watching;
  DateTime? get lastHeard => _lastHeard;

  /// The link came up at [at]; the quiet time starts now.
  void start(DateTime at) {
    _watching = true;
    _lastHeard = at;
    _lastProbe = null;
  }

  /// The link went down or was closed: nothing to watch.
  void stop() {
    _watching = false;
    _lastHeard = null;
    _lastProbe = null;
  }

  /// Something came in from the radio at [at].
  void heard(DateTime at) {
    if (!_watching) return;
    _lastHeard = at;
    _lastProbe = null;
  }

  /// How long nothing has come in, or null when not watching.
  Duration? quietFor(DateTime now) {
    final last = _lastHeard;
    if (!_watching || last == null) return null;
    final quiet = now.difference(last);
    return quiet.isNegative ? Duration.zero : quiet;
  }

  /// Whether the link is up but silent at [now].
  bool silentAt(DateTime now) {
    final quiet = quietFor(now);
    return quiet != null && quiet >= silentAfter;
  }

  /// Whether to ask the radio for an answer at [now]. Records the probe, so
  /// it returns true at most once per [probeEvery].
  bool takeProbe(DateTime now) {
    final quiet = quietFor(now);
    if (quiet == null || quiet < probeAfter) return false;
    final last = _lastProbe;
    if (last != null && now.difference(last) < probeEvery) return false;
    _lastProbe = now;
    return true;
  }
}
