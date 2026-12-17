import 'dart:io';

import 'package:bastion/generated/meshtastic/mesh.pb.dart' as pb;
import 'package:bastion/generated/meshtastic/mesh.pbenum.dart'
    show Routing_Error;
import 'package:bastion/generated/meshtastic/portnums.pbenum.dart';
import 'package:bastion/services/bastion_drive_check.dart';
import 'package:bastion/services/bastion_drive_log.dart';
import 'package:bastion/services/bastion_drive_tx_test.dart';
import 'package:bastion/services/bastion_phone_position.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final t0 = DateTime.utc(2026, 12, 17, 15);

/// About 111 m north per 0.001 degree.
PhoneFix fix(double lat, {DateTime? at, double accuracy = 8}) => PhoneFix(
  latitude: lat,
  longitude: -80.8,
  time: at ?? t0,
  accuracyMeters: accuracy,
);

pb.MeshPacket report(int requestId, {Routing_Error? error}) => pb.MeshPacket(
  from: 42,
  decoded: pb.Data(
    portnum: PortNum.ROUTING_APP,
    requestId: requestId,
    payload: pb.Routing(
      errorReason: error ?? Routing_Error.NONE,
    ).writeToBuffer(),
  ),
);

void main() {
  setUp(
    () => SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty(),
  );

  Future<(BastionDriveLog, BastionDriveTxTest, List<pb.MeshPacket>)> ready({
    bool enable = true,
  }) async {
    final log = BastionDriveLog();
    await log.load(useDatabase: false);
    await log.start(42, now: t0);
    final sent = <pb.MeshPacket>[];
    final tx = BastionDriveTxTest(log: log)
      ..send = (frame) async => sent.add(pb.ToRadio.fromBuffer(frame).packet);
    if (enable) tx.setEnabled(true);
    return (log, tx, sent);
  }

  /// Lets the test record (it is saved without being awaited).
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  group('transmit test', () {
    test('sends a broadcast only the nearest nodes pass on, asking for an '
        'acknowledgement', () async {
      final (_, tx, sent) = await ready();
      tx.setChannel(2);
      expect(await tx.onFix(fix(35.0), now: t0), isTrue);
      final p = sent.single;
      expect(p.to, 0xffffffff);
      expect(p.hopLimit, 1);
      expect(p.wantAck, isTrue);
      expect(p.channel, 2);
      expect(p.decoded.portnum, PortNum.PRIVATE_APP);
      expect(p.decoded.payload, BastionDriveTxTest.payload);
      expect(tx.waiting, isTrue);
    });

    test(
      'sends nothing while off, with no drive, or with a rough fix',
      () async {
        final (log, tx, sent) = await ready(enable: false);
        expect(await tx.onFix(fix(35.0), now: t0), isFalse);
        tx.setEnabled(true);
        expect(await tx.onFix(fix(35.0, accuracy: 80), now: t0), isFalse);
        expect(tx.pause, TxTestPause.roughFix);
        await log.stop(now: t0);
        expect(await tx.onFix(fix(35.0), now: t0), isFalse);
        expect(tx.pause, TxTestPause.noDrive);
        expect(sent, isEmpty);
      },
    );

    test('pauses while the channel is busy', () async {
      final (_, tx, sent) = await ready();
      expect(
        await tx.onFix(fix(35.0), now: t0, channelUtilization: 40),
        isFalse,
      );
      expect(tx.pause, TxTestPause.busyChannel);
      expect(sent, isEmpty);
    });

    test('a nearby node passing it on records it as heard', () async {
      final (log, tx, sent) = await ready();
      await tx.onFix(fix(35.0), now: t0);
      tx.onPacket(report(sent.single.id));
      await settle();
      expect(tx.waiting, isFalse);
      final t = log.tests.single;
      expect(
        (t.kind, t.outcome),
        (DriveTestKind.transmit, DriveTestOutcome.heard),
      );
      expect(t.latitude, 35.0);
      expect(tx.results, hasLength(1));
    });

    test('the radio giving up records it as not heard', () async {
      final (log, tx, sent) = await ready();
      await tx.onFix(fix(35.0), now: t0);
      tx.onPacket(report(sent.single.id + 1));
      expect(tx.waiting, isTrue, reason: 'another packet is ignored');
      tx.onPacket(report(sent.single.id, error: Routing_Error.MAX_RETRANSMIT));
      await settle();
      expect(log.tests.single.outcome, DriveTestOutcome.notHeard);
    });

    test('no report at all counts as not heard after the wait', () {
      fakeAsync((async) {
        late BastionDriveLog log;
        late BastionDriveTxTest tx;
        ready().then((r) => (log, tx, _) = r);
        async.flushMicrotasks();
        tx.onFix(fix(35.0), now: t0);
        async.flushMicrotasks();
        expect(tx.waiting, isTrue);
        async.elapse(const Duration(seconds: 91));
        expect(tx.waiting, isFalse);
        expect(log.tests.single.outcome, DriveTestOutcome.notHeard);
      });
    });

    test('waits a minute and 25 m between tests', () async {
      final (_, tx, sent) = await ready();
      await tx.onFix(fix(35.0), now: t0);
      tx.onPacket(report(sent.last.id));
      await settle();
      final later = t0.add(const Duration(seconds: 30));
      expect(await tx.onFix(fix(35.002), now: later), isFalse);
      final minute = t0.add(const Duration(seconds: 61));
      expect(
        await tx.onFix(fix(35.0001), now: minute),
        isFalse,
        reason: 'only about 11 m moved',
      );
      expect(await tx.onFix(fix(35.002), now: minute), isTrue);
    });

    test('new ground skips squares heard this week; retest does not', () async {
      final (_, tx, sent) = await ready();
      await tx.onFix(fix(35.0), now: t0);
      tx.onPacket(report(sent.last.id));
      await settle();
      // Back in the same 100 m square, a few minutes on, 30 m away.
      final back = t0.add(const Duration(minutes: 5));
      expect(await tx.onFix(fix(35.00027), now: back), isFalse);
      tx.setMode(TxTestMode.retest);
      expect(await tx.onFix(fix(35.00027), now: back), isTrue);
    });

    test('at most three tests per 100 m square on one drive', () async {
      final (log, tx, sent) = await ready();
      tx.setMode(TxTestMode.retest);
      var at = t0;
      // Bounce between two spots about 33 m apart in one square.
      for (var i = 0; i < 5; i++) {
        at = at.add(const Duration(minutes: 2));
        await tx.onFix(fix(i.isEven ? 35.0001 : 35.0004), now: at);
        if (tx.waiting) {
          tx.onPacket(
            report(sent.last.id, error: Routing_Error.MAX_RETRANSMIT),
          );
          await settle();
        }
      }
      expect(log.tests, hasLength(BastionDriveTxTest.perSquare));
    });

    test('reset turns it off and forgets the wait', () async {
      final (_, tx, _) = await ready();
      await tx.onFix(fix(35.0), now: t0);
      tx.reset();
      expect((tx.enabled, tx.waiting), (false, false));
    });
  });

  group('saved tests', () {
    test('a two-way check during a drive is kept with the drive', () async {
      final log = BastionDriveLog();
      await log.load(useDatabase: false);
      await log.start(42, now: t0);
      final sent = <pb.MeshPacket>[];
      final check = BastionDriveCheck(log: log)
        ..send = (frame) async => sent.add(pb.ToRadio.fromBuffer(frame).packet);
      final done = check.checkHere(0x77, fix(35.0), now: t0);
      check.onPacket(
        pb.MeshPacket(
          from: 0x77,
          hopStart: 3,
          hopLimit: 3,
          rxSnr: 2,
          decoded: pb.Data(
            portnum: PortNum.ROUTING_APP,
            requestId: sent.single.id,
            payload: pb.Routing().writeToBuffer(),
          ),
        ),
      );
      await done;
      await settle();
      final t = log.tests.single;
      expect(
        (t.kind, t.outcome, t.node, t.snr),
        (DriveTestKind.check, DriveTestOutcome.heard, 0x77, 2.0),
      );
    });

    test('a check with no drive saves nothing', () async {
      final log = BastionDriveLog();
      await log.load(useDatabase: false);
      final sent = <pb.MeshPacket>[];
      final check = BastionDriveCheck(log: log)
        ..send = (frame) async => sent.add(pb.ToRadio.fromBuffer(frame).packet);
      final done = check.checkHere(0x77, fix(35.0), now: t0);
      check.onPacket(
        pb.MeshPacket(
          from: 42,
          decoded: pb.Data(
            portnum: PortNum.ROUTING_APP,
            requestId: sent.single.id,
            payload: pb.Routing(
              errorReason: Routing_Error.MAX_RETRANSMIT,
            ).writeToBuffer(),
          ),
        ),
      );
      expect((await done).outcome, DriveCheckOutcome.noAnswer);
      expect(log.tests, isEmpty);
    });

    test('tests are deleted with their drive', () async {
      final log = BastionDriveLog();
      await log.load(useDatabase: false);
      final trip = await log.start(42, now: t0);
      await log.recordTest(
        time: t0,
        latitude: 35,
        longitude: -80.8,
        kind: DriveTestKind.transmit,
        outcome: DriveTestOutcome.heard,
      );
      await log.stop(now: t0.add(const Duration(minutes: 1)));
      await log.deleteTrip(trip.id);
      expect(log.tests, isEmpty);
    });

    group('database', () {
      late Directory dir;
      setUpAll(sqfliteFfiInit);
      setUp(() async => dir = await Directory.systemTemp.createTemp('tests'));
      tearDown(() => dir.delete(recursive: true));

      test('tests survive a restart', () async {
        final path = '${dir.path}/drives.db';
        final log = BastionDriveLog();
        await log.load(factory: databaseFactoryFfi, path: path);
        await log.start(42, now: t0);
        await log.recordTest(
          time: t0,
          latitude: 35,
          longitude: -80.8,
          kind: DriveTestKind.check,
          outcome: DriveTestOutcome.relayed,
          node: 9,
          snr: -4.5,
        );
        await log.stop(now: t0.add(const Duration(minutes: 1)));

        final reopened = BastionDriveLog();
        await reopened.load(factory: databaseFactoryFfi, path: path);
        final t = reopened.tests.single;
        expect(
          (t.kind, t.outcome, t.node, t.snr),
          (DriveTestKind.check, DriveTestOutcome.relayed, 9, -4.5),
        );
      });

      test('a database from before tests were kept gains the table', () async {
        final path = '${dir.path}/old.db';
        final old = await databaseFactoryFfi.openDatabase(
          path,
          options: OpenDatabaseOptions(
            version: 3,
            onCreate: (db, _) async {
              await db.execute(
                'CREATE TABLE trips (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, '
                'started TEXT NOT NULL, ended TEXT, radio INTEGER, '
                'region TEXT, preset TEXT, slot INTEGER, channel TEXT)',
              );
              await db.execute(
                'CREATE TABLE samples (id INTEGER PRIMARY KEY AUTOINCREMENT, '
                'trip INTEGER NOT NULL, ts TEXT NOT NULL, lat REAL NOT NULL, lon REAL NOT NULL, '
                'accuracy REAL, from_node INTEGER NOT NULL, packet INTEGER, port INTEGER, '
                'channel INTEGER, snr REAL, rssi INTEGER, hop_start INTEGER, hop_limit INTEGER, '
                'class TEXT NOT NULL, relay INTEGER)',
              );
              await db.execute(
                'CREATE TABLE points (id INTEGER PRIMARY KEY AUTOINCREMENT, '
                'trip INTEGER NOT NULL, ts TEXT NOT NULL, lat REAL NOT NULL, lon REAL NOT NULL)',
              );
              await db.insert('trips', {
                'name': 'Old drive',
                'started': t0.toIso8601String(),
                'ended': t0.add(const Duration(hours: 1)).toIso8601String(),
              });
            },
          ),
        );
        await old.close();

        final log = BastionDriveLog();
        await log.load(factory: databaseFactoryFfi, path: path);
        expect(log.error, isNull);
        expect(log.trips.single.name, 'Old drive');
        expect(log.tests, isEmpty);
        await log.start(42, now: t0.add(const Duration(days: 1)));
        expect(
          await log.recordTest(
            time: t0,
            latitude: 35,
            longitude: -80.8,
            kind: DriveTestKind.transmit,
            outcome: DriveTestOutcome.notHeard,
          ),
          isTrue,
        );
      });
    });
  });
}
