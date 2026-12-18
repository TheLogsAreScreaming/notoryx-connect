import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Asks the phone to confirm its owner. Separate so tests avoid the platform.
abstract interface class BastionDeviceAuth {
  /// Whether this phone can check a fingerprint, face or screen lock.
  Future<bool> isAvailable();

  /// Shows the system prompt; true when the owner was confirmed.
  Future<bool> authenticate(String reason);
}

class BastionLocalDeviceAuth implements BastionDeviceAuth {
  final _auth = LocalAuthentication();

  @override
  Future<bool> isAvailable() async {
    try {
      return await _auth.isDeviceSupported();
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> authenticate(String reason) => _auth.authenticate(localizedReason: reason);
}

/// Where PIN hashes are kept. Separate so tests avoid the platform.
abstract interface class BastionPinVault {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// The phone's secure storage: Android Keystore or the Apple keychain.
class BastionSecurePinVault implements BastionPinVault {
  const BastionSecurePinVault();
  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// What a PIN on the lock screen did.
enum PinUnlock {
  /// The app opened (the app PIN or the duress PIN; they look the same).
  opened,

  /// Not a PIN this app knows.
  wrong,

  /// Too many wrong tries: wait for [BastionAppLock.pinWait] first.
  wait,
}

/// What the duress PIN sends, silently, to the trip contacts.
enum DuressAction {
  /// An SOS that repeats until a contact replies, like the SOS button.
  sos,

  /// One message in the person's own words.
  message,
}

/// The duress alert message used until the person writes their own. Sent on
/// air, so never translated.
const defaultDuressMessage = 'I may be under duress. Do not reply in the open. Send help.';

/// Longest duress message, leaving room for a position and battery level.
const duressMessageLimit = 120;

/// Covers the app until the phone's owner is confirmed.
///
/// Only the screen is locked: the radio link, alerts and background work
/// carry on underneath. It is off until the person turns it on.
class BastionAppLock extends ChangeNotifier {
  BastionAppLock({BastionDeviceAuth? auth, DateTime Function()? now, BastionPinVault? vault})
      : _auth = auth ?? BastionLocalDeviceAuth(),
        _now = now ?? DateTime.now,
        _vault = vault ?? const BastionSecurePinVault();

  final BastionPinVault _vault;
  static const _failuresKey = 'bastion.app_lock.pin_failures';
  static const _waitUntilKey = 'bastion.app_lock.pin_wait_until';

  /// Wrong PINs allowed before each further try has to wait.
  static const freeTries = 5;
  int _failures = 0;
  DateTime? _waitUntil;

  /// How long until a PIN can be tried again; zero when it can now.
  Duration get pinWait {
    final until = _waitUntil;
    if (until == null) return Duration.zero;
    final left = until.difference(_now());
    return left.isNegative ? Duration.zero : left;
  }

  /// 30 seconds after the fifth wrong PIN, doubling each time, at most
  /// 15 minutes.
  static Duration waitAfter(int failures) {
    if (failures < freeTries) return Duration.zero;
    final seconds = 30 * (1 << (failures - freeTries).clamp(0, 5));
    return Duration(seconds: seconds.clamp(30, 900));
  }

  static final instance = BastionAppLock();
  static const _key = 'bastion.app_lock';
  static const _pinKey = 'bastion.app_lock.pin';
  static const _duressKey = 'bastion.app_lock.duress_pin';
  static const _duressActionKey = 'bastion.app_lock.duress_action';
  static const _duressMessageKey = 'bastion.app_lock.duress_message';

  /// PINs are 4 to 8 digits.
  static final pinPattern = RegExp(r'^\d{4,8}$');

  /// Called when the duress PIN opens the app. The app opens exactly as with
  /// the normal PIN; this sends the alert without showing anything.
  Future<void> Function(DuressAction action, String message)? onDuress;

  /// Time away after which coming back asks again.
  static const grace = Duration(minutes: 1);

  final BastionDeviceAuth _auth;
  final DateTime Function() _now;
  bool _enabled = false;
  bool _locked = false;
  bool _busy = false;
  DateTime? _leftAt;

  String? _pin;
  String? _duressPin;
  DuressAction _duressAction = DuressAction.sos;
  String _duressMessage = defaultDuressMessage;

  bool get enabled => _enabled;
  bool get locked => _locked;

  /// Whether the lock screen also takes a PIN.
  bool get hasPin => _pin != null;

  /// Whether a duress PIN is set.
  bool get hasDuressPin => _duressPin != null;
  DuressAction get duressAction => _duressAction;
  String get duressMessage => _duressMessage;

  Future<bool> isAvailable() => _auth.isAvailable();

  Future<void> load() async {
    try {
      final prefs = SharedPreferencesAsync();
      _enabled = await prefs.getBool(_key) ?? false;
      _pin = await _vault.read(_pinKey);
      _duressPin = await _vault.read(_duressKey);
      _failures = await prefs.getInt(_failuresKey) ?? 0;
      final until = await prefs.getInt(_waitUntilKey);
      _waitUntil = until == null ? null : DateTime.fromMillisecondsSinceEpoch(until);
      _duressAction = DuressAction.values.asNameMap()[await prefs.getString(_duressActionKey)] ?? DuressAction.sos;
      _duressMessage = await prefs.getString(_duressMessageKey) ?? defaultDuressMessage;
    } catch (_) {
      _enabled = false;
    }
    _locked = _enabled;
    notifyListeners();
  }

  /// Turns the lock on or off once the owner is confirmed, so nobody can be
  /// shut out by a lock they never managed to open. Returns whether it changed.
  Future<bool> setEnabled(bool value, String reason) async {
    if (value == _enabled) return true;
    if (!await _confirm(reason)) return false;
    _enabled = value;
    _locked = false;
    await SharedPreferencesAsync().setBool(_key, value);
    notifyListeners();
    return true;
  }

  /// Asks for the owner. A phone that no longer has any screen lock opens
  /// straight away instead of trapping data behind an unanswerable prompt.
  Future<void> unlock(String reason) async {
    if (!_locked || _busy) return;
    _busy = true;
    try {
      final available = await _auth.isAvailable();
      // With a PIN set, a phone without a screen lock asks for the PIN
      // instead of opening straight away.
      if ((!available && _pin == null) || (available && await _confirm(reason))) {
        _locked = false;
        _leftAt = null;
        notifyListeners();
      }
    } finally {
      _busy = false;
    }
  }

  /// Sets the app PIN, or removes it (and the duress PIN) with null. Needs
  /// the owner, like turning the lock on. Returns whether it changed.
  Future<bool> setPin(String? pin, String reason) async {
    if (pin != null && !pinPattern.hasMatch(pin)) throw ArgumentError('A PIN is 4 to 8 digits.');
    if (await _auth.isAvailable() && !await _confirm(reason)) return false;
    if (pin == null) {
      _pin = null;
      _duressPin = null;
      await _vault.delete(_pinKey);
      await _vault.delete(_duressKey);
    } else {
      if (_duressPin != null && await _matches(pin, _duressPin!)) {
        throw ArgumentError('The app PIN must differ from the duress PIN.');
      }
      _pin = await _hash(pin);
      await _vault.write(_pinKey, _pin!);
    }
    notifyListeners();
    return true;
  }

  /// Sets the duress PIN, or removes it with null. It needs an app PIN and
  /// must differ from it. Returns whether it changed.
  Future<bool> setDuressPin(String? pin, String reason) async {
    if (pin != null) {
      if (_pin == null) throw StateError('Set an app PIN first.');
      if (!pinPattern.hasMatch(pin)) throw ArgumentError('A PIN is 4 to 8 digits.');
      if (await _matches(pin, _pin!)) throw ArgumentError('The duress PIN must differ from the app PIN.');
    }
    if (await _auth.isAvailable() && !await _confirm(reason)) return false;
    if (pin == null) {
      _duressPin = null;
      await _vault.delete(_duressKey);
    } else {
      _duressPin = await _hash(pin);
      await _vault.write(_duressKey, _duressPin!);
    }
    notifyListeners();
    return true;
  }

  /// What the duress PIN sends. An empty message falls back to the default.
  Future<void> setDuressAlert(DuressAction action, String message) async {
    final text = message.trim();
    if (text.length > duressMessageLimit) {
      throw ArgumentError('The message is longer than $duressMessageLimit characters.');
    }
    _duressAction = action;
    _duressMessage = text.isEmpty ? defaultDuressMessage : text;
    final prefs = SharedPreferencesAsync();
    await prefs.setString(_duressActionKey, action.name);
    await prefs.setString(_duressMessageKey, _duressMessage);
    notifyListeners();
  }

  /// Opens the app with a PIN. The app PIN and the duress PIN both open it
  /// the same way, so whoever watches sees no difference; the duress PIN
  /// also calls [onDuress]. Both PINs are always checked, so the time taken
  /// doesn't tell them apart either. After [freeTries] wrong PINs each try
  /// waits (see [waitAfter]), for both PINs alike.
  Future<PinUnlock> unlockWithPin(String pin) async {
    final stored = _pin;
    if (!_locked || stored == null) return PinUnlock.wrong;
    if (pinWait > Duration.zero) return PinUnlock.wait;
    final isPin = await _matches(pin, stored);
    final isDuress = await _matches(pin, _duressPin ?? stored) && _duressPin != null;
    if (!isPin && !isDuress) {
      await _recordFailure();
      return PinUnlock.wrong;
    }
    await _clearFailures();
    _locked = false;
    _leftAt = null;
    notifyListeners();
    if (isDuress) {
      final send = onDuress;
      if (send != null) {
        // Never let a failed send show up on screen.
        unawaited(Future(() => send(_duressAction, _duressMessage)).catchError((Object _) {}));
      }
    }
    return PinUnlock.opened;
  }

  /// Confirms the owner with the phone's own lock or, with [pin], the app
  /// PIN only (never the duress PIN). Wrong PINs count towards the wait.
  /// For showing or stopping a silent alert.
  Future<bool> confirmOwner(String reason, {String? pin}) async {
    if (pin == null) return await _auth.isAvailable() && await _confirm(reason);
    final stored = _pin;
    if (stored == null || pinWait > Duration.zero) return false;
    if (await _matches(pin, stored)) {
      await _clearFailures();
      return true;
    }
    await _recordFailure();
    return false;
  }

  Future<void> _recordFailure() async {
    _failures++;
    final wait = waitAfter(_failures);
    _waitUntil = wait == Duration.zero ? null : _now().add(wait);
    final prefs = SharedPreferencesAsync();
    await prefs.setInt(_failuresKey, _failures);
    if (_waitUntil case final until?) await prefs.setInt(_waitUntilKey, until.millisecondsSinceEpoch);
    notifyListeners();
  }

  Future<void> _clearFailures() async {
    if (_failures == 0 && _waitUntil == null) return;
    _failures = 0;
    _waitUntil = null;
    final prefs = SharedPreferencesAsync();
    await prefs.remove(_failuresKey);
    await prefs.remove(_waitUntilKey);
  }

  /// Salted PBKDF2, so the stored value doesn't give the PIN away at a glance.
  static final _kdf = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 20000, bits: 256);

  static Future<String> _hash(String pin, [List<int>? salt]) async {
    final nonce = salt ?? List<int>.generate(16, (_) => Random.secure().nextInt(256));
    final key = await _kdf.deriveKeyFromPassword(password: pin, nonce: nonce);
    return '${base64Encode(nonce)}:${base64Encode(await key.extractBytes())}';
  }

  static Future<bool> _matches(String pin, String stored) async {
    final parts = stored.split(':');
    if (parts.length != 2) return false;
    try {
      final again = await _hash(pin, base64Decode(parts[0]));
      return again == stored;
    } on FormatException {
      return false;
    }
  }

  Future<bool> _confirm(String reason) async {
    try {
      return await _auth.authenticate(reason);
    } on Exception {
      return false;
    }
  }

  void onBackground() => _leftAt ??= _now();

  void onForeground() {
    final left = _leftAt;
    _leftAt = null;
    if (!_enabled || _locked || left == null) return;
    if (_now().difference(left) >= grace) {
      _locked = true;
      notifyListeners();
    }
  }
}
