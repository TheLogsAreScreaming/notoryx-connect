import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'l10n/generated/app_localizations.dart';
import 'services/bastion_coverage_share.dart';
import 'services/bastion_coverage_upload.dart';
import 'services/bastion_drive_log.dart';
import 'theme/notoryx_tokens.dart';

/// Sharing one finished drive with the public coverage map: the switch
/// that turns sharing on (after saying what is sent), the upload button,
/// the mapper name and erasing.
class DriveCoverageCard extends StatefulWidget {
  const DriveCoverageCard({super.key, required this.trip, this.upload});

  final DriveTrip trip;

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
    if (old.trip.id != widget.trip.id) _message = null;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  /// What uploading would send, or null when the grid can't be worked out
  /// on this device.
  CoverageDraft? _draft() {
    try {
      return upload.draftOf(widget.trip.id);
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

  Future<void> _send() async {
    await upload.setMapperName(_name.text);
    final result = await upload.uploadTrip(widget.trip.id);
    if (!mounted) return;
    setState(
      () => _message = switch (result.problem) {
        null => l.drvCovUploaded(result.stored),
        CoverageUploadProblem.offline => l.drvCovOffline,
        CoverageUploadProblem.refused => l.drvCovRefused,
        _ => l.drvCovNothing,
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
      final draft = on ? _draft() : null;
      final sent = upload.uploadOf(widget.trip.id);
      final message = _message;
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
                subtitle: Text(on ? l.drvCovSwitchOn : l.drvCovSwitchOff),
                value: on,
                onChanged: upload.busy ? null : (v) => unawaited(_switch(v)),
              ),
              if (on) ...[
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
                const SizedBox(height: NxSpace.sm),
                TextField(
                  key: const ValueKey('coverage-name'),
                  controller: _name,
                  maxLength: BastionCoverageUpload.mapperNameLength,
                  decoration: InputDecoration(
                    labelText: l.drvCovName,
                    helperText: l.drvCovNameHelp,
                    helperMaxLines: 3,
                  ),
                ),
                const SizedBox(height: NxSpace.xs),
                FilledButton.icon(
                  key: const ValueKey('coverage-upload'),
                  onPressed: upload.busy || draft == null || draft.isEmpty
                      ? null
                      : () => unawaited(_send()),
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: Text(l.drvCovUpload),
                ),
                if (sent != null)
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
              if (message != null)
                Padding(
                  padding: const EdgeInsets.only(top: NxSpace.xs),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(message, key: const ValueKey('coverage-message')),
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
