import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:bastion/backup_open_error.dart';
import 'package:bastion/l10n/generated/app_localizations_en.dart';
import 'package:bastion/services/bastion_encrypted_backup.dart';

Matcher _says(String message) =>
    throwsA(isA<FormatException>().having((e) => e.message, 'message', message));

void main() {
  test('encrypted backup roundtrip, randomization and authentication', () async {
    final codec = BastionEncryptedBackup();
    const payload = '{"channels":["secret key"],"name":"☃"}';
    const password = 'a long backup password';
    final a = await codec.encrypt(payload, password);
    final b = await codec.encrypt(payload, password);
    expect(a, isNot(b));
    expect(a, isNot(contains('secret key')));
    expect(await codec.decrypt(a, password), payload);
    await expectLater(codec.decrypt(a, 'incorrect password'), throwsFormatException);
    final modified = jsonDecode(a) as Map<String, dynamic>;
    final ciphertext = base64Decode(modified['ciphertext'] as String);
    ciphertext[0] ^= 1;
    modified['ciphertext'] = base64Encode(ciphertext);
    await expectLater(codec.decrypt(jsonEncode(modified), password), throwsFormatException);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('refuses plaintext, unknown version, short password, huge inputs', () async {
    final codec = BastionEncryptedBackup();
    await expectLater(codec.decrypt('{}', 'password'), throwsFormatException);
    await expectLater(codec.encrypt('data', 'short'), throwsFormatException);
    await expectLater(codec.decrypt('x' * (codec.maxBytes * 2 + 1), 'password'), throwsFormatException);
  });

  test('tells a wrong password apart from a damaged file', () async {
    final codec = BastionEncryptedBackup();
    const payload = '{"settings":true}';
    const password = 'a long backup password';
    final sealed = await codec.encrypt(payload, password);
    expect(jsonDecode(sealed), contains('check'));

    await expectLater(codec.decrypt(sealed, 'incorrect password'), _says(BastionEncryptedBackup.wrongPassword));

    final changed = jsonDecode(sealed) as Map<String, dynamic>;
    final ciphertext = base64Decode(changed['ciphertext'] as String);
    ciphertext[0] ^= 1;
    changed['ciphertext'] = base64Encode(ciphertext);
    await expectLater(codec.decrypt(jsonEncode(changed), password), _says(BastionEncryptedBackup.damaged));

    // A check from another password is a wrong password, never a decrypt.
    final other = jsonDecode(await codec.encrypt(payload, 'another long password')) as Map<String, dynamic>;
    final swapped = (jsonDecode(sealed) as Map<String, dynamic>)..['check'] = other['check'];
    await expectLater(codec.decrypt(jsonEncode(swapped), password), _says(BastionEncryptedBackup.wrongPassword));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('older backups without a check still open, and still cannot tell', () async {
    final codec = BastionEncryptedBackup();
    const password = 'a long backup password';
    final old = (jsonDecode(await codec.encrypt('{"a":1}', password)) as Map<String, dynamic>)..remove('check');
    expect(await codec.decrypt(jsonEncode(old), password), '{"a":1}');
    await expectLater(codec.decrypt(jsonEncode(old), 'incorrect password'),
        _says(BastionEncryptedBackup.wrongPasswordOrDamaged));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('each problem gets its own plain message', () async {
    final l = AppLocalizationsEn();
    expect(backupOpenProblem(l, const FormatException(BastionEncryptedBackup.wrongPassword)), l.pbWrongPassword);
    expect(backupOpenProblem(l, const FormatException(BastionEncryptedBackup.damaged)), l.pbDamaged);
    expect(backupOpenProblem(l, const FormatException(BastionEncryptedBackup.wrongPasswordOrDamaged)),
        l.pbWrongOrDamaged);
    // A file cut short fails as JSON before any password is tried.
    final cut = (await BastionEncryptedBackup().encrypt('{"a":1}', 'a long backup password')).substring(0, 40);
    try {
      jsonDecode(cut);
      fail('expected a JSON error');
    } on FormatException catch (e) {
      expect(backupOpenProblem(l, e), l.pbDamaged);
    }
    expect(backupOpenProblem(l, const FormatException('Use a backup password of at least 12 characters.')), isNull);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
