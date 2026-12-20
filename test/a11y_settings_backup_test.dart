import 'dart:async';
import 'dart:convert';

import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/phone_backup_page.dart';
import 'package:bastion/radio_backup_page.dart';
import 'package:bastion/services/bastion_phone_backup.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Backups without seeing the screen: busy spinners have a name, results are
/// spoken when they appear, and "replace everything" dialogs start on Cancel.
void main() {
  setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

  Widget app(Widget home) => MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: home,
      );

  void tallView(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  final passwordField = find.widgetWithText(TextField, 'Backup password (at least 12 characters)');

  testWidgets('radio backup: a problem is spoken when it appears', (tester) async {
    final handle = tester.ensureSemantics();
    tallView(tester);
    final radio = MeshtasticRadioCoordinator();
    addTearDown(radio.dispose);
    await tester.pumpWidget(app(RadioBackupPage(radio: radio)));
    await tester.enterText(passwordField, 'short');
    await tester.tap(find.text('Create encrypted backup'));
    await tester.pumpAndSettle();

    final status = find.byKey(const Key('radio-backup-status'));
    expect(tester.getSemantics(status), isSemantics(
        isLiveRegion: true, label: 'Use at least 12 characters for the backup password.'));
    handle.dispose();
  });

  testWidgets('phone backup: the busy spinner says what is happening', (tester) async {
    final handle = tester.ensureSemantics();
    tallView(tester);
    final radio = MeshtasticRadioCoordinator();
    addTearDown(radio.dispose);
    final sealing = Completer<String>();
    await tester.pumpWidget(app(PhoneBackupPage(
      radio: radio,
      files: _Files(),
      encrypt: (_, _) => sealing.future,
      decrypt: _fakeDecrypt,
    )));
    await tester.enterText(passwordField, 'correct horse battery');
    await tester.enterText(find.byKey(const Key('backup-confirm-password')), 'correct horse battery');
    await tester.tap(find.byKey(const Key('backup-save-device')));
    await tester.runAsync(() async {
      for (var i = 0; i < 100 && find.byKey(const Key('backup-busy')).evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pump();

    expect(tester.getSemantics(find.byKey(const Key('backup-busy'))), isSemantics(label: 'Working…'));
    sealing.complete('sealed');
    await tester.pumpAndSettle();
    handle.dispose();
  });

  testWidgets('phone restore: the replace dialog starts on Cancel, so Enter keeps your data',
      (tester) async {
    tallView(tester);
    final prefs = SharedPreferencesAsync();
    final radio = MeshtasticRadioCoordinator();
    addTearDown(radio.dispose);
    const password = 'correct horse battery';
    final files = _Files();
    await tester.runAsync(() async {
      await prefs.setBool('bastion.low_power_mode', true);
      files.toOpen = await _fakeEncrypt(await BastionPhoneBackup().export(), password);
      await prefs.setBool('bastion.low_power_mode', false);
    });
    await tester.pumpWidget(app(PhoneBackupPage(
        radio: radio, files: files, encrypt: _fakeEncrypt, decrypt: _fakeDecrypt)));
    await tester.enterText(passwordField, password);
    await tester.enterText(find.byKey(const Key('backup-confirm-password')), password);
    await tester.tap(find.text('Restore from file'));
    await tester.runAsync(() async {
      for (var i = 0; i < 100 && find.byType(AlertDialog).evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    // The busy spinner keeps animating behind the dialog, so pump a fixed time.
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AlertDialog), findsOneWidget);

    final cancel = find.descendant(of: find.byType(AlertDialog), matching: find.text('Cancel'));
    expect(Focus.of(tester.element(cancel)).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(await tester.runAsync(() => prefs.getBool('bastion.low_power_mode')), isFalse,
        reason: 'nothing was replaced');
  });
}

class _Files implements PhoneBackupFiles {
  String? toOpen;
  @override
  bool get canSaveToDevice => true;
  @override
  Future<bool> saveToDevice(String fileName, String text) async => true;
  @override
  Future<void> save(String fileName, String text) async {}
  @override
  Future<String?> open() async => toOpen;
}

Future<String> _fakeEncrypt(String plain, String password) async => jsonEncode(['sealed', password, plain]);
Future<String> _fakeDecrypt(String encrypted, String password) async {
  final parts = jsonDecode(encrypted) as List;
  if (parts[1] != password) throw const FormatException('wrong password');
  return parts[2] as String;
}
