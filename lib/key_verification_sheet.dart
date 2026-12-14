import 'package:flutter/material.dart';

import 'l10n/generated/app_localizations.dart';
import 'services/bastion_key_verification.dart';
import 'services/meshtastic_radio_coordinator.dart';
import 'theme/notoryx_theme.dart';
import 'theme/nx_components.dart';

/// Opens the key verification sheet for the radio's current step.
Future<void> showKeyVerificationSheet(BuildContext context, MeshtasticRadioCoordinator radio) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => KeyVerificationSheet(radio: radio),
    );

/// Walks the person through key verification as the radio asks: read out a
/// number, type the other radio's number, then compare characters.
class KeyVerificationSheet extends StatefulWidget {
  const KeyVerificationSheet({super.key, required this.radio});
  final MeshtasticRadioCoordinator radio;

  @override
  State<KeyVerificationSheet> createState() => _KeyVerificationSheetState();
}

class _KeyVerificationSheetState extends State<KeyVerificationSheet> {
  final _number = TextEditingController();
  String? _numberError;
  bool _sending = false;

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  Future<void> _run(Future<bool> Function() action, {bool closeOnSuccess = false}) async {
    setState(() => _sending = true);
    final ok = await action();
    if (!mounted) return;
    setState(() => _sending = false);
    if (ok && closeOnSuccess) Navigator.of(context).pop();
  }

  Future<void> _cancel() async {
    final navigator = Navigator.of(context);
    await widget.radio.cancelKeyVerification();
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final type = Theme.of(context).textTheme;
    return AnimatedBuilder(
      animation: widget.radio,
      builder: (context, _) {
        final radio = widget.radio;
        final step = radio.keyVerification;
        final target = radio.keyVerificationTarget;
        final name = step?.remoteName.isNotEmpty ?? false
            ? step!.remoteName
            : target == null
                ? '?'
                : radio.nodeName(target);
        final problem = radio.keyVerificationProblem;
        final cancel = TextButton(
          key: const ValueKey('kv-cancel'),
          onPressed: _sending ? null : _cancel,
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        );
        final body = <Widget>[
          Text(l.kvTitle, style: type.titleLarge),
          const SizedBox(height: 12),
          if (problem != null) ...[
            NxBanner(tone: NxTone.danger, message: problem),
            const SizedBox(height: 12),
          ],
          ...switch (step) {
            // Ended without an answer (timed out or the radio refused):
            // nothing to wait for, only the reason and a way out.
            null when target == null && problem != null => [
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    key: const ValueKey('kv-close'),
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(MaterialLocalizations.of(context).closeButtonLabel),
                  ),
                ),
              ],
            null => [
                Row(children: [
                  const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 12),
                  Expanded(child: Text(l.kvWaiting(name))),
                ]),
                const SizedBox(height: 16),
                Align(alignment: AlignmentDirectional.centerEnd, child: cancel),
              ],
            KeyVerificationShowNumber(:final digits) => [
                Text(l.kvShowNumber(name)),
                const SizedBox(height: 12),
                Center(
                  child: Semantics(
                    label: digits.replaceAll(' ', '').split('').join(' '),
                    excludeSemantics: true,
                    child: Text(digits,
                        key: const ValueKey('kv-number'),
                        style: type.displayMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                  ),
                ),
                const SizedBox(height: 8),
                Text(l.kvShowNumberHelp, style: type.bodySmall),
                const SizedBox(height: 16),
                Align(alignment: AlignmentDirectional.centerEnd, child: cancel),
              ],
            KeyVerificationEnterNumber() => [
                Text(l.kvEnterNumber(name)),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('kv-number-field'),
                  controller: _number,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  maxLength: 7,
                  decoration: InputDecoration(labelText: l.kvNumberLabel, errorText: _numberError),
                ),
                const SizedBox(height: 8),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  cancel,
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('kv-send'),
                    onPressed: _sending
                        ? null
                        : () {
                            final number = BastionKeyVerification.parseNumber(_number.text);
                            setState(() => _numberError = number == null ? l.kvNumberInvalid : null);
                            if (number != null) _run(() => radio.provideSecurityNumber(number));
                          },
                    child: Text(l.kvSend),
                  ),
                ]),
              ],
            KeyVerificationCompare(:final characters) => [
                Text(l.kvCompare(name)),
                const SizedBox(height: 12),
                Center(
                  child: SelectableText(characters,
                      key: const ValueKey('kv-characters'),
                      style: type.headlineMedium?.copyWith(letterSpacing: 4)),
                ),
                const SizedBox(height: 8),
                Text(l.kvCompareHelp, style: type.bodySmall),
                const SizedBox(height: 16),
                Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: [
                  OutlinedButton(
                    key: const ValueKey('kv-no-match'),
                    onPressed: _sending
                        ? null
                        : () => _run(() => radio.finishKeyVerification(matches: false), closeOnSuccess: true),
                    child: Text(l.kvNoMatch),
                  ),
                  FilledButton(
                    key: const ValueKey('kv-match'),
                    onPressed: _sending
                        ? null
                        : () => _run(() => radio.finishKeyVerification(matches: true), closeOnSuccess: true),
                    child: Text(l.kvMatch),
                  ),
                ]),
              ],
          },
        ];
        return SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: body),
          ),
        );
      },
    );
  }
}
