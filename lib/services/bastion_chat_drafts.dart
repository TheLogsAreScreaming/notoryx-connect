import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Unsent text typed into each chat, by conversation key.
abstract final class BastionChatDrafts {
  static const key = 'bastion.drafts.v1';

  /// Moves drafts from old conversation keys to new ones ([renames] maps
  /// old to new). A draft already under the new key is kept.
  static Future<void> rename(Map<String, String> renames,
      {SharedPreferencesAsync? preferences}) async {
    if (renames.isEmpty) return;
    final store = preferences ?? SharedPreferencesAsync();
    try {
      final raw = await store.getString(key);
      if (raw == null) return;
      final drafts = (jsonDecode(raw) as Map).cast<String, String>();
      var changed = false;
      for (final MapEntry(key: from, value: to) in renames.entries) {
        final text = drafts.remove(from);
        if (text == null) continue;
        drafts.putIfAbsent(to, () => text);
        changed = true;
      }
      if (changed) await store.setString(key, jsonEncode(drafts));
    } catch (_) {
      // Drafts are a convenience; a damaged or unavailable store is ignored.
    }
  }
}
