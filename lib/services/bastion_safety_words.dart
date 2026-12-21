import '../l10n/generated/app_localizations.dart';
import 'bastion_safety_message.dart';

/// The heading for a received safety message, or null for one that needs
/// none: a check-in or an "Are you OK?" already reads as plain words.
String? safetyTitle(AppLocalizations l, SafetyMessage m) => switch (m.kind) {
      SafetyKind.sos => l.safetySos,
      SafetyKind.allClear => l.safetyAllClear,
      SafetyKind.drill => l.safetyDrill,
      SafetyKind.checkIn || SafetyKind.okRequest => null,
    };

/// The notification title for a safety message from [name], or null as for
/// [safetyTitle].
String? safetyTitleFrom(AppLocalizations l, SafetyMessage m, String name) => switch (m.kind) {
      SafetyKind.sos => l.safetySosFrom(name),
      SafetyKind.allClear => l.safetyAllClearFrom(name),
      SafetyKind.drill => l.safetyDrillFrom(name),
      SafetyKind.checkIn || SafetyKind.okRequest => null,
    };

/// What a beacon means in words, since its text is only codes. Null for
/// messages that already are words.
String? safetyExplanation(AppLocalizations l, SafetyMessage m) => !m.isBeacon
    ? null
    : switch (m.kind) {
        SafetyKind.sos => l.safetySosBeacon,
        SafetyKind.allClear => l.safetyAllClearBeacon,
        SafetyKind.drill => l.safetyDrillBeacon,
        SafetyKind.checkIn || SafetyKind.okRequest => null,
      };

/// One line for lists: a beacon in words, anything else as sent.
String safetyPreview(AppLocalizations l, String text) {
  final m = SafetyMessage.parse(text);
  if (m == null || !m.isBeacon) return text;
  final title = safetyTitle(l, m)!;
  return m.note.isEmpty ? title : '$title: ${m.note}';
}
