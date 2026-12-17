import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:share_plus/share_plus.dart';

import 'drive_coverage_card.dart';
import 'drive_driving_view.dart';
import 'l10n/generated/app_localizations.dart';
import 'services/bastion_coverage_gaps.dart';
import 'services/bastion_coverage_grid.dart';
import 'services/bastion_coverage_upload.dart';
import 'services/bastion_drive_check.dart';
import 'services/bastion_drive_export.dart';
import 'services/bastion_drive_log.dart';
import 'services/bastion_drive_tx_test.dart';
import 'services/bastion_geo.dart';
import 'services/bastion_preferences.dart';
import 'services/bastion_relay_stats.dart';
import 'services/bastion_units.dart';
import 'services/meshtastic_radio_coordinator.dart';
import 'theme/notoryx_theme.dart';
import 'theme/notoryx_tokens.dart';
import 'theme/nx_components.dart';
import 'track_log_page.dart';

/// Hands a file to the share sheet: name, text, MIME type.
typedef DriveShare =
    Future<void> Function(String fileName, String text, String mimeType);

/// Asks for a drive file and returns its text, or null if none was picked.
typedef DrivePick = Future<String?> Function();

/// Start and stop drives, watch coverage build up on a map, and look back
/// at saved drives. Listening only: nothing is sent unless the optional
/// transmit test or check is turned on.
class DrivePage extends StatefulWidget {
  const DrivePage({
    super.key,
    required this.radio,
    this.log,
    this.tiles = true,
    this.share = shareDriveFile,
    this.pick = pickDriveFile,
    this.coverage,
  });

  /// Opens the share sheet with one file.
  static Future<void> shareDriveFile(
    String fileName,
    String text,
    String mimeType,
  ) => SharePlus.instance.share(
    ShareParams(
      files: [
        XFile.fromData(
          Uint8List.fromList(utf8.encode(text)),
          mimeType: mimeType,
        ),
      ],
      fileNameOverrides: [fileName],
      subject: fileName,
    ),
  );

  /// Opens the file picker for a drive file.
  static Future<String?> pickDriveFile() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Drive file',
          extensions: ['json'],
          uniformTypeIdentifiers: ['public.json'],
        ),
      ],
    );
    return file?.readAsString();
  }

  final MeshtasticRadioCoordinator radio;

  /// Defaults to [BastionDriveLog.instance].
  final BastionDriveLog? log;

  /// Draws map tiles from the network. Off in tests.
  final bool tiles;

  final DriveShare share;
  final DrivePick pick;

  /// Defaults to [BastionCoverageUpload.instance].
  final BastionCoverageUpload? coverage;

  @override
  State<DrivePage> createState() => _DrivePageState();
}

class _DrivePageState extends State<DrivePage> {
  final _name = TextEditingController();
  final _map = MapController();
  StreamSubscription<NewNodeHeard>? _alerts;

  /// Redraws the running drive's time; nothing else changes while the
  /// phone sits still.
  Timer? _clock;
  CoverageSquare _size = CoverageSquare.m300;
  bool _relayed = false;
  bool _showTests = true;
  bool _showGaps = false;
  bool _follow = true;
  bool _busy = false;
  bool _mapReady = false;
  bool _trim = true;
  int? _shown;
  DrivePoint? _followed;

  /// The node picked for "Test signal here".
  int? _spotNode;

  /// Saved drives shown: those on these settings, or all when null.
  String? _settingsFilter;

  BastionDriveLog get log => widget.log ?? BastionDriveLog.instance;
  AppLocalizations get l => AppLocalizations.of(context);

  @override
  void initState() {
    super.initState();
    _alerts = log.newNodes.listen(_announce);
    _clock = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && log.recording) setState(() {});
    });
    log.addListener(_followMe);
    _sharing.addListener(_askToShare);
    WidgetsBinding.instance.addPostFrameCallback((_) => _askToShare());
  }

  BastionCoverageUpload get _sharing =>
      widget.coverage ?? BastionCoverageUpload.instance;

  /// Asks, once, whether to send the drive that just ended.
  void _askToShare() {
    if (!mounted || _sharing.pendingTrip == null) return;
    final trip = _sharing.takePending();
    if (trip != null) unawaited(_offerUpload(trip));
  }

  Future<void> _offerUpload(int trip) async {
    final int cells;
    try {
      cells = _sharing.draftOf(trip).cells;
    } catch (_) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) {
        final l = AppLocalizations.of(context);
        return AlertDialog(
          key: const ValueKey('coverage-ask'),
          title: Text(l.drvCovAskTitle),
          content: Text('${l.drvCovReady(cells)} ${l.drvCovAskBody}'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l.drvCovNotNow),
            ),
            FilledButton(
              key: const ValueKey('coverage-ask-upload'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.drvCovAskUpload),
            ),
          ],
        );
      },
    );
    if (yes != true || !mounted) return;
    final l = this.l;
    final result = await _sharing.uploadTrip(trip);
    messenger.showSnackBar(
      SnackBar(
        content: Text(switch (result.problem) {
          null => l.drvCovUploaded(result.stored),
          CoverageUploadProblem.offline => l.drvCovOffline,
          CoverageUploadProblem.refused => l.drvCovRefused,
          _ => l.drvCovNothing,
        }),
      ),
    );
  }

  @override
  void dispose() {
    unawaited(_alerts?.cancel());
    _clock?.cancel();
    log.removeListener(_followMe);
    _sharing.removeListener(_askToShare);
    _name.dispose();
    _map.dispose();
    super.dispose();
  }

  void _announce(NewNodeHeard heard) {
    if (!mounted) return;
    final name = widget.radio.nodeName(heard.node);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          heard.firstEver ? l.drvNewNodeEver(name) : l.drvNewNode(name),
        ),
      ),
    );
  }

  /// Keeps the running drive's latest position in view.
  void _followMe() {
    final trip = log.current;
    if (!_follow ||
        !_mapReady ||
        trip == null ||
        (_shown != null && _shown != trip.id))
      return;
    final last = log.pointsOf(trip.id).lastOrNull;
    if (last == null || identical(last, _followed)) return;
    _followed = last;
    _map.move(LatLng(last.latitude, last.longitude), _map.camera.zoom);
  }

  Future<void> _run(Future<void> Function() operation) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await operation();
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('$error')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _start() => _run(() async {
    await widget.radio.setCoverageRecording(true, tripName: _name.text);
    _name.clear();
    if (mounted) setState(() => _shown = null);
  });

  Future<void> _stop() => _run(() => widget.radio.setCoverageRecording(false));

  Future<void> _resume() => _run(() => widget.radio.setCoverageRecording(true));

  void _openDrivingView() => unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DrivingView(radio: widget.radio, log: log),
      ),
    ),
  );

  /// Moves the map back to the latest position and, while a drive runs,
  /// keeps following it.
  void _recenter(LatLng to) {
    if (!_mapReady) return;
    _map.move(to, _map.camera.zoom);
    if (log.current != null) setState(() => _follow = true);
  }

  Future<void> _rename(DriveTrip trip) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _RenameDialog(name: trip.name),
    );
    if (name != null) await _run(() => log.renameTrip(trip.id, name));
  }

  Future<void> _delete(DriveTrip trip) async {
    final messenger = ScaffoldMessenger.of(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.drvDeleteQ(trip.name)),
        content: Text(l.drvDeleteBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            key: const ValueKey('drive-delete-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.drvDelete),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    final deleted = l.drvDeleted;
    await _run(() async {
      await log.deleteTrip(trip.id);
      if (_shown == trip.id) setState(() => _shown = null);
      messenger.showSnackBar(SnackBar(content: Text(deleted)));
    });
  }

  /// The drive on the map: the one picked, else the running one, else the
  /// latest.
  DriveTrip? get _trip {
    final trips = log.trips;
    return trips.where((t) => t.id == _shown).firstOrNull ??
        log.current ??
        trips.lastOrNull;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(l.drvTitle)),
    body: SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: Listenable.merge([
          widget.radio,
          log,
          widget.radio.driveCheck,
          widget.radio.txTest,
          BastionPreferences.instance,
        ]),
        builder: (context, _) {
          final units = BastionPreferences.instance.units;
          final running = log.current;
          final shown = _trip;
          final finished = [
            for (final t in log.trips.reversed)
              if (!t.running) t,
          ];
          final kinds = {for (final t in finished) _settingsText(t.settings)};
          final filter = kinds.contains(_settingsFilter)
              ? _settingsFilter
              : null;
          final saved = [
            for (final t in finished)
              if (filter == null || _settingsText(t.settings) == filter) t,
          ];
          return ListView(
            padding: NxSpace.page.safeBottom(context),
            children: [
              _controls(context, running, units),
              const SizedBox(height: NxSpace.sm),
              DriveCoverageCard(trip: shown, upload: widget.coverage),
              if (shown != null) ...[
                const SizedBox(height: NxSpace.sm),
                _mapCard(context, shown),
                const SizedBox(height: NxSpace.sm),
                _counters(context, shown, units),
                if (shown.running) ...[
                  const SizedBox(height: NxSpace.sm),
                  _txCard(context),
                  const SizedBox(height: NxSpace.sm),
                  _checkCard(context),
                ],
                const SizedBox(height: NxSpace.sm),
                _relayCard(context, shown),
                if (!shown.running) ...[
                  const SizedBox(height: NxSpace.sm),
                  _exportCard(context, shown),
                ],
              ],
              const SizedBox(height: NxSpace.sm),
              _spotCard(context),
              const SizedBox(height: NxSpace.sm),
              _alertSetting(context),
              SwitchListTile(
                key: const ValueKey('drive-auto-start'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.drvAutoStart),
                subtitle: Text(l.drvAutoStartSub),
                value: log.autoStart,
                onChanged: (v) => unawaited(log.setAutoStart(v)),
              ),
              NxSectionLabel(
                l.drvSaved,
                trailing: TextButton.icon(
                  key: const ValueKey('drive-import'),
                  onPressed: _busy ? null : _import,
                  icon: const Icon(Icons.file_open_outlined),
                  label: Text(l.drvImport),
                ),
              ),
              if (kinds.length > 1) _settingsChips(kinds, filter),
              if (saved.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(NxSpace.sm),
                  child: Text(l.drvEmpty),
                )
              else
                for (final t in saved) _tripTile(context, t, units),
              const SizedBox(height: NxSpace.sm),
              _guide(context),
            ],
          );
        },
      ),
    ),
  );

  Widget _controls(
    BuildContext context,
    DriveTrip? running,
    BastionUnits units,
  ) {
    final radio = widget.radio;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(NxSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (running != null && log.paused) ...[
              Semantics(
                liveRegion: true,
                child: Row(
                  children: [
                    const Icon(Icons.pause_circle_outline, size: 20),
                    const SizedBox(width: NxSpace.xs),
                    Expanded(
                      child: Text(
                        l.drvPausedName(running.name),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: NxSpace.xs),
              Text(l.drvPausedBanner),
              const SizedBox(height: NxSpace.sm),
              FilledButton.icon(
                key: const ValueKey('drive-resume'),
                onPressed: _busy || !radio.isReady ? null : _resume,
                icon: const Icon(Icons.play_arrow),
                label: Text(l.drvResume),
              ),
              const SizedBox(height: NxSpace.xs),
              OutlinedButton.icon(
                key: const ValueKey('drive-finish'),
                onPressed: _busy ? null : _stop,
                icon: const Icon(Icons.stop),
                label: Text(l.drvFinish),
              ),
            ] else if (running != null) ...[
              Semantics(
                liveRegion: true,
                child: Row(
                  children: [
                    const Icon(
                      Icons.fiber_manual_record,
                      color: Colors.red,
                      size: 16,
                    ),
                    const SizedBox(width: NxSpace.xs),
                    Expanded(
                      child: Text(
                        '${l.drvRecording}: ${running.name}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: NxSpace.xs),
              Text(l.drvScreenOff),
              const SizedBox(height: NxSpace.sm),
              FilledButton.icon(
                key: const ValueKey('drive-stop'),
                onPressed: _busy ? null : _stop,
                icon: const Icon(Icons.stop),
                label: Text(l.drvStop),
              ),
              const SizedBox(height: NxSpace.xs),
              OutlinedButton.icon(
                key: const ValueKey('drive-driving-view'),
                onPressed: _openDrivingView,
                icon: const Icon(Icons.speed),
                label: Text(l.drvDrivingView),
              ),
            ] else ...[
              TextField(
                key: const ValueKey('drive-name'),
                controller: _name,
                maxLength: 60,
                decoration: InputDecoration(labelText: l.drvName),
              ),
              if (!radio.isReady)
                Padding(
                  padding: const EdgeInsets.only(bottom: NxSpace.xs),
                  child: Text(l.drvNotConnected),
                ),
              FilledButton.icon(
                key: const ValueKey('drive-start'),
                onPressed: _busy || !radio.isReady ? null : _start,
                icon: const Icon(Icons.play_arrow),
                label: Text(l.drvStart),
              ),
            ],
            if (radio.coverageProblem case final problem?)
              Padding(
                padding: const EdgeInsets.only(top: NxSpace.xs),
                child: Text(problem),
              ),
            if (log.error case final error?)
              Padding(
                padding: const EdgeInsets.only(top: NxSpace.xs),
                child: Text(error),
              ),
          ],
        ),
      ),
    );
  }

  Widget _mapCard(BuildContext context, DriveTrip trip) {
    final theme = Theme.of(context);
    final status = theme.extension<NxStatusColors>()!;
    Color colour(CoverageBand band) => status.strong(switch (band) {
      CoverageBand.strong => NxTone.success,
      CoverageBand.fair => NxTone.warning,
      CoverageBand.weak => NxTone.danger,
    }, theme.colorScheme);
    final cells = BastionCoverageGrid.build(
      log.samplesOf(trip: trip.id),
      size: _size,
      classes: {
        ...BastionCoverageGrid.defaultClasses,
        if (_relayed) HopClass.relayed,
      },
    );
    final tested = BastionTestGrid.build(
      log.testsOf(trip: trip.id),
      size: _size,
    );
    final reachedColour = status.strong(NxTone.success, theme.colorScheme);
    final missedColour = status.strong(NxTone.danger, theme.colorScheme);
    final opacity = log.squareOpacity;
    final trail = [
      for (final p in log.pointsOf(trip.id)) LatLng(p.latitude, p.longitude),
    ];
    final spots = trail.isNotEmpty
        ? trail
        : [
            for (final s in log.samplesOf(trip: trip.id))
              LatLng(s.latitude, s.longitude),
          ];
    // Worked out from every saved drive, around the latest position.
    final gaps = _showGaps && spots.isNotEmpty
        ? BastionCoverageGaps.find(
            samples: log.samples,
            tests: log.tests,
            latitude: spots.last.latitude,
            longitude: spots.last.longitude,
            now: DateTime.now().toUtc(),
          )
        : const <CoverageGap>[];
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              NxSpace.md,
              NxSpace.sm,
              NxSpace.md,
              0,
            ),
            child: Text(
              l.drvShowing(trip.name),
              style: theme.textTheme.titleSmall,
            ),
          ),
          if (spots.isEmpty)
            Padding(
              padding: const EdgeInsets.all(NxSpace.md),
              child: Text(l.drvMapEmpty),
            )
          else
            _mapView(
              context,
              trip,
              cells: cells,
              tested: tested,
              gaps: gaps,
              trail: trail,
              spots: spots,
              colour: colour,
              reachedColour: reachedColour,
              missedColour: missedColour,
              opacity: opacity,
            ),
          if (spots.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: NxSpace.md),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      label: l.drvOpacity,
                      child: Slider(
                        key: const ValueKey('drive-opacity'),
                        value: opacity,
                        min: BastionDriveLog.minSquareOpacity,
                        divisions: 9,
                        label: '${(opacity * 100).round()}%',
                        onChanged: (v) =>
                            unawaited(log.setSquareOpacity(v, save: false)),
                        onChangeEnd: (v) => unawaited(log.setSquareOpacity(v)),
                      ),
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('drive-recenter'),
                    onPressed: () => _recenter(spots.last),
                    icon: const Icon(Icons.my_location),
                    label: Text(l.drvRecenter),
                  ),
                ],
              ),
            ),
          // The squares are colour and numbers, so say the same in words.
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: NxSpace.md,
              vertical: NxSpace.xs,
            ),
            child: Semantics(
              liveRegion: true,
              child: Text(
                cells.isEmpty
                    ? l.drvMapEmpty
                    : l.drvBands(
                        cells
                            .where((c) => c.band == CoverageBand.strong)
                            .length,
                        cells.where((c) => c.band == CoverageBand.fair).length,
                        cells.where((c) => c.band == CoverageBand.weak).length,
                      ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: NxSpace.md),
            child: Wrap(
              spacing: NxSpace.xs,
              runSpacing: NxSpace.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(l.drvSquareSize),
                SegmentedButton<CoverageSquare>(
                  key: const ValueKey('drive-square-size'),
                  segments: [
                    for (final s in CoverageSquare.values)
                      ButtonSegment(
                        value: s,
                        label: Text('${s.meters.round()} m'),
                      ),
                  ],
                  selected: {_size},
                  onSelectionChanged: (v) => setState(() => _size = v.first),
                ),
              ],
            ),
          ),
          if (tested.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: NxSpace.md),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  l.drvTestsSummary(
                    tested.where((t) => t.latestReached).length,
                    tested.where((t) => !t.latestReached).length,
                  ),
                  key: const ValueKey('drive-tests-summary'),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              NxSpace.md,
              NxSpace.xs,
              NxSpace.md,
              0,
            ),
            child: Wrap(
              spacing: NxSpace.xs,
              runSpacing: NxSpace.xs,
              children: [
                FilterChip(
                  key: const ValueKey('drive-show-tests'),
                  label: Text(l.drvShowTests),
                  selected: _showTests,
                  onSelected: (v) => setState(() => _showTests = v),
                ),
                FilterChip(
                  key: const ValueKey('drive-show-gaps'),
                  label: Text(l.drvShowGaps),
                  selected: _showGaps,
                  onSelected: (v) => setState(() => _showGaps = v),
                ),
              ],
            ),
          ),
          if (_showTests && tested.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: NxSpace.md),
              child: Text(l.drvShowTestsSub, style: theme.textTheme.bodySmall),
            ),
          if (_showGaps)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: NxSpace.md),
              child: Text(l.drvShowGapsSub, style: theme.textTheme.bodySmall),
            ),
          if (_showGaps && spots.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: NxSpace.md),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _gapText(gaps),
                  key: const ValueKey('drive-gaps-text'),
                ),
              ),
            ),
          SwitchListTile(
            key: const ValueKey('drive-show-relayed'),
            title: Text(l.drvShowRelayed),
            subtitle: Text(l.drvShowRelayedSub),
            value: _relayed,
            onChanged: (v) => setState(() => _relayed = v),
          ),
          if (trip.running)
            SwitchListTile(
              key: const ValueKey('drive-follow'),
              title: Text(l.drvFollow),
              value: _follow,
              onChanged: (v) => setState(() {
                _follow = v;
                _followed = null;
                _followMe();
              }),
            ),
        ],
      ),
    );
  }

  /// The map itself: coverage squares, test squares, gaps, the trail and
  /// the latest position.
  Widget _mapView(
    BuildContext context,
    DriveTrip trip, {
    required List<CoverageCell> cells,
    required List<TestCell> tested,
    required List<CoverageGap> gaps,
    required List<LatLng> trail,
    required List<LatLng> spots,
    required Color Function(CoverageBand) colour,
    required Color reachedColour,
    required Color missedColour,
    required double opacity,
  }) {
    final theme = Theme.of(context);
    List<LatLng> box(double s, double w, double n, double e) => [
      LatLng(s, w),
      LatLng(n, w),
      LatLng(n, e),
      LatLng(s, e),
    ];
    return SizedBox(
      height: 300,
      child: FlutterMap(
        key: ValueKey('drive-map-${trip.id}'),
        mapController: _map,
        options: MapOptions(
          initialCenter: spots.last,
          initialZoom: 15,
          interactionOptions: const InteractionOptions(
            flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
          ),
          onMapReady: () => _mapReady = true,
        ),
        children: [
          if (widget.tiles)
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.bastionmesh.connect',
              tileBuilder: theme.brightness == Brightness.dark
                  ? darkModeTileBuilder
                  : null,
            ),
          PolygonLayer(
            polygons: [
              for (final c in cells)
                Polygon(
                  points: box(c.south, c.west, c.north, c.east),
                  color: colour(
                    c.band,
                  ).withValues(alpha: (0.2 + 0.4 * c.density) * opacity),
                  borderColor: colour(c.band).withValues(alpha: opacity),
                  borderStrokeWidth: 1,
                  label: c.meanSnr.toStringAsFixed(0),
                  labelStyle: TextStyle(
                    color: theme.colorScheme.onSurface,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
            ],
          ),
          if (gaps.isNotEmpty)
            PolygonLayer(
              key: const ValueKey('drive-gaps'),
              polygons: [
                for (final g in gaps)
                  Polygon(
                    points: box(g.south, g.west, g.north, g.east),
                    borderColor: theme.colorScheme.onSurfaceVariant,
                    borderStrokeWidth: 2,
                    pattern: const StrokePattern.dotted(),
                  ),
              ],
            ),
          if (_showTests && tested.isNotEmpty)
            PolygonLayer(
              key: const ValueKey('drive-tests'),
              polygons: [
                // Solid when heard, dashed when not: the line style says
                // it as well as the colour does.
                for (final t in tested)
                  Polygon(
                    points: box(t.south, t.west, t.north, t.east),
                    borderColor: t.latestReached ? reachedColour : missedColour,
                    borderStrokeWidth: 3,
                    pattern: t.latestReached
                        ? const StrokePattern.solid()
                        : StrokePattern.dashed(segments: const [8, 6]),
                  ),
              ],
            ),
          if (trail.length >= 2)
            PolylineLayer(
              polylines: [
                Polyline(
                  points: trail,
                  color: theme.colorScheme.primary,
                  strokeWidth: 3,
                ),
              ],
            ),
          MarkerLayer(
            markers: [
              if (_showTests)
                for (final t in tested)
                  Marker(
                    point: LatLng(t.centreLatitude, t.centreLongitude),
                    width: 20,
                    height: 20,
                    child: Icon(
                      t.latestReached ? Icons.check_circle : Icons.cancel,
                      size: 20,
                      color: t.latestReached ? reachedColour : missedColour,
                    ),
                  ),
              Marker(
                point: spots.last,
                width: 18,
                height: 18,
                child: Icon(
                  Icons.navigation,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _counters(BuildContext context, DriveTrip trip, BastionUnits units) {
    final s = log.summary(trip.id);
    return Card(
      key: const ValueKey('drive-counters'),
      child: Padding(
        padding: const EdgeInsets.all(NxSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l.drvStats(
                BastionUnitFormat.distance(s.meters, units),
                TrackLogPage.duration(s.duration),
                s.readings,
              ),
            ),
            Text(l.drvNodes(s.nodes, s.directNodes, s.newNodes)),
            Text(l.drvSquares(s.squares, s.bestSnr?.toStringAsFixed(1) ?? '—')),
            Text(
              l.drvNewGround(s.newSquares),
              key: const ValueKey('drive-new-ground'),
            ),
            Text(
              _settingsText(trip.settings),
              key: const ValueKey('drive-settings'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _alertSetting(BuildContext context) =>
      DropdownButtonFormField<NewNodeAlert>(
        key: const ValueKey('drive-alert'),
        initialValue: log.newNodeAlert,
        decoration: InputDecoration(labelText: l.drvAlert),
        items: [
          for (final a in NewNodeAlert.values)
            DropdownMenuItem(
              value: a,
              child: Text(switch (a) {
                NewNodeAlert.off => l.drvAlertOff,
                NewNodeAlert.trip => l.drvAlertTrip,
                NewNodeAlert.ever => l.drvAlertEver,
              }),
            ),
        ],
        onChanged: (v) {
          if (v != null) unawaited(log.setNewNodeAlert(v));
        },
      );

  /// The settings a drive was recorded on, as one line, such as
  /// "US · LongFast · slot 20 · Hikers".
  String _settingsText(DriveRadioSettings? s) {
    if (s == null) return l.drvSettingsUnknown;
    final slot = s.slot;
    return [
      if (s.region != null) s.region!,
      if (s.preset != null) s.preset!,
      if (slot != null && slot > 0) l.drvSlot(slot),
      if (s.channel != null && s.channel != s.preset) s.channel!,
    ].join(' · ');
  }

  /// Filters saved drives by the settings they were recorded on.
  Widget _settingsChips(Set<String> kinds, String? filter) => Padding(
    padding: const EdgeInsets.symmetric(vertical: NxSpace.xs),
    child: Semantics(
      container: true,
      label: l.drvSettingsFilter,
      child: Wrap(
        spacing: NxSpace.xs,
        runSpacing: NxSpace.xs,
        children: [
          ChoiceChip(
            key: const ValueKey('drive-filter-all'),
            label: Text(l.drvSettingsAll),
            selected: filter == null,
            onSelected: (_) => setState(() => _settingsFilter = null),
          ),
          for (final k in kinds.toList()..sort())
            ChoiceChip(
              label: Text(k),
              selected: filter == k,
              onSelected: (_) => setState(() => _settingsFilter = k),
            ),
        ],
      ),
    ),
  );

  Widget _tripTile(BuildContext context, DriveTrip t, BastionUnits units) {
    final s = log.summary(t.id);
    return Card(
      child: ListTile(
        key: ValueKey('drive-${t.id}'),
        selected: _trip?.id == t.id,
        leading: const Icon(Icons.directions_car_outlined),
        title: Text(t.name),
        subtitle: Text(
          '${l.drvStats(BastionUnitFormat.distance(s.meters, units), TrackLogPage.duration(s.duration), s.readings)}\n'
          '${l.drvNodes(s.nodes, s.directNodes, s.newNodes)}\n'
          '${_settingsText(t.settings)}',
        ),
        isThreeLine: true,
        onTap: () => setState(() {
          _shown = t.id;
          _mapReady = false;
        }),
        trailing: PopupMenuButton<String>(
          key: ValueKey('drive-menu-${t.id}'),
          onSelected: (v) => switch (v) {
            'show' => setState(() {
              _shown = t.id;
              _mapReady = false;
            }),
            'rename' => unawaited(_rename(t)),
            _ => unawaited(_delete(t)),
          },
          itemBuilder: (_) => [
            PopupMenuItem(value: 'show', child: Text(l.drvShowOnMap)),
            PopupMenuItem(value: 'rename', child: Text(l.drvRename)),
            PopupMenuItem(value: 'delete', child: Text(l.drvDelete)),
          ],
        ),
      ),
    );
  }

  /// The gaps in words: how many, and where the nearest one is.
  String _gapText(List<CoverageGap> gaps) {
    if (gaps.isEmpty) return l.drvGapNone;
    final units = BastionPreferences.instance.units;
    final near = gaps.first;
    return '${l.drvGapsCount(gaps.where((g) => g.kind == CoverageGapKind.unmapped).length, gaps.where((g) => g.kind == CoverageGapKind.stale).length)}\n'
        '${l.drvGapNearest(BastionUnitFormat.distance(near.meters, units), BastionGeo.compassPoint(near.bearing))}';
  }

  /// The optional transmit test: off by default, explained before it's
  /// turned on.
  Widget _txCard(BuildContext context) {
    final tx = widget.radio.txTest;
    final results = tx.results;
    final heard = results.where((t) => t.reached).length;
    final slots = [
      for (final c in widget.radio.channelMetadata)
        if (c.role != 0) c,
    ];
    return Card(
      key: const ValueKey('drive-tx'),
      child: Padding(
        padding: const EdgeInsets.all(NxSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              key: const ValueKey('drive-tx-switch'),
              contentPadding: EdgeInsets.zero,
              title: Text(l.drvTx),
              subtitle: Text(l.drvTxSub),
              value: tx.enabled,
              onChanged: (v) => tx.setEnabled(v),
            ),
            if (tx.enabled) ...[
              if (slots.length > 1)
                DropdownButtonFormField<int>(
                  key: const ValueKey('drive-tx-channel'),
                  initialValue: slots.any((c) => c.index == tx.channel)
                      ? tx.channel
                      : null,
                  decoration: InputDecoration(labelText: l.drvTxChannel),
                  items: [
                    for (final c in slots)
                      DropdownMenuItem(
                        value: c.index,
                        child: Text(
                          c.name.isEmpty
                              ? l.auChannelN(c.index)
                              : '${l.auChannelN(c.index)} · ${c.name}',
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) tx.setChannel(v);
                  },
                ),
              const SizedBox(height: NxSpace.xs),
              SegmentedButton<TxTestMode>(
                key: const ValueKey('drive-tx-mode'),
                segments: [
                  ButtonSegment(
                    value: TxTestMode.newGround,
                    label: Text(l.drvTxModeNew),
                  ),
                  ButtonSegment(
                    value: TxTestMode.retest,
                    label: Text(l.drvTxModeRetest),
                  ),
                ],
                selected: {tx.mode},
                onSelectionChanged: (v) => tx.setMode(v.first),
              ),
              Text(
                l.drvTxModeSub,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: NxSpace.xs),
              Semantics(
                liveRegion: true,
                child: Text(switch (tx.pause) {
                  _ when tx.waiting => l.drvTxWaiting,
                  TxTestPause.busyChannel => l.drvCheckBusy(
                    BastionDriveTxTest.maxChannelUtilization.round(),
                  ),
                  TxTestPause.roughFix => l.drvTxRough,
                  _ => l.drvTxReady,
                }, key: const ValueKey('drive-tx-status')),
              ),
            ],
            if (results.isNotEmpty)
              Text(
                l.drvTxResults(heard, results.length - heard),
                key: const ValueKey('drive-tx-results'),
              ),
          ],
        ),
      ),
    );
  }

  /// Which nodes passed packets on to this radio on [trip].
  Widget _relayCard(BuildContext context, DriveTrip trip) {
    final radio = widget.radio;
    final stats = BastionRelayStats.build(
      log.samplesOf(trip: trip.id),
      knownNodes: [for (final n in radio.nodes) n.num],
    );
    String who(RelayStat r) {
      final names = [for (final n in r.candidates) radio.nodeName(n)];
      if (names.isEmpty) {
        return l.drvRelayUnknown(r.relayByte.toRadixString(16).padLeft(2, '0'));
      }
      return names.length == 1
          ? names.single
          : l.drvRelayOneOf(names.join(', '));
    }

    return Card(
      key: const ValueKey('drive-relays'),
      child: ExpansionTile(
        title: Text(l.drvRelayTitle),
        childrenPadding: const EdgeInsets.fromLTRB(
          NxSpace.md,
          0,
          NxSpace.md,
          NxSpace.md,
        ),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l.drvRelaySub, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: NxSpace.xs),
          if (stats.isEmpty)
            Text(l.drvRelayEmpty)
          else
            for (final r in stats)
              ListTile(
                key: ValueKey('drive-relay-${r.relayByte}'),
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  r.certain ? Icons.cell_tower : Icons.help_outline,
                ),
                title: Text(who(r)),
                subtitle: Text(
                  l.drvRelayLine(
                    r.packets,
                    r.meanSnr?.toStringAsFixed(1) ?? '—',
                  ),
                ),
              ),
        ],
      ),
    );
  }

  static IconData _checkIcon(DriveCheckOutcome o) => switch (o) {
    DriveCheckOutcome.twoWay => Icons.check_circle,
    DriveCheckOutcome.answeredRelayed => Icons.alt_route,
    DriveCheckOutcome.noAnswer => Icons.cancel_outlined,
  };

  /// The optional check: off by default, explained before it's turned on.
  Widget _checkCard(BuildContext context) {
    final check = widget.radio.driveCheck;
    final candidates = check.candidates;
    final results = check.results;
    int count(DriveCheckOutcome o) =>
        results.where((r) => r.outcome == o).length;
    return Card(
      key: const ValueKey('drive-check'),
      child: Padding(
        padding: const EdgeInsets.all(NxSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              key: const ValueKey('drive-check-switch'),
              contentPadding: EdgeInsets.zero,
              title: Text(l.drvCheck),
              subtitle: Text(l.drvCheckSub),
              value: check.enabled,
              onChanged: (v) => check.setEnabled(v),
            ),
            if (check.enabled) ...[
              if (candidates.isEmpty)
                Text(l.drvCheckNoCandidates)
              else
                DropdownButtonFormField<int>(
                  key: const ValueKey('drive-check-target'),
                  initialValue: candidates.contains(check.target)
                      ? check.target
                      : null,
                  decoration: InputDecoration(labelText: l.drvCheckTarget),
                  items: [
                    for (final n in candidates)
                      DropdownMenuItem(
                        value: n,
                        child: Text(widget.radio.nodeName(n)),
                      ),
                  ],
                  onChanged: check.setTarget,
                ),
              const SizedBox(height: NxSpace.xs),
              Semantics(
                liveRegion: true,
                child: Text(switch (check.pause) {
                  _ when check.waiting => l.drvCheckWaiting,
                  _ when check.target == null => l.drvCheckPickTarget,
                  DriveCheckPause.busyChannel => l.drvCheckBusy(
                    BastionDriveCheck.maxChannelUtilization.round(),
                  ),
                  DriveCheckPause.noTarget => l.drvCheckPickTarget,
                  DriveCheckPause.noDrive => l.drvCheckPickTarget,
                  null => l.drvCheckReady,
                }),
              ),
            ],
            if (results.isNotEmpty)
              Text(
                l.drvCheckResults(
                  count(DriveCheckOutcome.twoWay),
                  count(DriveCheckOutcome.answeredRelayed),
                  count(DriveCheckOutcome.noAnswer),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _testSpot(int node) =>
      _run(() => widget.radio.testSignalHere(node));

  /// One check from where the phone is now, with or without a drive.
  Widget _spotCard(BuildContext context) {
    final radio = widget.radio;
    final check = radio.driveCheck;
    final candidates = radio.isReady
        ? [for (final n in radio.spotCandidates) n.num]
        : const <int>[];
    final node = candidates.contains(_spotNode)
        ? _spotNode
        : candidates.firstOrNull;
    final last = check.lastSpot;
    return Card(
      key: const ValueKey('drive-spot'),
      child: Padding(
        padding: const EdgeInsets.all(NxSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l.drvSpotTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: NxSpace.xs),
            Text(l.drvSpotSub),
            const SizedBox(height: NxSpace.sm),
            if (!radio.isReady)
              Text(l.drvSpotNotConnected)
            else if (candidates.isEmpty)
              Text(l.drvSpotNone)
            else ...[
              DropdownButtonFormField<int>(
                key: const ValueKey('drive-spot-node'),
                initialValue: node,
                decoration: InputDecoration(labelText: l.drvCheckTarget),
                items: [
                  for (final n in candidates)
                    DropdownMenuItem(value: n, child: Text(radio.nodeName(n))),
                ],
                onChanged: (v) => setState(() => _spotNode = v),
              ),
              const SizedBox(height: NxSpace.xs),
              FilledButton.tonalIcon(
                key: const ValueKey('drive-spot-test'),
                onPressed: _busy || check.waiting || node == null
                    ? null
                    : () => _testSpot(node),
                icon: const Icon(Icons.network_check),
                label: Text(l.drvSpotTitle),
              ),
            ],
            if (check.waiting || last != null) ...[
              const SizedBox(height: NxSpace.xs),
              Semantics(
                liveRegion: true,
                child: Row(
                  children: [
                    if (!check.waiting && last != null) ...[
                      Icon(_checkIcon(last.outcome), size: 20),
                      const SizedBox(width: NxSpace.xs),
                    ],
                    Expanded(
                      child: Text(
                        check.waiting || last == null
                            ? l.drvCheckWaiting
                            : _spotText(last),
                        key: const ValueKey('drive-spot-result'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _spotText(DriveCheckResult r) {
    final name = widget.radio.nodeName(r.node);
    return switch (r.outcome) {
      DriveCheckOutcome.twoWay => l.drvSpotTwoWay(name),
      DriveCheckOutcome.answeredRelayed => l.drvSpotRelayed(name),
      DriveCheckOutcome.noAnswer => l.drvSpotNoAnswer(name),
    };
  }

  Widget _exportCard(BuildContext context, DriveTrip trip) => Card(
    key: const ValueKey('drive-export'),
    child: Padding(
      padding: const EdgeInsets.all(NxSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l.drvExport, style: Theme.of(context).textTheme.titleSmall),
          SwitchListTile(
            key: const ValueKey('drive-trim'),
            contentPadding: EdgeInsets.zero,
            title: Text(l.drvTrim),
            subtitle: Text(l.drvTrimSub),
            value: _trim,
            onChanged: (v) => setState(() => _trim = v),
          ),
          Wrap(
            spacing: NxSpace.xs,
            runSpacing: NxSpace.xs,
            children: [
              for (final (format, label) in [
                (DriveExportFormat.gpx, 'GPX'),
                (DriveExportFormat.kml, 'KML'),
                (DriveExportFormat.csv, 'CSV'),
                (DriveExportFormat.geojson, 'GeoJSON'),
                (DriveExportFormat.drive, l.drvDriveFile),
              ])
                OutlinedButton(
                  key: ValueKey('drive-export-${format.name}'),
                  onPressed: _busy ? null : () => _export(trip, format),
                  child: Text(label),
                ),
            ],
          ),
        ],
      ),
    ),
  );

  Future<void> _export(DriveTrip trip, DriveExportFormat format) async {
    final messenger = ScaffoldMessenger.of(context);
    final export = DriveExport.of(
      log,
      trip,
      trimMeters: _trim ? DriveExport.defaultTrimMeters : 0,
    );
    if (export.samples.isEmpty &&
        export.points.isEmpty &&
        export.tests.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text(l.drvExportEmpty)));
      return;
    }
    await _run(
      () => widget.share(
        export.fileName(format),
        export.write(format),
        format.mimeType,
      ),
    );
  }

  Future<void> _import() async {
    final messenger = ScaffoldMessenger.of(context);
    final l = this.l;
    String? text;
    try {
      text = await widget.pick();
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(l.drvImportUnreadable)));
      return;
    }
    if (text == null) return;
    final DriveFile file;
    try {
      file = DriveFile.parse(text);
    } on FormatException catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(l.drvImportBad(e.message))),
      );
      return;
    }
    await _run(() async {
      final trip = await log.importTrip(
        name: l.drvImportedName(file.name),
        started: file.started,
        ended: file.ended,
        points: file.points,
        samples: file.samples,
        tests: file.tests,
        settings: file.settings,
      );
      if (mounted) setState(() => _shown = trip.id);
      messenger.showSnackBar(
        SnackBar(content: Text(l.drvImported(file.samples.length))),
      );
    });
  }

  Widget _guide(BuildContext context) => Card(
    child: ExpansionTile(
      key: const ValueKey('drive-guide'),
      title: Text(l.drvGuide),
      childrenPadding: const EdgeInsets.fromLTRB(
        NxSpace.md,
        0,
        NxSpace.md,
        NxSpace.md,
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (title, body) in [
          (l.drvGuideDirectTitle, l.drvGuideDirect),
          (l.drvGuideListenTitle, l.drvGuideListen),
          (l.drvGuideAntennaTitle, l.drvGuideAntenna),
          (l.drvGuidePrivacyTitle, l.drvGuidePrivacy),
        ]) ...[
          const SizedBox(height: NxSpace.xs),
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          Text(body),
        ],
      ],
    ),
  );
}

/// Owns its text box, so the box outlives the closing animation.
class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.name});
  final String name;
  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _controller = TextEditingController(text: widget.name);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l.drvRename),
      content: TextField(
        key: const ValueKey('drive-rename-field'),
        controller: _controller,
        autofocus: true,
        maxLength: 60,
        decoration: InputDecoration(labelText: l.drvName),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.commonCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: Text(l.drvSave),
        ),
      ],
    );
  }
}
