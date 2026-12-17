import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'l10n/generated/app_localizations.dart';
import 'services/bastion_coverage_share.dart';
import 'services/bastion_coverage_upload.dart';
import 'services/bastion_drive_log.dart';
import 'theme/notoryx_tokens.dart';

/// Sharing drives with the public coverage map: the switch that turns
/// sharing on (after saying what is sent), uploading the drive on screen
/// or every unsent drive, always uploading, the mapper name and erasing.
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
  String? _message;

  BastionCoverageUpload get upload =>
      widget.upload ?? BastionCoverageUpload.instance;
  AppLocalizations get l => AppLocalizations.of(context);

  @override
  void initState() {
    super.initState();
    _name.text = upload.mapperName;
  }

  @override
  void didUpdateWidget(DriveCoverageCard old) {
    super.didUpdateWidget(old);
    if (old.trip?.id != widget.trip?.id) _message = null;
  }

  @override
  void dispose() {
    _name.dispose();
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
    null => l.drvCovUploaded(result.stored),
    CoverageUploadProblem.offline => l.drvCovOffline,
    CoverageUploadProblem.refused => l.drvCovRefused,
    _ => l.drvCovNothing,
  };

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
                  else
                    Text(l.drvCovReady(draft.cells)),
                  if (draft != null && draft.trimmed + draft.notDirect > 0)
                    Text(
                      l.drvCovLeftOut(draft.trimmed, draft.notDirect),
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
