import 'dart:async';
import 'dart:typed_data';

import 'meshtastic_connection_controller.dart';
import 'meshtastic_phoneapi_codec.dart';
import 'meshtastic_radio_session.dart';
import 'meshtastic_radio_transport.dart';

/// Two-stage want_config handshake with a progress watchdog.
///
/// Each stage fails only after [timeout] passes with *nothing* arriving from
/// the radio, so a large NodeDB dump that keeps streaming is never cut off
/// midway. [overallCap] bounds the whole handshake so a radio that streams
/// forever without completing still fails eventually.
///
/// While the radio has not yet answered with `my_info`, the stage-1
/// `want_config` is re-sent every [resendInterval]: a radio that is still
/// rebooting misses the first request. Re-sends stop once any part of the
/// config dump arrives, and a tick is skipped when anything arrived during
/// it, so a slow link that is already answering isn't asked to start over. The progress watchdog follows
/// Meshtastic-Android #6848 and the resend follows meshtastic/python #1018
/// (both GPL-3.0; see THIRD_PARTY_NOTICES.md).
class MeshtasticHandshake {
  MeshtasticHandshake({
    required this.session,
    required this.connection,
    this.timeout = const Duration(seconds: 20),
    this.overallCap = const Duration(minutes: 3),
    this.resendInterval = const Duration(seconds: 3),
    this.maxResends = 5,
    this.settleDelay = const Duration(milliseconds: 100),
  });

  static const configNonce = 69420;
  static const nodeDbNonce = 69421;

  final MeshtasticRadioSession session;
  final MeshtasticConnectionController connection;

  /// Longest silence allowed inside a stage before it fails.
  final Duration timeout;

  /// Upper bound on the whole handshake, however much data keeps arriving.
  final Duration overallCap;

  /// How often stage 1 re-sends `want_config` until `my_info` arrives.
  final Duration resendInterval;

  /// Most re-sends before waiting out the stall timeout.
  final int maxResends;
  final Duration settleDelay;

  StreamSubscription<Uint8List>? _subscription;
  Completer<void>? _stage1;
  Completer<void>? _stage2;
  Timer? _stallTimer;
  Timer? _capTimer;
  Timer? _resendTimer;
  int _heartbeatNonce = 2;
  bool _dumpStarted = false;
  bool _arrivedSinceTick = false;
  int _resends = 0;
  String stage = 'idle';

  /// Items received during the current handshake; useful for diagnostics.
  int receivedItems = 0;

  /// Number of times stage 1 re-sent `want_config`.
  int get resends => _resends;

  Future<void> synchronize() async {
    connection.beginSync();
    stage = 'initial configuration';
    _stage1 = Completer<void>();
    _stage2 = Completer<void>();
    // Either stage can fail while the other is not yet awaited; mark both
    // as handled so the failure surfaces only through `synchronize`.
    _stage1!.future.ignore();
    _stage2!.future.ignore();
    _dumpStarted = false;
    _arrivedSinceTick = false;
    _resends = 0;
    receivedItems = 0;

    await _subscription?.cancel();
    _subscription = session.incomingEnvelopes.listen(
      _handleEnvelope,
      onError: (Object error) {
        connection.fail(error);
        _completeError(error);
      },
    );

    _capTimer?.cancel();
    _capTimer = Timer(overallCap, () {
      _completeError(TimeoutException(
        'Handshake did not finish within ${overallCap.inSeconds} s during '
        '$stage ($receivedItems items received)',
        overallCap,
      ));
    });

    try {
      await session.send(MeshtasticPhoneApiCodec.wantConfig(configNonce));
      _armStall(configNonce);
      _armResend();
      await _stage1!.future;
      _resendTimer?.cancel();
      stage = 'node database synchronization';

      await Future<void>.delayed(settleDelay);
      await session.send(
        MeshtasticPhoneApiCodec.heartbeat(_heartbeatNonce++),
      );
      await Future<void>.delayed(settleDelay);

      await session.send(MeshtasticPhoneApiCodec.wantConfig(nodeDbNonce));
      _armStall(nodeDbNonce);
      await _stage2!.future;
      stage = 'ready';
      _cancelTimers();
      connection.markReady();
      // Firmware before 2.8.1 doesn't nudge FromNum after config_complete
      // (fw #11818), so packets that arrived during the dump could sit in
      // the BLE mailbox until other traffic woke the app. Read once more.
      final transport = session.transport;
      if (transport is MeshtasticDrainableTransport) {
        (transport as MeshtasticDrainableTransport).drainNow();
      }
    } catch (error) {
      _cancelTimers();
      connection.fail(error);
      rethrow;
    }
  }

  void _armStall(int nonce) {
    _stallTimer?.cancel();
    _stallTimer = Timer(timeout, () {
      _completeError(TimeoutException(
        'No configComplete($nonce) during $stage: nothing arrived for '
        '${timeout.inSeconds} s ($receivedItems items received)',
        timeout,
      ));
    });
  }

  void _armResend() {
    _resendTimer?.cancel();
    _resendTimer = Timer.periodic(resendInterval, (timer) {
      if (_dumpStarted ||
          (_stage1?.isCompleted ?? true) ||
          _resends >= maxResends) {
        timer.cancel();
        return;
      }
      if (_arrivedSinceTick) {
        // The radio is talking; give it another interval before asking again.
        _arrivedSinceTick = false;
        return;
      }
      _resends++;
      unawaited(
        session
            .send(MeshtasticPhoneApiCodec.wantConfig(configNonce))
            .catchError((Object _) {}),
      );
    });
  }

  void _handleEnvelope(Uint8List bytes) {
    receivedItems++;
    final FromRadioEnvelope envelope;
    try {
      envelope = MeshtasticPhoneApiCodec.decodeFromRadio(bytes);
    } on FormatException {
      return;
    }

    if (envelope.rebooted) {
      // A radio that is still starting up can announce its reboot before it
      // has answered anything. Ask again instead of failing the handshake.
      if (!_dumpStarted && !(_stage1?.isCompleted ?? true)) {
        _armStall(configNonce);
        unawaited(
          session
              .send(MeshtasticPhoneApiCodec.wantConfig(configNonce))
              .catchError((Object _) {}),
        );
        return;
      }
      final error = StateError('Meshtastic radio rebooted during handshake.');
      connection.fail(error);
      _completeError(error);
      return;
    }

    _arrivedSinceTick = true;
    if (_isConfigDump(envelope.kind)) {
      // my_info comes first in the dump; if it was lost, anything else from
      // the dump still shows the request was heard.
      _dumpStarted = true;
      _resendTimer?.cancel();
    }

    // Any arrival is progress: extend the current stage's stall deadline.
    if (!(_stage1?.isCompleted ?? true)) {
      _armStall(configNonce);
    } else if (!(_stage2?.isCompleted ?? true) && _stallTimer != null) {
      _armStall(nodeDbNonce);
    }

    final completeId = envelope.configCompleteId;
    if (completeId == configNonce && !(_stage1?.isCompleted ?? true)) {
      _stallTimer?.cancel();
      _stallTimer = null;
      _stage1!.complete();
    } else if (completeId == nodeDbNonce &&
        !(_stage2?.isCompleted ?? true)) {
      _stallTimer?.cancel();
      _stallTimer = null;
      _stage2!.complete();
    }
  }

  /// Whether [kind] is part of the answer to want_config, rather than
  /// traffic the radio sends anyway (mesh packets, logs, queue status).
  static bool _isConfigDump(FromRadioPayloadKind kind) => switch (kind) {
        FromRadioPayloadKind.myInfo ||
        FromRadioPayloadKind.nodeInfo ||
        FromRadioPayloadKind.config ||
        FromRadioPayloadKind.moduleConfig ||
        FromRadioPayloadKind.channel ||
        FromRadioPayloadKind.metadata ||
        FromRadioPayloadKind.fileInfo ||
        FromRadioPayloadKind.deviceUi ||
        FromRadioPayloadKind.configCompleteId =>
          true,
        _ => false,
      };

  void _completeError(Object error) {
    _cancelTimers();
    if (!(_stage1?.isCompleted ?? true)) _stage1!.completeError(error);
    if (!(_stage2?.isCompleted ?? true)) _stage2!.completeError(error);
  }

  void _cancelTimers() {
    _stallTimer?.cancel();
    _stallTimer = null;
    _capTimer?.cancel();
    _capTimer = null;
    _resendTimer?.cancel();
    _resendTimer = null;
  }

  Future<void> dispose() async {
    _cancelTimers();
    await _subscription?.cancel();
    _subscription = null;
  }
}
