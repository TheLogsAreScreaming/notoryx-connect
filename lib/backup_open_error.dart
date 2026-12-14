import 'l10n/generated/app_localizations.dart';
import 'services/bastion_encrypted_backup.dart';

/// What to tell the user when an encrypted backup won't open, or null when
/// [error] isn't about opening the backup.
///
/// Backups made from this version on carry a password check, so a wrong
/// password and a damaged file get different messages. Older backups can't
/// tell the two apart.
String? backupOpenProblem(AppLocalizations l, FormatException error) {
  switch (error.message) {
    case BastionEncryptedBackup.wrongPassword:
      return l.pbWrongPassword;
    case BastionEncryptedBackup.damaged:
    case 'Invalid encrypted backup.':
      return l.pbDamaged;
    case BastionEncryptedBackup.wrongPasswordOrDamaged:
      return l.pbWrongOrDamaged;
  }
  // jsonDecode sets a source: the file was cut short or isn't a backup.
  if (error.source != null) return l.pbDamaged;
  return null;
}
