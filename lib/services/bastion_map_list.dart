import 'bastion_coverage_grid.dart';
import 'bastion_geo.dart';
import 'bastion_trace_history.dart';
import 'bastion_waypoints.dart';
import 'meshtastic_node_database.dart';

enum MapListKind { teamMember, node, waypoint, weakArea, fairArea, radioRoute }

/// How each group of rows is ordered.
enum MapListSort {
  /// Closest to this radio first; by name when this radio has no position.
  nearest,

  /// Most recently heard, read or traced first; rows with no time last.
  recent,
}

/// One thing on the map, described without needing to see it.
class MapListRow {
  const MapListRow({
    required this.kind,
    required this.name,
    this.latitude,
    this.longitude,
    this.num,
    this.waypointId,
    this.meters,
    this.bearing,
    this.heard,
    this.positionAt,
    this.readings,
    this.snr,
    this.uncertaintyMeters,
    this.trace,
  });

  final MapListKind kind;
  final String name;

  /// Null only for a radio route to a node with no known position.
  final double? latitude, longitude;

  /// Nodes, trip contacts and radio routes: the node number, to open its
  /// details or its traceroute.
  final int? num;

  /// Waypoints: the waypoint ID.
  final int? waypointId;

  /// From this radio's position; null when either position isn't known.
  final double? meters;

  /// Compass bearing from this radio, 0–360; null with [meters].
  final double? bearing;

  /// Nodes: when last heard, and when their position was taken. Coverage
  /// areas: [heard] is when the newest reading there was taken. Radio
  /// routes: when the traceroute was run.
  final DateTime? heard;
  final DateTime? positionAt;

  /// Coverage areas: how many readings and their mean SNR.
  final int? readings;
  final double? snr;

  /// Nodes sharing a rounded position: roughly how far off it may be.
  final double? uncertaintyMeters;

  /// Radio routes: the traceroute this row describes.
  final PastTrace? trace;

  /// Stays the same while the row's values change, so a list can keep rows
  /// where they are while someone is reading it.
  String get key => switch (kind) {
        MapListKind.teamMember || MapListKind.node => 'node:$num',
        MapListKind.waypoint => 'waypoint:$waypointId',
        MapListKind.weakArea || MapListKind.fairArea => 'area:${latitude!.toStringAsFixed(5)},${longitude!.toStringAsFixed(5)}',
        MapListKind.radioRoute => 'route:$num',
      };
}

/// Eight compass directions, for words rather than "NE".
enum CompassPoint { n, ne, e, se, s, sw, w, nw }

CompassPoint compassOf(double bearing) =>
    CompassPoint.values[((bearing % 360) / 45).round() % 8];

/// The rows of "Map as a list", one list per section.
typedef MapListRows = ({
  List<MapListRow> team,
  List<MapListRow> nodes,
  List<MapListRow> waypoints,
  List<MapListRow> weakAreas,
  List<MapListRow> fairAreas,
  List<MapListRow> routes,
});

/// Everything on the map as rows: trip contacts and other nodes with a
/// position, waypoints, squares of weak and of fair coverage, and the
/// newest traceroute to each node. Each group is ordered by [sort].
MapListRows buildMapList({
  (double, double)? me,
  int? selfNum,
  Set<int> team = const {},
  required Iterable<MeshtasticNode> nodes,
  required Iterable<MeshWaypoint> waypoints,
  required Iterable<CoverageCell> cells,
  Iterable<PastTrace> traces = const [],
  MapListSort sort = MapListSort.nearest,
}) {
  final from = me;
  double? metersTo(double? lat, double? lon) =>
      from == null || lat == null || lon == null ? null : BastionGeo.distanceMeters(from.$1, from.$2, lat, lon);
  double? bearingTo(double? lat, double? lon) =>
      from == null || lat == null || lon == null ? null : BastionGeo.bearingDegrees(from.$1, from.$2, lat, lon);

  int byName(MapListRow a, MapListRow b) => a.name.toLowerCase().compareTo(b.name.toLowerCase());
  int byDistance(MapListRow a, MapListRow b) {
    final da = a.meters, db = b.meters;
    if (da != null && db != null && da != db) return da.compareTo(db);
    if (da != null && db == null) return -1;
    if (da == null && db != null) return 1;
    return byName(a, b);
  }

  int byRecent(MapListRow a, MapListRow b) {
    final ta = a.heard, tb = b.heard;
    if (ta != null && tb != null && ta != tb) return tb.compareTo(ta);
    if (ta != null && tb == null) return -1;
    if (ta == null && tb != null) return 1;
    return byDistance(a, b);
  }

  final order = sort == MapListSort.nearest ? byDistance : byRecent;

  MapListRow nodeRow(MeshtasticNode n, MapListKind kind) => MapListRow(
        kind: kind,
        name: n.displayName,
        latitude: n.latitude,
        longitude: n.longitude,
        num: n.num,
        meters: metersTo(n.latitude, n.longitude),
        bearing: bearingTo(n.latitude, n.longitude),
        heard: n.lastHeard,
        positionAt: n.positionTime,
        uncertaintyMeters: n.positionUncertaintyMeters,
      );

  MapListRow areaRow(CoverageCell c, MapListKind kind) => MapListRow(
        kind: kind,
        name: '',
        latitude: c.centreLatitude,
        longitude: c.centreLongitude,
        meters: metersTo(c.centreLatitude, c.centreLongitude),
        bearing: bearingTo(c.centreLatitude, c.centreLongitude),
        heard: c.latest,
        readings: c.readings,
        snr: c.meanSnr,
      );

  final byNum = {for (final n in nodes) n.num: n};
  MapListRow routeRow(PastTrace t) {
    final n = byNum[t.destination];
    return MapListRow(
      kind: MapListKind.radioRoute,
      name: n?.displayName ?? '!${t.destination.toRadixString(16).padLeft(8, '0')}',
      num: t.destination,
      latitude: n?.latitude,
      longitude: n?.longitude,
      meters: metersTo(n?.latitude, n?.longitude),
      bearing: bearingTo(n?.latitude, n?.longitude),
      heard: t.at,
      trace: t,
    );
  }

  final placed = [for (final n in nodes) if (n.hasPosition && n.num != selfNum) n];

  return (
    team: [for (final n in placed) if (team.contains(n.num)) nodeRow(n, MapListKind.teamMember)]..sort(order),
    nodes: [for (final n in placed) if (!team.contains(n.num)) nodeRow(n, MapListKind.node)]..sort(order),
    waypoints: [
      for (final w in waypoints)
        MapListRow(
          kind: MapListKind.waypoint,
          name: w.name,
          latitude: w.latitude,
          longitude: w.longitude,
          waypointId: w.id,
          meters: metersTo(w.latitude, w.longitude),
          bearing: bearingTo(w.latitude, w.longitude),
        ),
    ]..sort(order),
    weakAreas: [for (final c in cells) if (c.band == CoverageBand.weak) areaRow(c, MapListKind.weakArea)]..sort(order),
    fairAreas: [for (final c in cells) if (c.band == CoverageBand.fair) areaRow(c, MapListKind.fairArea)]..sort(order),
    routes: [for (final t in newestTracePerNode(traces)) routeRow(t)]..sort(order),
  );
}

/// The newest trace to each destination in [traces], newest first.
List<PastTrace> newestTracePerNode(Iterable<PastTrace> traces) {
  final newest = <int, PastTrace>{};
  for (final t in traces) {
    final seen = newest[t.destination];
    if (seen == null || t.at.isAfter(seen.at)) newest[t.destination] = t;
  }
  return newest.values.toList()..sort((a, b) => b.at.compareTo(a.at));
}

/// Whether [row] matches a search [query]: its name, the node ID in hex
/// (with or without the leading "!"), or any of [words] (what the row says
/// on screen, such as its direction or "weak area"). An empty query
/// matches everything.
bool mapListMatches(MapListRow row, String query, {Iterable<String> words = const []}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  if (row.name.toLowerCase().contains(q)) return true;
  if (words.any((w) => w.toLowerCase().contains(q))) return true;
  final num = row.num;
  if (num == null) return false;
  final id = num.toRadixString(16).padLeft(8, '0');
  return id.contains(q.startsWith('!') ? q.substring(1) : q);
}

/// Puts each row of [rows] where it was in [frozen] (keys in the order last
/// shown), and any new row after them in its own order, so rows don't move
/// under someone who is reading the list. With no [frozen] order, [rows] is
/// returned as is.
List<MapListRow> keepOrder(List<MapListRow> rows, List<String>? frozen) {
  if (frozen == null) return rows;
  final at = {for (final (i, k) in frozen.indexed) k: i};
  final indexed = [for (final (i, r) in rows.indexed) (i, r)];
  indexed.sort((a, b) {
    final ia = at[a.$2.key], ib = at[b.$2.key];
    if (ia != null && ib != null) return ia.compareTo(ib);
    if (ia != null) return -1;
    if (ib != null) return 1;
    return a.$1.compareTo(b.$1);
  });
  return [for (final (_, r) in indexed) r];
}
