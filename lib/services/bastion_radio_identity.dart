import 'dart:convert';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

/// Remembers which node number each radio (known by its public key) last
/// had, so the app can tell when the same radio comes back with a new one.
///
/// Firmware 2.8 derives the node number from the radio's public key, so a
/// radio upgraded from 2.7 reappears under a new number. Its history and
/// NodeVault are stored by node number; this lets the app rename them in
/// place instead of starting the radio over. Only an exact public-key match
/// counts as the same radio: two different radios are never merged.
class BastionRadioIdentity {
  BastionRadioIdentity({SharedPreferencesAsync? preferences})
      : _preferences = preferences;

  static const key = 'bastion.radio_identity.v1';

  SharedPreferencesAsync? _preferences;
  SharedPreferencesAsync get _store => _preferences ??= SharedPreferencesAsync();

  /// A usable radio public key: 32 bytes, not all zero.
  static bool usable(Uint8List? publicKey) =>
      publicKey != null &&
      publicKey.length == 32 &&
      publicKey.any((b) => b != 0);

  static String _hex(Uint8List bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  Future<Map<String, int>> _load() async {
    try {
      final raw = await _store.getString(key);
      if (raw == null) return {};
      return {
        for (final MapEntry(:key, :value) in (jsonDecode(raw) as Map).entries)
          if (key is String && value is int) key: value,
      };
    } catch (_) {
      return {};
    }
  }

  /// The node number the radio with [publicKey] had before, when it is not
  /// [current]; null for a radio seen for the first time or unchanged.
  Future<int?> previousNumber(Uint8List? publicKey, int current) async {
    if (!usable(publicKey)) return null;
    final known = (await _load())[_hex(publicKey!)];
    return known == null || known == current ? null : known;
  }

  /// Records that the radio with [publicKey] now has node number [num].
  Future<void> remember(Uint8List? publicKey, int num) async {
    if (!usable(publicKey)) return;
    final all = await _load();
    final hex = _hex(publicKey!);
    if (all[hex] == num) return;
    all[hex] = num;
    try {
      await _store.setString(key, jsonEncode(all));
    } catch (_) {
      // Storage unavailable; the next connection tries again.
    }
  }
}
