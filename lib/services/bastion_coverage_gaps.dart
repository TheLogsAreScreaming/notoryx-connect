import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'bastion_drive_log.dart';
import 'bastion_geo.dart';

/// Why a square is worth driving through.
enum CoverageGapKind {
  /// Nothing is known here yet, but a neighbouring square has readings:
  /// the edge of what has been mapped.
  unmapped,

  /// Known, but the newest reading is older than
  /// [BastionCoverageGaps.staleAfter].
  stale,
}

/// One square worth driving through.
@immutable
class CoverageGap {
  const CoverageGap({
    required this.south,
    required this.west,
    required this.north,
    required this.east,
    required this.kind,
    required this.meters,
    required this.bearing,
    this.lastSeen,
  });

  final double south;
  final double west;
  final double north;
  final double east;
  final CoverageGapKind kind;

  /// Distance from the phone to the square's centre.
  final double meters;

  /// Compass bearing from the phone to the square's centre.
  final double bearing;

  /// For a stale square, when it last had a reading.
  final DateTime? lastSeen;

  double get centreLatitude => (south + north) / 2;
  double get centreLongitude => (west + east) / 2;
}

/// Finds 300 m squares near the phone that need a drive: the edge of the
/// mapped area, and squares whose readings have gone old. Uses every
/// saved drive on this phone; nothing is fetched.
abstract final class BastionCoverageGaps {
  static const squareMeters = 300.0;

  /// A square with no reading newer than this is worth driving again.
  static const staleAfter = Duration(days: 30);

  /// How far from the phone to look.
  static const radiusMeters = 3000.0;

  /// The most gaps returned, nearest first.
  static const limit = 40;

  static List<CoverageGap> find({
    required Iterable<DriveSample> samples,
    Iterable<DriveTest> tests = const [],
    required double latitude,
    required double longitude,
    required DateTime now,
    double radius = radiusMeters,
  }) {
    final newest = <(int, int), DateTime>{};
    void seen((int, int) key, DateTime time) {
      final was = newest[key];
      if (was == null || time.isAfter(was)) newest[key] = time;
    }

    for (final s in samples) {
      if (s.hops == HopClass.relayed || s.snr == null) continue;
      seen(
        BastionDriveLog.squareOf(s.latitude, s.longitude, squareMeters),
        s.time,
      );
    }
    for (final t in tests) {
      seen(
        BastionDriveLog.squareOf(t.latitude, t.longitude, squareMeters),
        t.time,
      );
    }
    final gaps = <(int, int), CoverageGap>{};
    CoverageGap? gap((int, int) key, CoverageGapKind kind, DateTime? last) {
      final b = BastionDriveLog.squareBounds(key.$1, key.$2, squareMeters);
      final lat = (b.south + b.north) / 2, lon = (b.west + b.east) / 2;
      final meters = BastionGeo.distanceMeters(latitude, longitude, lat, lon);
      if (meters > radius) return null;
      return CoverageGap(
        south: b.south,
        west: b.west,
        north: b.north,
        east: b.east,
        kind: kind,
        meters: meters,
        bearing: BastionGeo.bearingDegrees(latitude, longitude, lat, lon),
        lastSeen: last,
      );
    }

    final old = now.subtract(staleAfter);
    for (final e in newest.entries) {
      if (e.value.isBefore(old)) {
        if (gap(e.key, CoverageGapKind.stale, e.value) case final g?) {
          gaps[e.key] = g;
        }
      }
      for (final n in _neighbours(e.key)) {
        if (newest.containsKey(n) || gaps.containsKey(n)) continue;
        if (gap(n, CoverageGapKind.unmapped, null) case final g?) gaps[n] = g;
      }
    }
    return (gaps.values.toList()..sort((a, b) => a.meters.compareTo(b.meters)))
        .take(limit)
        .toList();
  }

  /// The eight squares around [key]. Columns narrow with latitude, so the
  /// squares above and below are found from positions, not by adding one.
  static Iterable<(int, int)> _neighbours((int, int) key) sync* {
    final b = BastionDriveLog.squareBounds(key.$1, key.$2, squareMeters);
    final lat = (b.south + b.north) / 2;
    final lon = (b.west + b.east) / 2;
    final dLat = b.north - b.south;
    final dLon =
        squareMeters /
        (111320.0 * math.max(0.01, math.cos(lat * math.pi / 180)));
    for (final dy in const [-1, 0, 1]) {
      for (final dx in const [-1, 0, 1]) {
        if (dx == 0 && dy == 0) continue;
        final n = BastionDriveLog.squareOf(
          lat + dy * dLat,
          lon + dx * dLon,
          squareMeters,
        );
        if (n != key) yield n;
      }
    }
  }
}
