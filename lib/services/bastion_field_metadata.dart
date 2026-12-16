import 'package:protobuf/protobuf.dart';

import '../generated/meshtastic/field_metadata_l10n.dart';
import '../generated/meshtastic/field_metadata_registry.dart';
import 'bastion_firmware.dart';

/// UI metadata for one settings field, from the meshtastic/protobufs field
/// metadata registry (protobufs #952 and later): label, help text, unit,
/// bounds, the firmware that has it and whether it holds a secret.
class FieldMeta {
  const FieldMeta({
    required this.protoName,
    this.label,
    this.description,
    this.unit,
    this.minValue,
    this.maxValue,
    this.sinceFirmware,
    this.deprecatedSince,
    this.sensitive = false,
    this.diyOnly = false,
    this.adminOnly = false,
  });

  /// The field's name in the .proto, checked against the bindings so a
  /// registry from another protobufs version never labels the wrong field.
  final String protoName;
  final String? label;
  final String? description;
  final String? unit;
  final double? minValue;
  final double? maxValue;
  final String? sinceFirmware;
  final String? deprecatedSince;
  final bool sensitive;
  final bool diyOnly;
  final bool adminOnly;
}

/// Whether a field fits the connected radio's firmware.
enum FieldFit {
  fits,

  /// The radio's firmware is older than the field.
  tooNew,

  /// The radio's firmware no longer reads the field.
  retired,
}

abstract final class BastionFieldMetadata {
  /// Metadata for [field] of [message], or null when the registry has none
  /// (or names a different field under that number).
  static FieldMeta? of(GeneratedMessage message, FieldInfo<dynamic> field) {
    final meta = fieldMetadataRegistry[message.info_.qualifiedMessageName]?[field.tagNumber];
    if (meta == null || meta.protoName != field.protoName) return null;
    return meta;
  }

  /// Metadata for the field of [message] named [protoName] in the .proto,
  /// for forms built by hand around one message.
  static FieldMeta? named(GeneratedMessage message, String protoName) {
    for (final field in message.info_.fieldInfo.values) {
      if (field.protoName == protoName) return of(message, field);
    }
    return null;
  }

  /// [english] (a registry label or description) in [languageCode], from
  /// tool/field_metadata_l10n; English when there is no translation, as
  /// for text a newer protobufs release added.
  static String? translate(String? english, String languageCode) {
    if (english == null) return null;
    return fieldMetadataTranslations[languageCode]?[english] ?? english;
  }

  /// Whether [meta]'s field is offered on [firmware]; unknown firmware fits.
  static FieldFit fit(FieldMeta? meta, String? firmware) {
    final version = BastionFirmware.parse(firmware);
    if (meta == null || version == null) return FieldFit.fits;
    final since = BastionFirmware.parse(meta.sinceFirmware);
    if (since != null && !BastionFirmware.atLeast(firmware, since)) return FieldFit.tooNew;
    final until = BastionFirmware.parse(meta.deprecatedSince);
    if (until != null && BastionFirmware.atLeast(firmware, until)) return FieldFit.retired;
    return FieldFit.fits;
  }

  /// Why [value] is outside [meta]'s bounds, or null when it is inside.
  static String? outOfRange(FieldMeta? meta, num value) {
    if (meta == null) return null;
    final min = meta.minValue;
    final max = meta.maxValue;
    if (min != null && value < min) return '≥ ${_n(min)}';
    if (max != null && value > max) return '≤ ${_n(max)}';
    return null;
  }

  static String _n(double v) => v == v.roundToDouble() ? v.toInt().toString() : '$v';
}
