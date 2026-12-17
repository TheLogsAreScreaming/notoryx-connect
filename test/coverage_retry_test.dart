import 'dart:async';
import 'dart:io';

import 'package:bastion/generated/meshtastic/mesh.pb.dart' as pb;
import 'package:bastion/services/bastion_coverage_share.dart';
import 'package:bastion/services/bastion_coverage_upload.dart';
import 'package:bastion/services/bastion_drive_log.dart';
import 'package:bastion/services/bastion_phone_position.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

final now = DateTime.utc(2026, 11, 22, 15);
final start = DateTime.utc(2026, 11, 22, 10, 16);

String cellOf(double lat, double lon) => 'c${((lon + 80.8) / 0.02).round()}';

/// A timer that only runs when the test says so.
class _FakeTimer implements Timer {
  _FakeTimer(this.delay, this.run);
  final Duration delay;
  final void Function() run;
  bool cancelled = false;
  @override
  void cancel() => cancelled = true;
  @override
  bool get isActive => !cancelled;
  @override
  int get tick => 0;
}

void main() {
  late BastionDriveLog log;
  late List<SignedCoverageRequest> sent;
  late List<_FakeTimer> timers;
  Object? failure;
  int status = 200;

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    log = BastionDriveLog();
    await log.load(useDatabase: false);
    sent = [];
    timers = [];
    failure = null;
    status = 200;
  });

  _FakeTimer? live() => timers.where((t) => !t.cancelled).lastOrNull;

  Future<BastionCoverageUpload> uploader({bool auto = true}) async {
    final u = BastionCoverageUpload(
      log: log,
      vault: MemoryCoverageKeyVault(),
      cellOf: cellOf,
      clock: () => now,
      timer: (delay, run) {
        final t = _FakeTimer(delay, run);
        timers.add(t);
        return t;
      },
      transport: (url, request) async {
        if (failure != null) throw failure!;
        sent.add(request);
        return (
          status: status,
          body: '{"stored":${request.cells},"rejected":{}}',
        );
      },
    );
    await u.load();
    await u.setEnabled(true);
    await u.setAutoUpload(auto);
    u.watchDrives(lifecycle: false);
    return u;
  }

  Future<DriveTrip> saved({int cells = 7}) => log.importTrip(
    name: 'Saved drive',
    started: start,
    points: const [],
    samples: [
      for (var c = 0; c < cells; c++)
        DriveSample(
          trip: 1,
          time: start.add(Duration(minutes: c)),
          latitude: 35.2,
          longitude: -80.8 + c * 0.02,
          from: 0xa1b2c3d4,
          hops: HopClass.direct,
          snr: 5,
          rssi: -92,
        ),
    ],
  );

  test('a drive the map could not take waits and goes by itself', () async {
    final u = await uploader();
    final trip = await saved();
    failure = const SocketException('offline');
    final first = await u.uploadTrip(trip.id);
    expect(first.problem, CoverageUploadProblem.offline);
    expect(u.waitingToRetry, [trip.id]);
    expect(live()!.delay, BastionCoverageUpload.retryDelays.first);
    expect(u.retryAt, now.add(BastionCoverageUpload.retryDelays.first));

    // Still offline: the wait grows.
    live()!.run();
    await pumpEventQueue();
    expect(u.waitingToRetry, [trip.id]);
    expect(live()!.delay, BastionCoverageUpload.retryDelays[1]);

    // Back online.
    failure = null;
    live()!.run();
    await pumpEventQueue();
    expect(u.waitingToRetry, isEmpty);
    expect(u.uploadOf(trip.id), isNotNull);
    expect(u.retryAt, isNull);
    expect(live(), isNull);
    u.dispose();
  });

  test('the wait stops growing at the longest step', () async {
    final u = await uploader();
    await saved();
    failure = const SocketException('offline');
    await u.uploadTrip(log.trips.single.id);
    for (var i = 0; i < 8; i++) {
      live()!.run();
      await pumpEventQueue();
    }
    expect(live()!.delay, BastionCoverageUpload.retryDelays.last);
    u.dispose();
  });

  test('a drive the map refuses is not tried again', () async {
    final u = await uploader();
    final trip = await saved();
    failure = const SocketException('offline');
    await u.uploadTrip(trip.id);
    failure = null;
    status = 400;
    await u.retryNow();
    expect(u.waitingToRetry, isEmpty);
    expect(u.uploadOf(trip.id), isNull);
    u.dispose();
  });

  test('the waiting list survives a restart', () async {
    final u = await uploader();
    final trip = await saved();
    failure = const SocketException('offline');
    await u.uploadTrip(trip.id);
    u.dispose();

    final again = await uploader();
    expect(again.waitingToRetry, [trip.id]);
    expect(live(), isNotNull);
    failure = null;
    await again.retryNow();
    expect(again.waitingToRetry, isEmpty);
    again.dispose();
  });

  test('turning sharing off stops the tries; nothing is sent', () async {
    final u = await uploader();
    final trip = await saved();
    failure = const SocketException('offline');
    await u.uploadTrip(trip.id);
    await u.setEnabled(false);
    expect(live(), isNull);
    failure = null;
    await u.retryNow();
    expect(sent, isEmpty);
    expect(u.waitingToRetry, [trip.id]);
    u.dispose();
  });

  test('a drive that ends offline with auto upload on waits too', () async {
    final u = await uploader();
    failure = const SocketException('offline');
    final trip = await log.start(0x1234abcd, now: start);
    for (var c = 0; c < 7; c++) {
      final at = start.add(Duration(minutes: c));
      await log.observe(
        pb.MeshPacket(
          from: 0xa1b2c3d4,
          id: c + 1,
          rxTime: at.millisecondsSinceEpoch ~/ 1000,
          rxSnr: 5,
          rxRssi: -92,
          hopStart: 3,
          hopLimit: 3,
        ),
        PhoneFix(
          latitude: 35.2,
          longitude: -80.8 + c * 0.02,
          time: at,
          accuracyMeters: 8,
        ),
        at,
      );
    }
    await log.stop(now: start.add(const Duration(minutes: 7)));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(u.lastAuto?.result.problem, CoverageUploadProblem.offline);
    expect(u.waitingToRetry, [trip.id]);
    failure = null;
    live()!.run();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(u.waitingToRetry, isEmpty);
    expect(u.lastAuto?.result.problem, isNull);
    u.dispose();
  });

  test('erasing clears the waiting list', () async {
    final u = await uploader();
    final trip = await saved();
    failure = const SocketException('offline');
    await u.uploadTrip(trip.id);
    failure = null;
    expect(await u.eraseUploads(), isNotNull);
    expect(u.waitingToRetry, isEmpty);
    expect(live(), isNull);
    u.dispose();
  });
}
