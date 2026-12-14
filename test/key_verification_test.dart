import 'dart:async';
import 'dart:typed_data';

import 'package:bastion/generated/meshtastic/admin.pb.dart';
import 'package:bastion/generated/meshtastic/mesh.pb.dart';
import 'package:bastion/key_verification_sheet.dart';
import 'package:bastion/l10n/generated/app_localizations.dart';
import 'package:bastion/services/bastion_background_service.dart';
import 'package:bastion/services/bastion_bluetooth_state.dart';
import 'package:bastion/services/bastion_key_verification.dart';
import 'package:bastion/services/bastion_radio_notice.dart';
import 'package:bastion/services/meshtastic_admin_session.dart';
import 'package:bastion/services/meshtastic_radio_coordinator.dart';
import 'package:fixnum/fixnum.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'meshtastic_admin_session_test.dart' show FakeAdminRadio, localNode;

class _NoKeeper implements BastionBackgroundKeeper {
  @override
  Future<void> keepAlive({required String radioName, required bool reconnecting}) async {}
  @override
  Future<void> release() async {}
}

class _Bluetooth implements BluetoothAvailability {
  @override
  Future<bool> isOn() async => true;
  @override
  Stream<bool> get changes => const Stream.empty();
}

/// The coordinator with the key verification state set by the test.
class _Radio extends MeshtasticRadioCoordinator {
  _Radio() : super(background: _NoKeeper(), bluetooth: _Bluetooth());

  KeyVerificationStep? step;
  final answers = <String>[];

  void show(KeyVerificationStep? s) {
    step = s;
    notifyListeners();
  }

  @override
  KeyVerificationStep? get keyVerification => step;
  @override
  int? get keyVerificationTarget => 7;
  @override
  String? get keyVerificationProblem => null;
  @override
  String nodeName(int num) => 'Ridge';
  @override
  Future<bool> provideSecurityNumber(int number) async {
    answers.add('number $number');
    step = null;
    notifyListeners();
    return true;
  }

  @override
  Future<bool> finishKeyVerification({required bool matches}) async {
    answers.add('finish $matches');
    step = null;
    notifyListeners();
    return true;
  }

  @override
  Future<void> cancelKeyVerification() async => answers.add('cancel');
}

Uint8List _notice(ClientNotification n) => n.writeToBuffer();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('steps from the radio', () {
    test('each key verification notice becomes the step it asks for', () {
      final show = KeyVerificationStep.fromPayload(_notice(ClientNotification(
        keyVerificationNumberInform: KeyVerificationNumberInform(nonce: Int64(5), remoteLongname: 'Ridge', securityNumber: 42),
      )));
      expect(show, isA<KeyVerificationShowNumber>());
      expect((show! as KeyVerificationShowNumber).digits, '000 042');
      expect(show.nonce, Int64(5));

      final enter = KeyVerificationStep.fromPayload(_notice(ClientNotification(
        keyVerificationNumberRequest: KeyVerificationNumberRequest(nonce: Int64(6), remoteLongname: 'Ridge'),
      )));
      expect(enter, isA<KeyVerificationEnterNumber>());

      final compare = KeyVerificationStep.fromPayload(_notice(ClientNotification(
        keyVerificationFinal: KeyVerificationFinal(nonce: Int64(6), remoteLongname: 'Ridge', isSender: true, verificationCharacters: 'AB12'),
      )));
      expect(compare, isA<KeyVerificationCompare>());
      final c = compare! as KeyVerificationCompare;
      expect(c.characters, 'AB12');
      expect(c.outgoing, isTrue);
    });

    test('other notices carry no step, and steps are not shown as notices', () {
      final plain = _notice(ClientNotification(message: 'Duty cycle limit'));
      expect(KeyVerificationStep.fromPayload(plain), isNull);
      expect(KeyVerificationStep.fromPayload(Uint8List.fromList([0xff, 0xff])), isNull);
      final step = _notice(ClientNotification(
        keyVerificationNumberRequest: KeyVerificationNumberRequest(nonce: Int64(1)),
      ));
      expect(RadioNotice.fromPayload(step, DateTime(2026)), isNull);
    });
  });

  test('answers carry the nonce and the right message type', () {
    final start = BastionKeyVerification.start(0x42);
    expect(start.messageType, KeyVerificationAdmin_MessageType.INITIATE_VERIFICATION);
    expect(start.remoteNodenum, 0x42);
    final number = BastionKeyVerification.provideNumber(Int64(9), 1234);
    expect(number.messageType, KeyVerificationAdmin_MessageType.PROVIDE_SECURITY_NUMBER);
    expect(number.nonce, Int64(9));
    expect(number.securityNumber, 1234);
    expect(BastionKeyVerification.finish(Int64(9), matches: true).messageType, KeyVerificationAdmin_MessageType.DO_VERIFY);
    expect(BastionKeyVerification.finish(Int64(9), matches: false).messageType,
        KeyVerificationAdmin_MessageType.DO_NOT_VERIFY);
    // The firmware's number runs 1 to 999999 and is shown as "012 345".
    expect(BastionKeyVerification.parseNumber(' 012 345 '), 12345);
    expect(BastionKeyVerification.parseNumber('987654'), 987654);
    expect(BastionKeyVerification.parseNumber('420'), 420);
    expect(BastionKeyVerification.parseNumber('1234567'), isNull);
    expect(BastionKeyVerification.parseNumber('000 000'), isNull);
    expect(BastionKeyVerification.parseNumber('12a4'), isNull);
    expect(BastionKeyVerification.parseNumber(''), isNull);
  });

  testWidgets('a check with no answer ends with a reason instead of waiting for ever', (tester) async {
    final saved = MeshtasticRadioCoordinator.keyVerificationTimeout;
    MeshtasticRadioCoordinator.keyVerificationTimeout = const Duration(seconds: 90);
    addTearDown(() => MeshtasticRadioCoordinator.keyVerificationTimeout = saved);
    final radio = MeshtasticRadioCoordinator(background: _NoKeeper(), bluetooth: _Bluetooth());
    addTearDown(radio.dispose);

    await radio.startKeyVerification(7);
    expect(radio.keyVerificationTarget, 7);
    await tester.pump(const Duration(seconds: 89));
    expect(radio.keyVerificationTarget, 7);
    await tester.pump(const Duration(seconds: 2));
    expect(radio.keyVerificationTarget, isNull);
    expect(radio.keyVerification, isNull);
    expect(radio.keyVerificationProblem, contains("didn't answer in time"));
  });

  test('the admin session sends key verification to the radio', () async {
    final radio = FakeAdminRadio();
    final admin = MeshtasticAdminSession(
      incoming: radio.incoming.stream,
      send: radio.send,
      localNodeNum: localNode,
      timeout: const Duration(seconds: 2),
    );
    await admin.keyVerification(BastionKeyVerification.start(0x42));
    final sent = radio.received.lastWhere((m) => m.hasKeyVerification());
    expect(sent.keyVerification.remoteNodenum, 0x42);
    await admin.dispose();
  });

  group('sheet', () {
    late _Radio radio;
    setUp(() => radio = _Radio());
    tearDown(() => radio.dispose());

    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(onPressed: () => showKeyVerificationSheet(context, radio), child: const Text('go')),
          ),
        ),
      ));
      await tester.tap(find.text('go'));
      // The waiting state spins, so it never settles.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('outgoing: wait, enter the number, compare and confirm', (tester) async {
      await open(tester);
      expect(find.textContaining('Waiting for their radio'), findsOneWidget);

      radio.show(KeyVerificationEnterNumber(nonce: Int64(3), remoteName: 'Ridge'));
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('kv-number-field')), '12a');
      await tester.tap(find.byKey(const ValueKey('kv-send')));
      await tester.pump();
      expect(find.text('Enter the 6-digit number.'), findsOneWidget);
      expect(radio.answers, isEmpty);
      await tester.enterText(find.byKey(const ValueKey('kv-number-field')), '123 456');
      await tester.tap(find.byKey(const ValueKey('kv-send')));
      await tester.pump();
      expect(radio.answers, ['number 123456']);

      radio.show(KeyVerificationCompare(nonce: Int64(3), remoteName: 'Ridge', characters: 'Q7X2', outgoing: true));
      await tester.pump();
      expect(find.text('Q7X2'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('kv-match')));
      await tester.pumpAndSettle();
      expect(radio.answers.last, 'finish true');
      expect(find.byType(KeyVerificationSheet), findsNothing, reason: 'closes when done');
    });

    testWidgets('incoming: shows the number to read out; cancel says no', (tester) async {
      radio.show(KeyVerificationShowNumber(nonce: Int64(8), remoteName: 'Ridge', securityNumber: 12345));
      await open(tester);
      expect(find.text('012 345'), findsOneWidget);
      expect(find.textContaining('Ridge wants to verify'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('kv-cancel')));
      await tester.pumpAndSettle();
      expect(radio.answers, ['cancel']);
    });
  });
}
