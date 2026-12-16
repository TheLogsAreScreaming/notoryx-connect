import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists the set of pinned conversation keys across sessions.
class BastionPinnedConversations extends ChangeNotifier {
  static final instance = BastionPinnedConversations();

  static const _key = 'pinnedConversations';

  Set<String> _pinned = {};

  bool isPinned(String conversationKey) => _pinned.contains(conversationKey);

  Future<void> load() async {
    final p = SharedPreferencesAsync();
    final list = await p.getStringList(_key);
    _pinned = list?.toSet() ?? {};
    notifyListeners();
  }

  Future<void> pin(String conversationKey) async {
    if (_pinned.add(conversationKey)) {
      await _save();
      notifyListeners();
    }
  }

  Future<void> unpin(String conversationKey) async {
    if (_pinned.remove(conversationKey)) {
      await _save();
      notifyListeners();
    }
  }

  /// Moves pins from old conversation keys to new ones ([renames] maps old
  /// to new), e.g. after channel history is keyed by channel identity.
  Future<void> rename(Map<String, String> renames) async {
    var changed = false;
    for (final MapEntry(key: from, value: to) in renames.entries) {
      if (_pinned.remove(from)) {
        _pinned.add(to);
        changed = true;
      }
    }
    if (!changed) return;
    await _save();
    notifyListeners();
  }

  Future<void> _save() async {
    final p = SharedPreferencesAsync();
    await p.setStringList(_key, _pinned.toList());
  }
}
