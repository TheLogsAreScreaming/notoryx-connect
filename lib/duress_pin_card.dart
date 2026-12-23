import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'l10n/generated/app_localizations.dart';
import 'services/bastion_app_lock.dart';
import 'services/meshtastic_radio_coordinator.dart';

/// App PIN and duress PIN, under the app lock in Privacy.
///
/// The duress PIN opens the app exactly like the app PIN, and quietly sends
/// an SOS or a message to the trip contacts. This card is the only place
/// that shows a silent SOS is running, and the only place to stop it, and
/// only after the owner confirms with the phone's lock or the app PIN.
class DuressPinCard extends StatefulWidget {
  const DuressPinCard({super.key, required this.lock, required this.radio});
  final BastionAppLock lock;
  final MeshtasticRadioCoordinator radio;
  @override
  State<DuressPinCard> createState() => _DuressPinCardState();
}

class _DuressPinCardState extends State<DuressPinCard> {
  late final _message = TextEditingController(text: widget.lock.duressMessage);
  String? _status;

  /// The owner confirmed, so the alert status shows. Forgotten when the
  /// page closes.
  bool _revealed = false;

  AppLocalizations get l => AppLocalizations.of(context);

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  /// Asks for a new PIN twice; null when cancelled or the two differ.
  Future<String?> _askPin(String title) async {
    final first = TextEditingController();
    final second = TextEditingController();
    String? error;
    final pin = await showDialog<String>(context: context, builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        Widget field(TextEditingController c, String label, Key key) => TextField(
          key: key,
          controller: c,
          obscureText: true,
          keyboardType: TextInputType.number,
          maxLength: 8,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(labelText: label, counterText: ''),
        );
        return AlertDialog(
          title: Text(title),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(l.pinRule),
            field(first, l.pinNew, const ValueKey('pin-new')),
            field(second, l.pinAgain, const ValueKey('pin-again')),
            if (error != null)
              Padding(padding: const EdgeInsets.only(top: 8),
                child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(l.commonCancel)),
            FilledButton(
              key: const ValueKey('pin-save'),
              onPressed: () {
                if (!BastionAppLock.pinPattern.hasMatch(first.text)) {
                  setState(() => error = l.pinRule);
                } else if (first.text != second.text) {
                  setState(() => error = l.pinMismatch);
                } else {
                  Navigator.pop(context, first.text);
                }
              },
              child: Text(l.pinSave),
            ),
          ],
        );
      },
    ));
    first.dispose();
    second.dispose();
    return pin;
  }

  Future<void> _run(Future<bool> Function() change) async {
    setState(() => _status = null);
    try {
      final changed = await change();
      if (mounted) setState(() => _status = changed ? null : l.pvLockUnchanged);
    } on ArgumentError catch (e) {
      if (mounted) setState(() => _status = e.message is String ? e.message as String : '$e');
    } on StateError catch (e) {
      if (mounted) setState(() => _status = e.message);
    }
  }

  /// The phone's own lock, or the app PIN where there is none.
  Future<bool> _confirmOwner() async {
    final lock = widget.lock;
    if (await lock.isAvailable()) return lock.confirmOwner(l.duressCheckReason);
    if (!mounted) return false;
    final pin = TextEditingController();
    final entered = await showDialog<String>(context: context, builder: (context) => AlertDialog(
      title: Text(l.duressCheckTitle),
      content: TextField(
        key: const ValueKey('duress-owner-pin'),
        controller: pin,
        obscureText: true,
        autofocus: true,
        keyboardType: TextInputType.number,
        maxLength: 8,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(labelText: l.pinTitle, counterText: ''),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l.commonCancel)),
        FilledButton(
          key: const ValueKey('duress-owner-ok'),
          onPressed: () => Navigator.pop(context, pin.text),
          child: Text(l.lockPinOpen),
        ),
      ],
    ));
    pin.dispose();
    if (entered == null || entered.isEmpty) return false;
    return lock.confirmOwner(l.duressCheckReason, pin: entered);
  }

  Future<void> _reveal() async {
    final ok = await _confirmOwner();
    if (!mounted) return;
    setState(() {
      _revealed = ok;
      _status = ok ? null : l.pvLockUnchanged;
    });
  }

  Future<void> _stopSilent() async {
    final sure = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: Text(l.duressStopQ),
      content: Text(l.duressStopBody),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l.commonCancel)),
        FilledButton(
          key: const ValueKey('duress-stop-confirm'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(l.duressStop),
        ),
      ],
    ));
    if (sure != true || !mounted) return;
    // Asked again: stopping a duress alert is the one thing an attacker
    // would want, so it needs the owner at that moment.
    if (!await _confirmOwner()) {
      if (mounted) setState(() => _status = l.pvLockUnchanged);
      return;
    }
    await widget.radio.trip.stopSos();
  }

  Future<void> _setPin() async {
    final pin = await _askPin(l.pinSetTitle);
    if (pin != null) await _run(() => widget.lock.setPin(pin, l.pinReason));
  }

  Future<void> _setDuress() async {
    final pin = await _askPin(l.duressSetTitle);
    if (pin != null) await _run(() => widget.lock.setDuressPin(pin, l.pinReason));
  }

  Future<void> _saveAlert(DuressAction action) async {
    try {
      await widget.lock.setDuressAlert(action, _message.text);
      if (mounted) setState(() => _status = l.duressSaved);
    } on ArgumentError {
      if (mounted) setState(() => _status = l.duressTooLong(duressMessageLimit));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.lock, widget.radio]),
    builder: (context, _) {
      final lock = widget.lock;
      final trip = widget.radio.trip;
      final silent = trip.sos.active && trip.sos.silent;
      final scheme = Theme.of(context).colorScheme;
      return Card(key: const ValueKey('duress-card'), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            key: const ValueKey('app-pin-tile'),
            leading: const Icon(Icons.pin_outlined),
            title: Text(l.pinTitle),
            subtitle: Text(lock.hasPin ? l.pinOnSub : l.pinOffSub),
            trailing: Wrap(spacing: 4, children: [
              TextButton(onPressed: _setPin, child: Text(lock.hasPin ? l.pinChange : l.pinSet)),
              if (lock.hasPin)
                TextButton(onPressed: () => _run(() => lock.setPin(null, l.pinReason)), child: Text(l.pinRemove)),
            ]),
          ),
          ListTile(
            key: const ValueKey('duress-pin-tile'),
            leading: const Icon(Icons.shield_outlined),
            title: Text(l.duressTitle),
            subtitle: Text(lock.hasDuressPin
                ? l.duressOnSub
                : lock.hasPin
                    ? l.duressOffSub
                    : '${l.duressOffSub} ${l.duressNeedsPin}'),
            enabled: lock.hasPin,
            trailing: Wrap(spacing: 4, children: [
              TextButton(
                key: const ValueKey('duress-set'),
                onPressed: lock.hasPin ? _setDuress : null,
                child: Text(lock.hasDuressPin ? l.pinChange : l.pinSet)),
              if (lock.hasDuressPin)
                TextButton(onPressed: () => _run(() => lock.setDuressPin(null, l.pinReason)), child: Text(l.pinRemove)),
            ]),
          ),
          if (lock.hasDuressPin) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(l.duressSendsLabel, style: Theme.of(context).textTheme.labelLarge),
            ),
            RadioGroup<DuressAction>(
              groupValue: lock.duressAction,
              onChanged: (a) => a == null ? null : _saveAlert(a),
              child: Column(children: [
                RadioListTile<DuressAction>(
                  key: const ValueKey('duress-sos'),
                  value: DuressAction.sos,
                  title: Text(l.duressSendsSos),
                  subtitle: Text(l.duressSendsSosSub),
                ),
                RadioListTile<DuressAction>(
                  key: const ValueKey('duress-message'),
                  value: DuressAction.message,
                  title: Text(l.duressSendsMessage),
                ),
              ]),
            ),
            if (lock.duressAction == DuressAction.message)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  key: const ValueKey('duress-message-text'),
                  controller: _message,
                  maxLength: duressMessageLimit,
                  maxLines: 2,
                  decoration: InputDecoration(labelText: l.duressMessageLabel),
                  onSubmitted: (_) => _saveAlert(DuressAction.message),
                  onTapOutside: (_) => _saveAlert(DuressAction.message),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Text(trip.plan.members.isEmpty && trip.plan.sosChannel < 0 ? l.duressNoContacts : l.duressHint,
                  style: Theme.of(context).textTheme.bodySmall),
            ),
          ],
          if (lock.hasDuressPin && !_revealed)
            ListTile(
              key: const ValueKey('duress-check'),
              leading: const Icon(Icons.visibility_outlined),
              title: Text(l.duressCheck),
              subtitle: Text(l.duressCheckSub),
              onTap: _reveal,
            ),
          if (_revealed && silent)
            ListTile(
              key: const ValueKey('duress-silent-running'),
              leading: Icon(Icons.sos, color: scheme.error),
              title: Text(l.duressRunning),
              subtitle: Text(trip.sos.acknowledgedBy == null
                  ? l.duressRunningSub(trip.sos.sends)
                  : l.homeSosReplied(trip.sos.acknowledgedBy!)),
              trailing: TextButton(
                key: const ValueKey('duress-stop'),
                onPressed: _stopSilent,
                child: Text(l.duressStop)),
            ),
          if (_revealed && !silent)
            ListTile(
              key: const ValueKey('duress-none-running'),
              leading: const Icon(Icons.check_circle_outline),
              title: Text(l.duressNoneRunning),
            ),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(_status!, style: TextStyle(color: scheme.onSurfaceVariant)),
            ),
        ],
      ));
    },
  );
}
