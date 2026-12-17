import 'package:flutter/material.dart';

import 'l10n/generated/app_localizations.dart';

/// "Remove from my radio": asks first, then has the radio forget a node and
/// the key it stored, so a node whose key changed can be heard afresh.
///
/// [onRemove] does the removal and returns why it failed, or null. When it
/// is null the row is shown switched off, with a line saying to connect.
class RemoveNodeTile extends StatefulWidget {
  const RemoveNodeTile({super.key, required this.name, required this.onRemove});

  /// The node's name, as shown in the question.
  final String name;
  final Future<String?> Function()? onRemove;

  @override
  State<RemoveNodeTile> createState() => _RemoveNodeTileState();
}

class _RemoveNodeTileState extends State<RemoveNodeTile> {
  bool _busy = false;

  Future<void> _remove() async {
    final remove = widget.onRemove;
    if (remove == null || _busy) return;
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l.ndRemoveFromRadioQ(widget.name)),
        content: Text(l.ndRemoveFromRadioBody(widget.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            key: const ValueKey('node-remove-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l.ndRemoveFromRadioConfirm),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    String? problem;
    try {
      problem = await remove();
    } catch (error) {
      problem = '$error';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    messenger.showSnackBar(SnackBar(
      content: Text(problem == null
          ? l.ndRemovedFromRadio
          : l.ndRemoveFromRadioFailed(problem)),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final enabled = widget.onRemove != null && !_busy;
    return ListTile(
      key: const ValueKey('node-remove-from-radio'),
      enabled: enabled,
      leading: _busy
          ? const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.person_remove_outlined),
      title: Text(l.ndRemoveFromRadio),
      subtitle: Text(widget.onRemove == null
          ? l.ndRemoveFromRadioOffline
          : l.ndRemoveFromRadioSub),
      isThreeLine: widget.onRemove != null,
      onTap: enabled ? _remove : null,
    );
  }
}
