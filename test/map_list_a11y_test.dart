// Map as a list, without seeing it (#231): every row is one screen-reader
// node that says what, where, how fresh and how good; the list keeps up with
// the radio without moving rows; search says how many matched; and the page
// holds up at the largest text sizes and from a keyboard.
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/map_list_page.dart';
import 'package:bastion/services/bastion_coverage_grid.dart';
import 'package:bastion/services/bastion_map_list.dart';
import 'package:bastion/services/bastion_preferences.dart';
import 'package:bastion/services/bastion_stale.dart';
import 'package:bastion/services/bastion_trace_history.dart';
import 'package:bastion/services/bastion_waypoints.dart';
import 'package:bastion/services/meshtastic_node_database.dart';
import 'package:bastion/services/meshtastic_traceroute.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/text_scale.dart';

final now = DateTime(2026, 12, 20, 12);
const me = (35.0, -80.0);

List<MeshtasticNode> baseNodes() => [
      MeshtasticNode(num: 1, longName: 'Self', latitude: 35.0, longitude: -80.0, lastHeard: now),
      MeshtasticNode(num: 2, longName: 'Far ridge', latitude: 35.1, longitude: -80.0,
          lastHeard: now.subtract(const Duration(minutes: 5)), positionTime: now.subtract(const Duration(hours: 2))),
      MeshtasticNode(num: 3, longName: 'Camp', latitude: 35.01, longitude: -79.99, lastHeard: now),
      MeshtasticNode(num: 5, longName: 'Relay hill', latitude: 34.95, longitude: -80.05,
          lastHeard: now.subtract(const Duration(days: 3)), positionPrecisionBits: 13),
    ];

final waypoints = [const MeshWaypoint(id: 7, latitude: 34.99, longitude: -80.0, name: 'Trailhead')];

/// Two weak squares side by side (same direction and rounded distance, so
/// their titles need telling apart) and one fair square.
final cells = [
  CoverageCell(south: 35.02, west: -80.002, north: 35.0227, east: -79.9987, readings: 4, meanSnr: -14,
      latest: now.subtract(const Duration(hours: 3))),
  CoverageCell(south: 35.02, west: -79.9987, north: 35.0227, east: -79.9954, readings: 2, meanSnr: -16,
      latest: now.subtract(const Duration(hours: 1))),
  CoverageCell(south: 34.97, west: -80.002, north: 34.9727, east: -79.9987, readings: 6, meanSnr: -6,
      latest: now.subtract(const Duration(days: 1))),
];

final traces = [
  PastTrace(
    destination: 2,
    at: now.subtract(const Duration(minutes: 20)),
    result: const TracerouteResult(towards: [TracerouteHop(5, 6.0), TracerouteHop(2, -12.5)], back: []),
  ),
  PastTrace(destination: 3, at: now.subtract(const Duration(hours: 4))),
  // An older trace to the same node is not listed.
  PastTrace(destination: 2, at: now.subtract(const Duration(days: 2))),
];

const delegates = AppLocalizations.localizationsDelegates;

Widget page({
  List<MeshtasticNode>? nodes,
  Set<int> team = const {2},
  (double, double)? from = me,
  void Function(int)? onOpenNode,
  void Function(int)? onOpenRoute,
}) =>
    MapListPage(
      me: from,
      selfNum: 1,
      team: team,
      nodes: nodes ?? baseNodes(),
      waypoints: waypoints,
      cells: cells,
      traces: traces,
      now: now,
      onOpenNode: onOpenNode ?? (_) {},
      onOpenRoute: onOpenRoute ?? (_) {},
    );

Future<void> pumpPage(WidgetTester tester, Widget home, {Size size = const Size(1000, 4000)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: delegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
  ));
  await tester.pumpAndSettle();
}

Finder rowFor(String key) => find.byKey(ValueKey('map-list-row-$key'));

/// The one merged screen-reader node of a row.
SemanticsNode rowNode(WidgetTester tester, String key) =>
    tester.getSemantics(find.descendant(of: rowFor(key), matching: find.byType(ListTile)));

/// Row keys in the order they appear on screen, top to bottom.
List<String> shownKeys(WidgetTester tester) {
  final rows = tester
      .widgetList<MergeSemantics>(find.byWidgetPredicate(
          (w) => w is MergeSemantics && w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('map-list-row-')))
      .toList();
  final keyed = [
    for (final r in rows)
      ((r.key! as ValueKey<String>).value.substring('map-list-row-'.length), tester.getTopLeft(find.byWidget(r)).dy),
  ]..sort((a, b) => a.$2.compareTo(b.$2));
  return [for (final (k, _) in keyed) k];
}

void main() {
  setUp(() => BastionPreferences.instance.staleAfter = BastionStaleAfter.day);
  tearDown(() => BastionPreferences.instance.staleAfter = BastionStaleAfter.standard);

  group('rows', () {
    test('fair areas and the newest radio route per node are listed', () {
      final rows = buildMapList(
          me: me, selfNum: 1, nodes: baseNodes(), waypoints: waypoints, cells: cells, traces: traces);
      expect(rows.weakAreas, hasLength(2));
      expect(rows.fairAreas.single.readings, 6);
      expect(rows.routes.map((r) => r.num), [3, 2], reason: 'one per node, nearest first');
      final recent = buildMapList(
          me: me, selfNum: 1, nodes: baseNodes(), waypoints: waypoints, cells: cells, traces: traces,
          sort: MapListSort.recent);
      expect(recent.routes.map((r) => r.num), [2, 3], reason: 'newest trace first');
      expect(recent.routes.first.trace!.answered, isTrue);
      expect(recent.routes.first.name, 'Far ridge');
    });

    test('most recent first puts the freshest row on top, unknown times last', () {
      final rows = buildMapList(
          me: me, selfNum: 1, nodes: baseNodes(), waypoints: waypoints, cells: cells, sort: MapListSort.recent);
      expect(rows.nodes.map((r) => r.name), ['Camp', 'Far ridge', 'Relay hill']);
      expect(rows.weakAreas.first.readings, 2, reason: 'read 1 h ago, before the one read 3 h ago');
    });

    test('keepOrder holds known rows in place and adds new ones after', () {
      final rows = buildMapList(me: me, selfNum: 1, team: const {}, nodes: baseNodes(), waypoints: const [], cells: const []);
      final frozen = [for (final r in rows.nodes.reversed) r.key];
      final kept = keepOrder(rows.nodes, frozen);
      expect([for (final r in kept) r.key], frozen);
      final more = buildMapList(me: me, selfNum: 1, team: const {}, nodes: [
        ...baseNodes(),
        MeshtasticNode(num: 9, longName: 'Close by', latitude: 35.0001, longitude: -80.0),
      ], waypoints: const [], cells: const []);
      expect([for (final r in keepOrder(more.nodes, frozen)) r.key], [...frozen, 'node:9']);
    });
  });

  testWidgets('each row is one screen-reader node saying what, where, how fresh and how good', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpPage(tester, page());

    // A trip contact: name, distance and direction, heard and position ages.
    expect(
      rowNode(tester, 'node:2'),
      matchesSemantics(
        label: 'Far ridge\n11.1 km north • heard 5 min ago • position from 2 h ago',
        isButton: true,
        isFocusable: true,
        hasTapAction: true,
        hasFocusAction: true,
        hasEnabledState: true,
        isEnabled: true,
        hasSelectedState: true,
      ),
    );
    // Rounded positions say so, and quiet nodes are marked stale.
    final relay = rowNode(tester, 'node:5').label;
    expect(relay, contains('approximate, within'));
    expect(relay, endsWith('stale'));

    // Weak areas: unique titles, sample count and SNR, and when last read.
    final weak = [
      for (final r in buildMapList(me: me, nodes: const [], waypoints: const [], cells: cells).weakAreas)
        rowNode(tester, r.key).label,
    ];
    expect(weak, hasLength(2));
    expect(weak.toSet(), hasLength(2), reason: 'two weak areas never read the same');
    expect(weak.first, startsWith('Weak area, '));
    expect(weak.last, contains('(2)'));
    expect(weak, contains(allOf(contains('4 readings, average SNR -14 dB'), contains('last reading 3 h ago'))));

    // Radio routes always say "Radio route", and give each hop's signal.
    final route = rowNode(tester, 'route:2');
    expect(route.label, startsWith('Radio route to Far ridge\n'));
    expect(route.label, contains('6.0 dB, strong'));
    expect(route.label, contains('traced 20 min ago'));
    expect(rowNode(tester, 'route:3').label, contains('No answer: no radio route found'));
    expect(find.text('Radio routes are the radios a message passed through, not a path on the ground.'), findsOneWidget);

    // Every row's spoken words are exactly what is on screen.
    for (final key in shownKeys(tester)) {
      final tile = tester.widget<ListTile>(find.descendant(of: rowFor(key), matching: find.byType(ListTile)));
      final shown = '${(tile.title! as Text).data}\n${(tile.subtitle! as Text).data}';
      expect(rowNode(tester, key).label, shown, reason: key);
    }
    handle.dispose();
  });

  testWidgets('fair areas are folded away under a heading that says whether it is open', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpPage(tester, page());
    final fair = buildMapList(me: me, nodes: const [], waypoints: const [], cells: cells).fairAreas.single.key;
    expect(rowFor(fair), findsNothing);
    final toggle = find.byKey(const ValueKey('map-list-fair-toggle'));
    expect(tester.getSemantics(toggle), matchesSemantics(
      label: 'Fair coverage areas (1)',
      isHeader: true,
      isButton: true,
      hasExpandedState: true,
      isExpanded: false,
      isFocusable: true,
      hasTapAction: true,
      hasFocusAction: true,
      hasEnabledState: true,
      isEnabled: true,
    ));
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(rowNode(tester, fair).label, startsWith('Fair area, '));
    expect(rowNode(tester, fair).label, contains('6 readings, average SNR -6 dB'));
    handle.dispose();
  });

  testWidgets('rows open node details and traceroutes', (tester) async {
    final nodes = <int>[], routes = <int>[];
    await pumpPage(tester, page(onOpenNode: nodes.add, onOpenRoute: routes.add));
    await tester.tap(rowFor('node:3'));
    await tester.tap(rowFor('route:2'));
    expect(nodes, [3]);
    expect(routes, [2]);
  });

  testWidgets('without this radio\'s position, areas are numbered and every row says why there is no distance',
      (tester) async {
    await pumpPage(tester, page(from: null));
    expect(find.text('Weak area 1'), findsOneWidget);
    expect(find.text('Weak area 2'), findsOneWidget);
    expect(find.textContaining('your radio has no position'), findsWidgets);
  });

  group('search', () {
    testWidgets('says how many matched, once typing pauses', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpPage(tester, page());
      final field = find.byKey(const ValueKey('map-list-search'));
      expect(find.text('Search the map'), findsOneWidget, reason: 'a label, not only a hint');

      await tester.enterText(field, 'weak');
      await tester.pump();
      expect(find.byKey(const ValueKey('map-list-count')), findsNothing, reason: 'not announced mid-typing');
      await tester.pump(const Duration(seconds: 1));
      final count = find.byKey(const ValueKey('map-list-count'));
      // Both weak areas, and the radio route with a weak hop.
      expect(tester.widget<Text>(count).data, '3 matches');
      expect(tester.getSemantics(count), matchesSemantics(label: '3 matches', isLiveRegion: true));
      expect(shownKeys(tester), hasLength(3));
      expect(shownKeys(tester).where((k) => k.startsWith('area:')), hasLength(2));
      expect(shownKeys(tester), contains('route:2'));

      await tester.enterText(field, 'north');
      await tester.pump(const Duration(seconds: 1));
      expect(shownKeys(tester), containsAll(['node:2', 'node:3']), reason: 'directions are searchable');

      // A route is found by a relay it went through.
      await tester.enterText(field, 'relay hill');
      await tester.pump(const Duration(seconds: 1));
      expect(shownKeys(tester), containsAll(['node:5', 'route:2']));

      await tester.enterText(field, 'zzz');
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Nothing matches "zzz"'), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('map-list-count'))).data, 'No matches');
      handle.dispose();
    });
  });

  testWidgets('the order choice is labelled and changes the order', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpPage(tester, page(team: const {}));
    final recent = find.byKey(const ValueKey('map-list-sort-recent'));
    expect(tester.getSemantics(find.byKey(const ValueKey('map-list-sort-nearest'))),
        isSemantics(label: 'Nearest first', isSelected: true));
    expect(tester.getSemantics(recent), isSemantics(label: 'Most recent first', isSelected: false));

    List<String> nodeOrder() => [for (final k in shownKeys(tester)) if (k.startsWith('node:')) k];
    expect(nodeOrder(), ['node:3', 'node:5', 'node:2']);
    await tester.tap(recent);
    await tester.pumpAndSettle();
    expect(tester.getSemantics(recent), isSemantics(label: 'Most recent first', isSelected: true));
    expect(nodeOrder(), ['node:3', 'node:2', 'node:5']);
    handle.dispose();
  });

  group('live', () {
    testWidgets('keeps up with the radio without moving rows under the reader', (tester) async {
      final handle = tester.ensureSemantics();
      final radio = ValueNotifier<List<MeshtasticNode>>(baseNodes());
      addTearDown(radio.dispose);
      await pumpPage(
        tester,
        MapListPage.live(
          read: () => (
            me: me,
            selfNum: 1,
            team: const <int>{},
            nodes: radio.value,
            waypoints: waypoints,
            cells: cells,
            traces: traces,
          ),
          changes: radio,
          now: now,
        ),
      );
      expect(find.byKey(const ValueKey('map-list-updated')), findsNothing);
      final before = shownKeys(tester);

      // A node moves: its distance updates where it is; nothing reorders.
      radio.value = [
        for (final n in radio.value)
          if (n.num == 2) MeshtasticNode(num: 2, longName: 'Far ridge', latitude: 35.2, longitude: -80.0, lastHeard: now) else n,
      ];
      await tester.pump();
      expect(rowNode(tester, 'node:2').label, contains('11.1 km north'), reason: 'updates are batched');
      await tester.pump(const Duration(milliseconds: 600));
      expect(rowNode(tester, 'node:2').label, contains('22.2 km north'));
      expect(shownKeys(tester), before);
      expect(find.byKey(const ValueKey('map-list-updated')), findsNothing, reason: 'order is still right');

      // A new node close by is added at the end of its section, and the
      // list says once that it could be sorted again.
      radio.value = [...radio.value, MeshtasticNode(num: 9, longName: 'Close by', latitude: 35.0001, longitude: -80.0)];
      await tester.pump(const Duration(milliseconds: 600));
      final nodeRows = [for (final k in shownKeys(tester)) if (k.startsWith('node:')) k];
      expect(nodeRows.last, 'node:9');
      final updated = find.byKey(const ValueKey('map-list-updated'));
      expect(tester.getSemantics(updated), isSemantics(isLiveRegion: true));
      final said = tester.widget<Text>(updated).data;

      // More changes keep the same sentence, so it is not read out again.
      radio.value = [...radio.value];
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.widget<Text>(updated).data, said);

      await tester.tap(find.byKey(const ValueKey('map-list-sort-again')));
      await tester.pumpAndSettle();
      expect([for (final k in shownKeys(tester)) if (k.startsWith('node:')) k].first, 'node:9');
      expect(find.byKey(const ValueKey('map-list-updated')), findsNothing);
      handle.dispose();
    });
  });

  testWidgets('a keyboard reaches search, the order choice and each row in reading order', (tester) async {
    final opened = <int>[];
    await pumpPage(tester, page(onOpenNode: opened.add));
    String? focused() {
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx == null) return null;
      if (ctx.findAncestorWidgetOfExactType<TextField>() != null) return 'search';
      final chip = ctx.findAncestorWidgetOfExactType<ChoiceChip>();
      if (chip != null) return (chip.key! as ValueKey<String>).value;
      MergeSemantics? row;
      ctx.visitAncestorElements((e) {
        final w = e.widget;
        if (w is MergeSemantics && w.key is ValueKey<String>) {
          row = w;
          return false;
        }
        return true;
      });
      final key = row?.key;
      return key is ValueKey<String> ? key.value : null;
    }

    final order = <String?>[];
    for (var i = 0; i < 6; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      order.add(focused());
    }
    expect(order, [
      'search',
      'map-list-sort-nearest',
      'map-list-sort-recent',
      'map-list-row-node:2',
      'map-list-row-node:3',
      'map-list-row-node:5',
    ]);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(opened, [5], reason: 'Enter opens the focused row');
  });

  group('large text', () {
    for (final scale in a11yTextScales) {
      for (final width in a11yWidths) {
        testWidgets('fits and meets tap-target and contrast guidelines at ${scale}x, $width wide', (tester) async {
          final handle = tester.ensureSemantics();
          await pumpAtTextScale(tester, page(), scale: scale, width: width,
              localizationsDelegates: delegates, supportedLocales: AppLocalizations.supportedLocales);
          final toggle = find.byKey(const ValueKey('map-list-fair-toggle'));
          await tester.scrollUntilVisible(toggle, 300, scrollable: find.byType(Scrollable).first);
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          // Scroll to the end: rows further down must not overflow either.
          await tester.scrollUntilVisible(
              find.text('Radio routes are the radios a message passed through, not a path on the ground.'), 300,
              scrollable: find.byType(Scrollable).first);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          handle.dispose();
        });
      }
    }
  });

  testWidgets('strings are translated', (tester) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (locale, routes) in [
      (const Locale('es'), 'Rutas de radio recientes (2)'),
      (const Locale('fr'), 'Routes radio récentes (2)'),
      (const Locale('de'), 'Letzte Funkrouten (2)'),
    ]) {
      await tester.pumpWidget(MaterialApp(
        locale: locale,
        localizationsDelegates: delegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: page(),
      ));
      await tester.pumpAndSettle();
      expect(find.text(routes), findsOneWidget, reason: locale.languageCode);
      expect(find.textContaining('Radio route'), findsNothing, reason: locale.languageCode);
    }
  });

}
