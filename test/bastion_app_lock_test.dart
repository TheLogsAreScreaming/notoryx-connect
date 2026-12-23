import 'package:bastion/app_lock_gate.dart';
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/duress_pin_card.dart';
import 'package:bastion/services/bastion_app_lock.dart';
import 'package:bastion/services/bastion_demo_radio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

class FakeAuth implements BastionDeviceAuth {
  bool available = true, answer = true;
  Object? error;
  int asked = 0;
  @override
  Future<bool> isAvailable() async => available;
  @override
  Future<bool> authenticate(String reason) async {
    asked++;
    if (error != null) throw error!;
    return answer;
  }
}

class MemoryVault implements BastionPinVault {
  final Map<String, String> values = {};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  late FakeAuth auth;
  late MemoryVault vault;
  late DateTime clock;
  BastionAppLock make() => BastionAppLock(auth: auth, now: () => clock, vault: vault);
  setUp(() {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    auth = FakeAuth();
    vault = MemoryVault();
    clock = DateTime(2026, 11, 8, 12);
  });

  test('off by default, and a fresh start stays open', () async {
    final lock = make();
    await lock.load();
    expect((lock.enabled, lock.locked), (false, false));
  });

  test('turning on needs the owner and locks the next start', () async {
    final lock = make();
    auth.answer = false;
    expect(await lock.setEnabled(true, 'r'), isFalse);
    expect(lock.enabled, isFalse);
    auth.answer = true;
    expect(await lock.setEnabled(true, 'r'), isTrue);
    expect(lock.locked, isFalse);
    final next = make();
    await next.load();
    expect((next.enabled, next.locked), (true, true));
  });

  test('locks after a minute away, not before', () async {
    final lock = make();
    await lock.setEnabled(true, 'r');
    lock.onBackground();
    clock = clock.add(const Duration(seconds: 59));
    lock.onForeground();
    expect(lock.locked, isFalse);
    lock.onBackground();
    clock = clock.add(BastionAppLock.grace);
    lock.onForeground();
    expect(lock.locked, isTrue);
  });

  test('a failed or broken prompt stays locked', () async {
    final lock = make();
    await lock.setEnabled(true, 'r');
    final next = make();
    await next.load();
    auth.answer = false;
    await next.unlock('r');
    expect(next.locked, isTrue);
    auth.error = PlatformException(code: 'x');
    await next.unlock('r');
    expect(next.locked, isTrue);
  });

  test('a phone with no screen lock left opens instead of trapping data', () async {
    final lock = make();
    await lock.setEnabled(true, 'r');
    final next = make();
    await next.load();
    auth.available = false;
    await next.unlock('r');
    expect(next.locked, isFalse);
  });

  testWidgets('the gate hides the app and opens after unlock', (tester) async {
    final lock = make();
    await lock.setEnabled(true, 'r');
    final next = make();
    await next.load();
    auth.answer = false;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => BastionAppLockGate(lock: next, child: child!),
      home: const Text('secret'),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('app-lock-screen')), findsOneWidget);
    expect(find.bySemanticsLabel('secret'), findsNothing);
    auth.answer = true;
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('app-lock-screen')), findsNothing);
    expect(find.text('secret'), findsOneWidget);
  });

  group('PIN and duress PIN', () {
    Future<BastionAppLock> lockedWithPins({String? duress}) async {
      final lock = make();
      await lock.setEnabled(true, 'r');
      await lock.setPin('1234', 'r');
      if (duress != null) await lock.setDuressPin(duress, 'r');
      final next = make();
      await next.load();
      expect(next.locked, isTrue);
      return next;
    }

    test('PINs are 4 to 8 digits, and the two must differ', () async {
      final lock = make();
      await lock.setEnabled(true, 'r');
      expect(() => lock.setPin('12', 'r'), throwsArgumentError);
      expect(() => lock.setPin('12ab', 'r'), throwsArgumentError);
      expect(() => lock.setDuressPin('9999', 'r'), throwsStateError, reason: 'needs an app PIN first');
      await lock.setPin('1234', 'r');
      expect(() => lock.setDuressPin('1234', 'r'), throwsArgumentError);
      await lock.setDuressPin('9999', 'r');
      expect(() => lock.setPin('9999', 'r'), throwsArgumentError);
      expect((lock.hasPin, lock.hasDuressPin), (true, true));
    });

    test('changing PINs needs the owner', () async {
      final lock = make();
      await lock.setEnabled(true, 'r');
      auth.answer = false;
      expect(await lock.setPin('1234', 'r'), isFalse);
      expect(lock.hasPin, isFalse);
    });

    test('PINs are kept salted and hashed in secure storage, not in preferences', () async {
      await lockedWithPins(duress: '9999');
      final prefs = SharedPreferencesAsyncPlatform.instance! as InMemorySharedPreferencesAsync;
      final all = await prefs.getPreferences(const GetPreferencesParameters(filter: PreferencesFilters()),
          const SharedPreferencesOptions());
      expect(all.keys.where((k) => k.contains('pin')), isEmpty);
      expect(vault.values, hasLength(2));
      for (final v in vault.values.values) {
        expect(v, isNot(contains('1234')));
        expect(v, isNot(contains('9999')));
      }
    });

    test('wrong PINs make each further try wait, for both PINs alike', () async {
      final lock = await lockedWithPins(duress: '9999');
      var alerts = 0;
      lock.onDuress = (_, _) async => alerts++;
      for (var i = 0; i < BastionAppLock.freeTries - 1; i++) {
        expect(await lock.unlockWithPin('0000'), PinUnlock.wrong);
        expect(lock.pinWait, Duration.zero);
      }
      expect(await lock.unlockWithPin('0000'), PinUnlock.wrong);
      expect(lock.pinWait, const Duration(seconds: 30));
      expect(await lock.unlockWithPin('9999'), PinUnlock.wait);
      expect(await lock.unlockWithPin('1234'), PinUnlock.wait);
      expect(alerts, 0);

      // The wait survives a restart.
      final again = make();
      await again.load();
      expect(again.pinWait, const Duration(seconds: 30));
      clock = clock.add(const Duration(seconds: 31));
      expect(await again.unlockWithPin('0000'), PinUnlock.wrong);
      expect(again.pinWait, const Duration(minutes: 1), reason: 'doubles');
      clock = clock.add(const Duration(minutes: 2));
      expect(await again.unlockWithPin('1234'), PinUnlock.opened);
      expect(again.pinWait, Duration.zero);
      expect(BastionAppLock.waitAfter(40), const Duration(minutes: 15));
    });

    test('only the real owner can see or stop a silent alert', () async {
      final lock = await lockedWithPins(duress: '9999');
      expect(await lock.confirmOwner('r', pin: '9999'), isFalse, reason: 'never the duress PIN');
      expect(await lock.confirmOwner('r', pin: '1234'), isTrue);
      auth.answer = false;
      expect(await lock.confirmOwner('r'), isFalse);
      auth.answer = true;
      expect(await lock.confirmOwner('r'), isTrue);
    });

    test('the app PIN opens the app and sends nothing', () async {
      final lock = await lockedWithPins(duress: '9999');
      var alerts = 0;
      lock.onDuress = (_, _) async => alerts++;
      expect(await lock.unlockWithPin('0000'), PinUnlock.wrong);
      expect(lock.locked, isTrue);
      expect(await lock.unlockWithPin('1234'), PinUnlock.opened);
      expect(lock.locked, isFalse);
      expect(alerts, 0);
    });

    test('the duress PIN opens the app the same way and sends the alert', () async {
      final lock = await lockedWithPins(duress: '9999');
      final sent = <(DuressAction, String)>[];
      lock.onDuress = (action, message) async => sent.add((action, message));
      expect(await lock.unlockWithPin('9999'), PinUnlock.opened);
      expect(lock.locked, isFalse);
      await pumpEventQueue();
      expect(sent, [(DuressAction.sos, defaultDuressMessage)]);
    });

    test('the duress alert can be a message, and a failing send stays hidden', () async {
      final lock = await lockedWithPins(duress: '9999');
      await lock.setDuressAlert(DuressAction.message, '  Code red at the cabin  ');
      expect(() => lock.setDuressAlert(DuressAction.message, 'x' * (duressMessageLimit + 1)), throwsArgumentError);
      final again = make();
      await again.load();
      expect((again.duressAction, again.duressMessage), (DuressAction.message, 'Code red at the cabin'));
      final sent = <String>[];
      again.onDuress = (_, message) async {
        sent.add(message);
        throw StateError('radio gone');
      };
      expect(await again.unlockWithPin('9999'), PinUnlock.opened);
      await pumpEventQueue();
      expect(sent, ['Code red at the cabin']);
    });

    test('removing the app PIN removes the duress PIN too', () async {
      final lock = make();
      await lock.setEnabled(true, 'r');
      await lock.setPin('1234', 'r');
      await lock.setDuressPin('9999', 'r');
      await lock.setPin(null, 'r');
      expect((lock.hasPin, lock.hasDuressPin), (false, false));
    });

    test('with a PIN, a phone without a screen lock asks for the PIN', () async {
      final lock = await lockedWithPins();
      auth.available = false;
      await lock.unlock('r');
      expect(lock.locked, isTrue);
      expect(await lock.unlockWithPin('1234'), PinUnlock.opened);
    });

    testWidgets('the lock screen takes a PIN and shows nothing different for the duress PIN', (tester) async {
      late BastionAppLock lock;
      await tester.runAsync(() async => lock = await lockedWithPins(duress: '9999'));
      auth.answer = false;
      var alerts = 0;
      lock.onDuress = (_, _) async => alerts++;
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => BastionAppLockGate(lock: lock, child: child!),
        home: const Text('secret'),
      ));
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('app-lock-pin'));
      expect(field, findsOneWidget);

      await tester.enterText(field, '5555');
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('app-lock-pin-open')));
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pumpAndSettle();
      expect(find.text('Wrong PIN'), findsOneWidget);

      await tester.enterText(field, '9999');
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('app-lock-pin-open')));
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('app-lock-screen')), findsNothing);
      expect(find.text('secret'), findsOneWidget);
      expect(alerts, 1);

      // Locks again after time away, with a working PIN field.
      lock.onBackground();
      clock = clock.add(BastionAppLock.grace);
      lock.onForeground();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('app-lock-screen')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('app-lock-pin')), '1234');
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('app-lock-pin-open')));
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('app-lock-screen')), findsNothing);
      expect(alerts, 1);
    });
  });

  testWidgets('the duress card asks for an app PIN only while there is none', (tester) async {
    late BastionAppLock lock;
    await tester.runAsync(() async {
      lock = make();
      await lock.setEnabled(true, 'r');
    });
    final radio = BastionDemoRadio(replyDelay: const Duration(hours: 1));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: SingleChildScrollView(child: DuressPinCard(lock: lock, radio: radio))),
    ));
    await tester.pump();
    expect(find.textContaining('Set an app PIN first.'), findsOneWidget);

    await tester.runAsync(() => lock.setPin('1234', 'r'));
    await tester.pump();
    expect(find.textContaining('Set an app PIN first.'), findsNothing);
    expect(find.text('A second PIN for when someone makes you open the app.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    radio.dispose();
  });

  testWidgets('the duress card hides a silent SOS until the owner confirms, and asks before stopping', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BastionAppLock lock;
    await tester.runAsync(() async {
      lock = make();
      await lock.setEnabled(true, 'r');
      await lock.setPin('1234', 'r');
      await lock.setDuressPin('9999', 'r');
    });
    final radio = BastionDemoRadio(replyDelay: const Duration(hours: 1));
    await radio.trip.updatePlan(radio.trip.plan.copyWith(members: [0xDE300003]));
    await radio.trip.startSilentSos();
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: SingleChildScrollView(child: DuressPinCard(lock: lock, radio: radio))),
    ));
    await tester.pump();
    expect(find.text('Silent SOS running'), findsNothing);
    expect(find.text('Stop'), findsNothing);

    auth.answer = false;
    await tester.tap(find.byKey(const ValueKey('duress-check')));
    await tester.pumpAndSettle();
    expect(find.text('Silent SOS running'), findsNothing, reason: 'a failed check shows nothing');

    auth.answer = true;
    await tester.tap(find.byKey(const ValueKey('duress-check')));
    await tester.pumpAndSettle();
    expect(find.text('Silent SOS running'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('duress-stop')));
    await tester.pumpAndSettle();
    expect(find.text('Stop the silent SOS?'), findsOneWidget);
    auth.answer = false;
    await tester.tap(find.byKey(const ValueKey('duress-stop-confirm')));
    await tester.pumpAndSettle();
    expect(radio.trip.sos.active, isTrue, reason: 'stopping needs the owner at that moment');

    auth.answer = true;
    await tester.tap(find.byKey(const ValueKey('duress-stop')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('duress-stop-confirm')));
    await tester.pumpAndSettle();
    expect(radio.trip.sos.active, isFalse);
    expect(find.text('No silent alert is running.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    radio.dispose();
  });
}
