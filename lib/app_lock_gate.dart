import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'l10n/generated/app_localizations.dart';
import 'services/bastion_app_lock.dart';

/// Shows the lock screen over the app while it is locked. The app stays
/// built underneath, so the radio link and open pages are not disturbed.
class BastionAppLockGate extends StatefulWidget {
  const BastionAppLockGate({super.key, required this.lock, required this.child});
  final BastionAppLock lock;
  final Widget child;
  @override
  State<BastionAppLockGate> createState() => _BastionAppLockGateState();
}

class _BastionAppLockGateState extends State<BastionAppLockGate> {
  bool _wasLocked = false;
  /// A fresh entry each time the app locks: an entry can't move between
  /// overlays, and the old overlay is gone once the app opened.
  OverlayEntry _entry = OverlayEntry(builder: (_) => const SizedBox.shrink());
  final _pin = TextEditingController();
  PinUnlock? _pinResult;
  bool _checking = false;

  /// Both the app PIN and the duress PIN open the app the same way: the
  /// screen never shows which one was used.
  Future<void> _submitPin() async {
    if (_checking || _pin.text.isEmpty) return;
    setState(() => _checking = true);
    if (_entry.mounted) _entry.markNeedsBuild();
    final result = await widget.lock.unlockWithPin(_pin.text);
    if (!mounted) return;
    _pin.clear();
    setState(() {
      _checking = false;
      _pinResult = result == PinUnlock.opened ? null : result;
    });
    if (_entry.mounted) _entry.markNeedsBuild();
  }

  @override
  void initState() {
    super.initState();
    widget.lock.addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    widget.lock.removeListener(_changed);
    _pin.dispose();
    super.dispose();
  }

  void _changed() {
    final locked = widget.lock.locked;
    if (locked && !_wasLocked) _entry = OverlayEntry(builder: _lockScreen);
    if (_entry.mounted) _entry.markNeedsBuild();
    if (locked && !_wasLocked) WidgetsBinding.instance.addPostFrameCallback((_) => _unlock());
    _wasLocked = locked;
    if (mounted) setState(() {});
  }

  void _unlock() {
    if (mounted) widget.lock.unlock(AppLocalizations.of(context).lockReason);
  }

  @override
  Widget build(BuildContext context) {
    final locked = widget.lock.locked;
    return Stack(fit: StackFit.expand, children: [
      ExcludeSemantics(excluding: locked, child: widget.child),
      // Its own overlay: the gate sits above the app's navigator, and the
      // PIN field needs one for its cursor and selection handles.
      if (locked) Overlay(key: ObjectKey(_entry), initialEntries: [_entry]),
    ]);
  }

  Widget _lockScreen(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Material(
      key: const ValueKey('app-lock-screen'),
      color: theme.colorScheme.surface,
      child: SafeArea(child: Center(child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ExcludeSemantics(child: Icon(Icons.lock_outline, size: 56, color: theme.colorScheme.primary)),
          const SizedBox(height: 16),
          Text(l.lockTitle, style: theme.textTheme.headlineSmall, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(l.lockBody, textAlign: TextAlign.center),
          const SizedBox(height: 24),
          FilledButton.icon(onPressed: _unlock, icon: const Icon(Icons.fingerprint), label: Text(l.lockUnlock)),
          if (widget.lock.hasPin) ...[
            const SizedBox(height: 24),
            SizedBox(width: 240, child: TextField(
              key: const ValueKey('app-lock-pin'),
              controller: _pin,
              obscureText: true,
              keyboardType: TextInputType.number,
              textAlign: TextAlign.center,
              maxLength: 8,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(
                labelText: l.lockPinLabel,
                errorText: switch (_pinResult) {
                  PinUnlock.wrong when widget.lock.pinWait > Duration.zero =>
                    l.lockPinWait(widget.lock.pinWait.inSeconds + 1),
                  PinUnlock.wrong => l.lockPinWrong,
                  PinUnlock.wait => l.lockPinWait(widget.lock.pinWait.inSeconds + 1),
                  _ => null,
                },
                counterText: '',
              ),
              onSubmitted: (_) => _submitPin(),
            )),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const ValueKey('app-lock-pin-open'),
              onPressed: _checking ? null : _submitPin,
              child: Text(l.lockPinOpen),
            ),
          ],
        ]),
      ))),
    );
  }
}
