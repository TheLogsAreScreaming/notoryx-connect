import 'dart:async';

import 'package:flutter/material.dart';

import 'l10n/generated/app_localizations.dart';
import 'services/bastion_coverage_grid.dart';
import 'services/bastion_map_list.dart';
import 'services/bastion_preferences.dart';
import 'services/bastion_trace_history.dart';
import 'services/bastion_units.dart';
import 'services/bastion_waypoints.dart';
import 'services/meshtastic_node_database.dart';
import 'traceroute_page.dart' show routeInWords;

/// What "Map as a list" shows, read again each time it changes.
typedef MapListData = ({
  (double, double)? me,
  int? selfNum,
  Set<int> team,
  List<MeshtasticNode> nodes,
  List<MeshWaypoint> waypoints,
  List<CoverageCell> cells,
  List<PastTrace> traces,
});

/// The map in words: trip contacts, every node, waypoint, square of weak
/// and fair coverage, and recent radio routes, each with how far, which way
/// and how fresh. For screen readers, large text, keyboards, and anyone
/// who'd rather read than pan a map.
///
/// Each row is one screen-reader node whose words are exactly what is on
/// screen. While the page is open the values keep up with the radio, but
/// rows stay where they are until the person sorts again, so nothing moves
/// under a screen reader's focus.
class MapListPage extends StatefulWidget {
  /// A list of what was on the map when it was opened.
  const MapListPage({
    super.key,
    required this.me,
    required this.selfNum,
    required this.nodes,
    required this.waypoints,
    required this.cells,
    this.team = const {},
    this.traces = const [],
    this.onOpenNode,
    this.onOpenRoute,
    this.now,
  })  : read = null,
        changes = null;

  /// A list that keeps up with the map: [read] is called again whenever
  /// [changes] notifies.
  const MapListPage.live({
    super.key,
    required MapListData Function() this.read,
    required Listenable this.changes,
    this.onOpenNode,
    this.onOpenRoute,
    this.now,
  })  : me = null,
        selfNum = null,
        nodes = const [],
        waypoints = const [],
        cells = const [],
        team = const {},
        traces = const [];

  final (double, double)? me;
  final int? selfNum;
  final List<MeshtasticNode> nodes;
  final List<MeshWaypoint> waypoints;
  final List<CoverageCell> cells;

  /// Node numbers of this trip's contacts; listed in their own section.
  final Set<int> team;

  /// Traceroutes this radio ran; the newest to each node is listed.
  final List<PastTrace> traces;

  final MapListData Function()? read;
  final Listenable? changes;

  /// Opens a node's details; when null, node rows are not tappable.
  final void Function(int num)? onOpenNode;

  /// Opens the traceroute page for a node; when null, route rows are not
  /// tappable.
  final void Function(int num)? onOpenRoute;

  /// The time ages are counted from; the clock when null.
  final DateTime? now;

  @override
  State<MapListPage> createState() => _MapListPageState();
}

class _MapListPageState extends State<MapListPage> {
  var _query = '';

  /// The query the match count was last announced for; trails [_query] by
  /// a moment so a screen reader isn't interrupted on every key.
  var _countedQuery = '';
  Timer? _countDelay;
  Timer? _tick;
  Timer? _pending;
  var _sort = MapListSort.nearest;
  var _showFair = false;

  /// Row keys per section in the order last sorted; null until first shown.
  Map<String, List<String>>? _frozen;

  @override
  void initState() {
    super.initState();
    widget.changes?.addListener(_changed);
    // Ages ("5 min ago") are worked out when built, so rebuild now and then.
    if (widget.now == null) _tick = Timer.periodic(const Duration(seconds: 30), (_) => _rebuild());
  }

  @override
  void didUpdateWidget(MapListPage old) {
    super.didUpdateWidget(old);
    if (old.changes != widget.changes) {
      old.changes?.removeListener(_changed);
      widget.changes?.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.changes?.removeListener(_changed);
    _countDelay?.cancel();
    _tick?.cancel();
    _pending?.cancel();
    super.dispose();
  }

  /// A radio can change many times a second; rebuild at most twice a
  /// second, which is plenty for reading and keeps the page cheap.
  void _changed() => _pending ??= Timer(const Duration(milliseconds: 500), _rebuild);

  void _rebuild() {
    _pending?.cancel();
    _pending = null;
    if (mounted) setState(() {});
  }

  void _search(String value) {
    setState(() => _query = value);
    _countDelay?.cancel();
    _countDelay = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _countedQuery = _query);
    });
  }

  void _sortAgain([MapListSort? sort]) => setState(() {
        if (sort != null) _sort = sort;
        _frozen = null;
      });

  MapListData get _data =>
      widget.read?.call() ??
      (
        me: widget.me,
        selfNum: widget.selfNum,
        team: widget.team,
        nodes: widget.nodes,
        waypoints: widget.waypoints,
        cells: widget.cells,
        traces: widget.traces,
      );

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final data = _data;
    final fresh = buildMapList(
      me: data.me,
      selfNum: data.selfNum,
      team: data.team,
      nodes: data.nodes,
      waypoints: data.waypoints,
      cells: data.cells,
      traces: data.traces,
      sort: _sort,
    );
    final sections = <String, List<MapListRow>>{
      'team': fresh.team,
      'nodes': fresh.nodes,
      'waypoints': fresh.waypoints,
      'weak': fresh.weakAreas,
      'fair': fresh.fairAreas,
      'routes': fresh.routes,
    };
    final freshKeys = {for (final e in sections.entries) e.key: [for (final r in e.value) r.key]};
    final frozen = _frozen ??= freshKeys;
    final shown = {for (final e in sections.entries) e.key: keepOrder(e.value, frozen[e.key])};
    bool sameOrder(List<String> a, List<String> b) =>
        a.length == b.length && [for (var i = 0; i < a.length; i++) a[i] == b[i]].every((x) => x);
    final moved = freshKeys.entries.any((e) => !sameOrder(e.value, [for (final r in shown[e.key]!) r.key]));

    final units = BastionPreferences.instance.units;
    final staleAfter = BastionPreferences.instance.staleAfter;
    final clock = widget.now ?? DateTime.now();
    final names = {for (final n in data.nodes) n.num: n.displayName};

    String ago(DateTime? t) {
      if (t == null) return l.mapUnknown;
      final d = clock.difference(t);
      if (d.inMinutes < 1) return l.agoNow;
      if (d.inHours < 1) return l.agoMin(d.inMinutes);
      if (d.inDays < 1) return l.agoHours(d.inHours);
      return l.agoDays(d.inDays);
    }

    String direction(MapListRow r) =>
        l.mlDistanceDir(BastionUnitFormat.distance(r.meters!, units), compassOf(r.bearing!).name);

    String where(MapListRow r) {
      if (r.meters == null) {
        return data.me == null ? l.mlNoOwnPosition : l.mapUnknown;
      }
      final within = r.uncertaintyMeters;
      return within == null
          ? direction(r)
          : '${direction(r)}, ${l.mlApprox(BastionUnitFormat.distance(within, units))}';
    }

    String nodeLine(MapListRow r) => [
          where(r),
          l.mlHeard(ago(r.heard)),
          l.mlPositionAge(ago(r.positionAt)),
          if (staleAfter.marks(r.heard, clock)) l.mlStale,
        ].join(' • ');

    String areaLine(MapListRow r) => [
          l.mlReadings(r.readings ?? 0, (r.snr ?? 0).toStringAsFixed(0)),
          l.mlLastReading(ago(r.heard)),
        ].join(' • ');

    // Areas have no names, so each is titled by where it is, numbered when
    // two would read the same or this radio has no position.
    Map<String, String> areaTitles(List<MapListRow> rows, bool weak) {
      final titles = <String, String>{};
      final seen = <String, int>{};
      for (final (i, r) in rows.indexed) {
        var title = r.meters == null
            ? (weak ? l.mlWeakAreaN(i + 1) : l.mlFairAreaN(i + 1))
            : (weak ? l.mlWeakAreaAt(direction(r)) : l.mlFairAreaAt(direction(r)));
        final count = seen[title] = (seen[title] ?? 0) + 1;
        if (count > 1) title = '$title ($count)';
        titles[r.key] = title;
      }
      return titles;
    }

    final weakTitles = areaTitles(shown['weak']!, true);
    final fairTitles = areaTitles(shown['fair']!, false);

    String routeLine(MapListRow r) {
      final trace = r.trace!;
      final result = trace.result;
      final sentence = result == null
          ? l.mlRouteNoAnswer
          : routeInWords(l, l.trcRouteThere, l.trcThisRadio, result.towards,
              (num) => names[num] ?? '!${num.toRadixString(16).padLeft(8, '0')}');
      return '$sentence • ${l.mlTraced(ago(trace.at))}';
    }

    // What each row says, title then detail, for both screen and search.
    (String, String) describe(MapListRow r) => switch (r.kind) {
          MapListKind.teamMember || MapListKind.node => (r.name, nodeLine(r)),
          MapListKind.waypoint => (r.name, where(r)),
          MapListKind.weakArea => (weakTitles[r.key]!, areaLine(r)),
          MapListKind.fairArea => (fairTitles[r.key]!, areaLine(r)),
          MapListKind.radioRoute => (l.mlRouteTo(r.name), routeLine(r)),
        };

    VoidCallback? tapOf(MapListRow r) => switch (r.kind) {
          MapListKind.teamMember || MapListKind.node when widget.onOpenNode != null => () => widget.onOpenNode!(r.num!),
          MapListKind.radioRoute when widget.onOpenRoute != null => () => widget.onOpenRoute!(r.num!),
          _ => null,
        };

    final searching = _query.trim().isNotEmpty;
    List<MapListRow> matching(List<MapListRow> list) {
      if (!searching) return list;
      return [
        for (final r in list)
          if (describe(r) case (final title, final detail)
              when mapListMatches(r, _query, words: [title, detail, if (r.kind == MapListKind.weakArea) l.mapHeatWeak]))
            r,
      ];
    }

    final visible = {for (final e in shown.entries) e.key: matching(e.value)};
    final matchCount = visible.values.fold<int>(0, (sum, list) => sum + list.length);

    Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
          child: Semantics(header: true, child: Text(text, style: Theme.of(context).textTheme.titleMedium)),
        );

    Widget row(MapListRow r) {
      final (title, detail) = describe(r);
      return MergeSemantics(
        key: ValueKey('map-list-row-${r.key}'),
        child: ListTile(title: Text(title), subtitle: Text(detail), onTap: tapOf(r)),
      );
    }

    List<Widget> section(String title, List<MapListRow> list, {bool hideWhenEmpty = false}) => [
          if (!(hideWhenEmpty && list.isEmpty)) ...[
            header('$title (${list.length})'),
            if (list.isEmpty) ListTile(title: Text(l.mlNone)) else for (final r in list) row(r),
          ],
        ];

    final cells = data.cells;
    final placed = [for (final n in data.nodes) if (n.hasPosition) n];
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(l.mlTitle)),
      body: ListView(children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Text(l.mlIntro)),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(
            [
              l.mapPlaced(placed.length, data.nodes.length),
              if (cells.isNotEmpty)
                l.mapHeatSummary(
                  cells.where((c) => c.band == CoverageBand.strong).length,
                  cells.where((c) => c.band == CoverageBand.fair).length,
                  cells.where((c) => c.band == CoverageBand.weak).length,
                  cells.fold<int>(0, (sum, c) => sum + c.readings),
                ),
            ].join('\n'),
            key: const ValueKey('map-list-summary'),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: TextField(
            key: const ValueKey('map-list-search'),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              labelText: l.mlSearchLabel,
              hintText: l.mlSearchHint,
            ),
            onChanged: _search,
          ),
        ),
        if (_countedQuery.trim().isNotEmpty && searching)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Semantics(
              liveRegion: true,
              child: Text(l.mlMatches(matchCount), key: const ValueKey('map-list-count')),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(l.mlSortLabel),
            for (final (sort, label) in [
              (MapListSort.nearest, l.mlSortNearest),
              (MapListSort.recent, l.mlSortRecent),
            ])
              ChoiceChip(
                key: ValueKey('map-list-sort-${sort.name}'),
                label: Text(label),
                selected: _sort == sort,
                onSelected: (_) => _sortAgain(sort),
              ),
          ]),
        ),
        if (moved)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
              // One fixed sentence, so it is announced once, not per change.
              Semantics(liveRegion: true, child: Text(l.mlUpdated, key: const ValueKey('map-list-updated'))),
              TextButton(
                key: const ValueKey('map-list-sort-again'),
                onPressed: _sortAgain,
                child: Text(l.mlSortAgain),
              ),
            ]),
          ),
        if (searching && matchCount == 0)
          ListTile(title: Text(l.mlNoMatch(_query.trim())))
        else ...[
          ...section(l.mlTeam, visible['team']!, hideWhenEmpty: fresh.team.isEmpty || searching),
          ...section(l.mlNodes, visible['nodes']!, hideWhenEmpty: searching),
          ...section(l.mlWaypoints, visible['waypoints']!, hideWhenEmpty: searching),
          ...section(l.mlWeakAreas, visible['weak']!, hideWhenEmpty: searching),
          if (visible['fair']!.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('map-list-fair-toggle'),
                  onPressed: () => setState(() => _showFair = !_showFair),
                  icon: Icon(_showFair || searching ? Icons.expand_less : Icons.expand_more),
                  // Inside the button, so the one node is a heading that
                  // says whether it is open.
                  label: Semantics(
                    header: true,
                    expanded: _showFair || searching,
                    child: Text('${l.mlFairAreas} (${visible['fair']!.length})',
                        style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.primary)),
                  ),
                ),
              ),
            ),
            if (_showFair || searching) for (final r in visible['fair']!) row(r),
          ],
          if (visible['routes']!.isNotEmpty) ...[
            header('${l.mlRoutes} (${visible['routes']!.length})'),
            Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 4), child: Text(l.mlRoutesNote)),
            for (final r in visible['routes']!) row(r),
          ],
        ],
        const SizedBox(height: 24),
      ]),
    );
  }
}
