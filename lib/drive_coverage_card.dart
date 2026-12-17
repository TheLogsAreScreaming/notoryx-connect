import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'l10n/generated/app_localizations.dart';
import 'services/bastion_coverage_share.dart';
import 'services/bastion_coverage_upload.dart';
import 'services/bastion_drive_log.dart';
import 'theme/notoryx_tokens.dart';

/// Sharing drives with the public coverage map: the switch that turns
/// sharing on (after saying what is sent), uploading the drive on screen
/// or every unsent drive, always uploading, the mapper name, the
/// leaderboard, a link to the drive on screen, and erasing.
class DriveCoverageCard extends StatefulWidget {
  const DriveCoverageCard({super.key, this.trip, this.upload});

  /// The drive on screen. Its own upload button shows once it is finished.
  final DriveTrip? trip;

  /// Defaults to [BastionCoverageUpload.instance].
  final BastionCoverageUpload? upload;

  @override
  State<DriveCoverageCard> createState() => _DriveCoverageCardState();
}

class _DriveCoverageCardState extends State<DriveCoverageCard> {
  final _name = TextEditingController();
  final _handle = TextEditingController();
  String? _message;

  BastionCoverageUpload get upload =>
      widget.upload ?? BastionCoverageUpload.instance;
  AppLocalizations get l => AppLocalizations.of(context);

  @override
  void initState() {
    super.initState();
    _name.text = upload.mapperName;
    _handle.text = upload.boardHandle;
    _handle.addListener(_handleChanged);
  }

  void _handleChanged() => setState(() {});

  @override
  void didUpdateWidget(DriveCoverageCard old) {
    super.didUpdateWidget(old);
    if (old.trip?.id != widget.trip?.id) _message = null;
  }

  @override
  void dispose() {
    _name.dispose();
    _handle
      ..removeListener(_handleChanged)
      ..dispose();
    super.dispose();
  }

  /// What uploading would send, or null when the grid can't be worked out
  /// on this device.
  CoverageDraft? _draft(DriveTrip trip) {
    try {
      return upload.draftOf(trip.id);
    } catch (_) {
      return null;
    }
  }

  Future<void> _switch(bool on) async {
    if (!on) {
      await upload.setEnabled(false);
      return;
    }
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final l = AppLocalizations.of(context);
        return AlertDialog(
          key: const ValueKey('coverage-consent'),
          title: Text(l.drvCovConsentTitle),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.drvCovConsentSends),
                const SizedBox(height: NxSpace.sm),
                Text(l.drvCovConsentNever),
                const SizedBox(height: NxSpace.sm),
                Text(l.drvCovConsentEnds(coverageTrimCells)),
                const SizedBox(height: NxSpace.sm),
                Text(l.drvCovConsentPublic),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l.drvCovNotNow),
            ),
            FilledButton(
              key: const ValueKey('coverage-agree'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.drvCovTurnOn),
            ),
          ],
        );
      },
    );
    if (agreed == true) await upload.setEnabled(true);
  }

  String _said(CoverageUploadResult result) => switch (result.problem) {
    null =>
      result.tests > 0
          ? '${l.drvCovUploaded(result.stored)} ${l.drvCovTestsKept(result.tests)}'
          : l.drvCovUploaded(result.stored),
    CoverageUploadProblem.offline => l.drvCovOffline,
    CoverageUploadProblem.refused => l.drvCovRefused,
    _ => l.drvCovNothing,
  };

  /// What to say after a leaderboard or link request, when it failed.
  String _failed(CoverageRequestOutcome outcome) => switch (outcome) {
    CoverageRequestOutcome.handleTaken => l.drvCovBoardTaken,
    CoverageRequestOutcome.handleLooksLikeNode => l.drvCovBoardNodeId,
    CoverageRequestOutcome.notUploaded => l.drvCovLinkNeedsUpload,
    CoverageRequestOutcome.tooMany => l.drvCovTooMany,
    CoverageRequestOutcome.offline => l.drvCovOffline,
    CoverageRequestOutcome.sharingOff => l.drvCovSwitchOff,
    CoverageRequestOutcome.ok ||
    CoverageRequestOutcome.refused => l.drvCovRefused,
  };

  Future<void> _board(bool join) async {
    final outcome = join
        ? await upload.joinBoard(_handle.text)
        : await upload.leaveBoard();
    if (!mounted) return;
    setState(() {
      if (outcome == CoverageRequestOutcome.ok) {
        _handle.text = upload.boardHandle;
        _message = join ? l.drvCovBoardJoined : l.drvCovBoardLeft;
      } else {
        _message = _failed(outcome);
      }
    });
  }

  Future<void> _makeLink(DriveTrip trip) async {
    final outcome = await upload.createLink(trip.id);
    if (!mounted) return;
    setState(
      () => _message = outcome == CoverageRequestOutcome.ok
          ? l.drvCovLinkMade
          : _failed(outcome),
    );
  }

  Future<void> _copyDriveLink(CoverageDriveLink link) async {
    final messenger = ScaffoldMessenger.of(context);
    final copied = l.drvCovLinkCopiedDrive;
    await Clipboard.setData(ClipboardData(text: link.url));
    messenger.showSnackBar(SnackBar(content: Text(copied)));
  }

  Future<void> _shareDriveLink(DriveTrip trip, CoverageDriveLink link) async {
    try {
      await SharePlus.instance.share(
        ShareParams(uri: Uri.parse(link.url), subject: trip.name),
      );
    } catch (_) {
      // No share sheet here; copying still works.
      await _copyDriveLink(link);
    }
  }

  Future<void> _revokeLink(DriveTrip trip) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) {
        final l = AppLocalizations.of(context);
        return AlertDialog(
          title: Text(l.drvCovLinkRevokeQ),
          content: Text(l.drvCovLinkRevokeBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            FilledButton(
              key: const ValueKey('coverage-link-revoke-confirm'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.drvCovLinkRevoke),
            ),
          ],
        );
      },
    );
    if (sure != true) return;
    final outcome = await upload.revokeLink(trip.id);
    if (!mounted) return;
    setState(
      () => _message = outcome == CoverageRequestOutcome.ok
          ? l.drvCovLinkRevoked
          : _failed(outcome),
    );
  }

  /// The link to [trip]: a button to make one, or the link with copy,
  /// share and take down.
  Widget _linkSection(DriveTrip trip, {required bool on}) {
    final link = upload.linkOf(trip.id);
    final busy = upload.busy;
    if (link == null) {
      return Column(
        key: const ValueKey('coverage-drive-link'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              key: const ValueKey('coverage-link-make'),
              onPressed: busy || !on ? null : () => unawaited(_makeLink(trip)),
              icon: const Icon(Icons.add_link),
              label: Text(l.drvCovLinkMake),
            ),
          ),
          Text(l.drvCovLinkHelp, style: Theme.of(context).textTheme.bodySmall),
        ],
      );
    }
    return Column(
      key: const ValueKey('coverage-drive-link'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SelectableText(link.url, key: const ValueKey('coverage-link-url')),
        Wrap(
          spacing: NxSpace.xs,
          runSpacing: NxSpace.xs,
          children: [
            TextButton.icon(
              key: const ValueKey('coverage-link-copy'),
              onPressed: () => unawaited(_copyDriveLink(link)),
              icon: const Icon(Icons.copy),
              label: Text(l.drvCovLinkCopy),
            ),
            TextButton.icon(
              key: const ValueKey('coverage-link-share'),
              onPressed: () => unawaited(_shareDriveLink(trip, link)),
              icon: const Icon(Icons.share),
              label: Text(l.drvCovLinkShare),
            ),
            // Always offered, so a link can be taken down after sharing
            // is switched off.
            TextButton.icon(
              key: const ValueKey('coverage-link-revoke'),
              onPressed: busy ? null : () => unawaited(_revokeLink(trip)),
              icon: const Icon(Icons.link_off),
              label: Text(l.drvCovLinkRevoke),
            ),
          ],
        ),
      ],
    );
  }

  /// Joining the leaderboard under a handle of its own, off by default.
  /// Shown while sharing is off only to someone still listed, so they can
  /// leave.
  List<Widget> _boardSection() {
    final joined = upload.boardJoined;
    final busy = upload.busy;
    final clean = BastionCoverageUpload.cleanHandle(_handle.text);
    return [
      SwitchListTile(
        key: const ValueKey('coverage-board'),
        contentPadding: EdgeInsets.zero,
        title: Text(l.drvCovBoard),
        subtitle: Text(
          joined
              ? l.drvCovBoardOn(
                  upload.boardHandle.isEmpty
                      ? l.drvCovBoardUnnamed
                      : upload.boardHandle,
                )
              : l.drvCovBoardOff,
        ),
        value: joined,
        onChanged: busy ? null : (v) => unawaited(_board(v)),
      ),
      TextField(
        key: const ValueKey('coverage-board-handle'),
        controller: _handle,
        maxLength: BastionCoverageUpload.boardHandleLength,
        decoration: InputDecoration(
          labelText: l.drvCovBoardHandle,
          helperText: l.drvCovBoardHandleHelp,
          helperMaxLines: 4,
        ),
      ),
      if (joined && clean != upload.boardHandle)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: const ValueKey('coverage-board-save'),
            onPressed: busy || !upload.enabled
                ? null
                : () => unawaited(_board(true)),
            icon: const Icon(Icons.save_outlined),
            label: Text(l.drvCovBoardSave),
          ),
        ),
    ];
  }

  Future<void> _send(DriveTrip trip) async {
    await upload.setMapperName(_name.text);
    final result = await upload.uploadTrip(trip.id);
    if (!mounted) return;
    setState(() => _message = _said(result));
  }

  Future<void> _sendAll() async {
    await upload.setMapperName(_name.text);
    final result = await upload.uploadUnsent();
    if (!mounted) return;
    setState(
      () => _message = switch (result.problem) {
        null => l.drvCovAllUploaded(result.drives, result.stored),
        CoverageUploadProblem.offline => l.drvCovOffline,
        _ => l.drvCovRefused,
      },
    );
  }

  Future<void> _erase() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) {
        final l = AppLocalizations.of(context);
        return AlertDialog(
          title: Text(l.drvCovEraseQ),
          content: Text(l.drvCovEraseBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            FilledButton(
              key: const ValueKey('coverage-erase-confirm'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.drvCovErase),
            ),
          ],
        );
      },
    );
    if (sure != true) return;
    final erased = await upload.eraseUploads();
    if (!mounted) return;
    setState(
      () => _message = erased == null
          ? l.drvCovEraseFailed
          : l.drvCovErased(erased),
    );
  }

  Future<void> _copyLink() async {
    final messenger = ScaffoldMessenger.of(context);
    final copied = l.drvCovLinkCopied;
    await Clipboard.setData(const ClipboardData(text: coverageMapUrl));
    messenger.showSnackBar(SnackBar(content: Text(copied)));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: upload,
    builder: (context, _) {
      final on = upload.enabled;
      final shown = widget.trip;
      final trip = shown != null && !shown.running ? shown : null;
      final draft = on && trip != null ? _draft(trip) : null;
      final sent = trip == null ? null : upload.uploadOf(trip.id);
      final unsent = on ? upload.unsentTrips.length : 0;
      // A link is offered once the drive went up; drives sent before
      // drive ids existed are told to upload again.
      final showLink =
          trip != null &&
          sent != null &&
          (on
              ? sent.stored > 0 || upload.tripIdOf(trip.id) != null
              : upload.linkOf(trip.id) != null);
      final auto = upload.lastAuto;
      final message =
          _message ?? (on && auto != null ? _said(auto.result) : null);
      return Card(
        key: const ValueKey('drive-coverage'),
        child: Padding(
          padding: const EdgeInsets.all(NxSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l.drvCovTitle,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              SwitchListTile(
                key: const ValueKey('coverage-switch'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.drvCovSwitch),
                subtitle: Text(
                  !on
                      ? l.drvCovSwitchOff
                      : upload.autoUpload
                      ? l.drvCovSwitchOnAuto
                      : l.drvCovSwitchOn,
                ),
                value: on,
                onChanged: upload.busy ? null : (v) => unawaited(_switch(v)),
              ),
              if (on) ...[
                if (trip != null) ...[
                  if (draft == null)
                    Text(l.drvCovUnavailable)
                  else if (draft.isEmpty)
                    Text(l.drvCovNothing)
                  else ...[
                    Text(l.drvCovReady(draft.cells)),
                    if (draft.testCount > 0)
                      Text(l.drvCovTestsReady(draft.testCount)),
                  ],
                  if (draft != null && draft.trimmed + draft.notDirect > 0)
                    Text(
                      l.drvCovLeftOut(draft.trimmed, draft.notDirect),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  if (draft != null && draft.testsTrimmed > 0)
                    Text(
                      l.drvCovTestsLeftOut(draft.testsTrimmed),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  const SizedBox(height: NxSpace.xs),
                  FilledButton.icon(
                    key: const ValueKey('coverage-upload'),
                    onPressed: upload.busy || draft == null || draft.isEmpty
                        ? null
                        : () => unawaited(_send(trip)),
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: Text(l.drvCovUpload),
                  ),
                  if (sent != null && sent.stored > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: NxSpace.xs),
                      child: Text(
                        l.drvCovSent(
                          MaterialLocalizations.of(
                            context,
                          ).formatShortDate(sent.time.toLocal()),
                        ),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  if (showLink)
                    Padding(
                      padding: const EdgeInsets.only(top: NxSpace.xs),
                      child: _linkSection(trip, on: on),
                    ),
                ],
                if (unsent > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: NxSpace.xs),
                    child: OutlinedButton.icon(
                      key: const ValueKey('coverage-upload-all'),
                      onPressed: upload.busy
                          ? null
                          : () => unawaited(_sendAll()),
                      icon: const Icon(Icons.cloud_sync_outlined),
                      label: Text(l.drvCovUploadAll(unsent)),
                    ),
                  ),
                if (upload.waitingToRetry case final waiting
                    when waiting.isNotEmpty)
                  Padding(
                    key: const ValueKey('coverage-retry'),
                    padding: const EdgeInsets.only(top: NxSpace.xs),
                    child: Semantics(
                      liveRegion: true,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            l.drvCovRetryWaiting(
                              waiting.length,
                              upload.retryAt == null
                                  ? '—'
                                  : MaterialLocalizations.of(
                                      context,
                                    ).formatTimeOfDay(
                                      TimeOfDay.fromDateTime(
                                        upload.retryAt!.toLocal(),
                                      ),
                                    ),
                            ),
                          ),
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton.icon(
                              key: const ValueKey('coverage-retry-now'),
                              onPressed: upload.busy
                                  ? null
                                  : () => unawaited(upload.retryNow()),
                              icon: const Icon(Icons.refresh),
                              label: Text(l.drvCovRetryNow),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                SwitchListTile(
                  key: const ValueKey('coverage-auto'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(l.drvCovAuto),
                  subtitle: Text(l.drvCovAutoSub),
                  value: upload.autoUpload,
                  onChanged: (v) => unawaited(upload.setAutoUpload(v)),
                ),
                TextField(
                  key: const ValueKey('coverage-name'),
                  controller: _name,
                  maxLength: BastionCoverageUpload.mapperNameLength,
                  onSubmitted: (v) => unawaited(upload.setMapperName(v)),
                  onTapOutside: (_) {
                    unawaited(upload.setMapperName(_name.text));
                    FocusManager.instance.primaryFocus?.unfocus();
                  },
                  decoration: InputDecoration(
                    labelText: l.drvCovName,
                    helperText: l.drvCovNameHelp,
                    helperMaxLines: 3,
                  ),
                ),
              ],
              if (on || upload.boardJoined) ..._boardSection(),
              // With sharing off, a live link still shows so it can be
              // taken down.
              if (!on && trip != null && showLink)
                Padding(
                  padding: const EdgeInsets.only(top: NxSpace.xs),
                  child: _linkSection(trip, on: on),
                ),
              if (message != null)
                Padding(
                  padding: const EdgeInsets.only(top: NxSpace.xs),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      message,
                      key: const ValueKey('coverage-message'),
                    ),
                  ),
                ),
              const SizedBox(height: NxSpace.xs),
              Wrap(
                spacing: NxSpace.xs,
                runSpacing: NxSpace.xs,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('coverage-link'),
                    onPressed: () => unawaited(_copyLink()),
                    icon: const Icon(Icons.link),
                    label: Text(l.drvCovCopyLink),
                  ),
                  // Always offered, so uploads can be removed after
                  // sharing is switched off.
                  OutlinedButton.icon(
                    key: const ValueKey('coverage-erase'),
                    onPressed: upload.busy ? null : () => unawaited(_erase()),
                    icon: const Icon(Icons.delete_outline),
                    label: Text(l.drvCovErase),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}
