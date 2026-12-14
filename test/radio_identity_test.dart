import 'dart:typed_data';

import 'package:bastion/services/bastion_radio_identity.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

Uint8List _key(int seed) => Uint8List.fromList(List.generate(32, (i) => (i + seed) & 0xff));

void main() {
  setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

  test('the same radio with a new node number is recognised', () async {
    final identity = BastionRadioIdentity();
    expect(await identity.previousNumber(_key(1), 0x1111), isNull, reason: 'first sight');
    await identity.remember(_key(1), 0x1111);
    expect(await identity.previousNumber(_key(1), 0x1111), isNull, reason: 'unchanged');
    expect(await identity.previousNumber(_key(1), 0x2222), 0x1111);
    await identity.remember(_key(1), 0x2222);
    expect(await identity.previousNumber(_key(1), 0x2222), isNull);
  });

  test('a different radio is never taken for a known one', () async {
    final identity = BastionRadioIdentity();
    await identity.remember(_key(1), 0x1111);
    expect(await identity.previousNumber(_key(2), 0x2222), isNull);
    final almost = _key(1)..[31] ^= 1;
    expect(await identity.previousNumber(almost, 0x2222), isNull);
  });

  test('missing, short or blank keys are ignored', () async {
    final identity = BastionRadioIdentity();
    await identity.remember(Uint8List(32), 0x1111);
    await identity.remember(Uint8List.fromList([1, 2, 3]), 0x1111);
    await identity.remember(null, 0x1111);
    expect(await SharedPreferencesAsync().getString(BastionRadioIdentity.key), isNull);
    expect(await identity.previousNumber(Uint8List(32), 0x2222), isNull);
    expect(BastionRadioIdentity.usable(_key(1)), isTrue);
  });

  test('a damaged store reads as empty and is replaced', () async {
    await SharedPreferencesAsync().setString(BastionRadioIdentity.key, '{not json');
    final identity = BastionRadioIdentity();
    expect(await identity.previousNumber(_key(1), 1), isNull);
    await identity.remember(_key(1), 5);
    expect(await identity.previousNumber(_key(1), 6), 5);
  });
}
