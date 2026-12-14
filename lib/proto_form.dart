import 'dart:convert';

import 'package:fixnum/fixnum.dart';
import 'package:flutter/material.dart';
import 'package:protobuf/protobuf.dart';

import 'generated/meshtastic/config.pb.dart';
import 'l10n/generated/app_localizations.dart';
import 'services/bastion_field_metadata.dart';
import 'services/bastion_node_trust.dart';
import 'services/bastion_radio_policy.dart';

/// Renders an editable form for any generated protobuf message.
///
/// Used for Meshtastic settings that have no hand-built editor, so every
/// config and module field the firmware defines is reachable. Labels, help
/// text, units, bounds, firmware gates and secret fields come from the
/// meshtastic/protobufs field metadata registry ([BastionFieldMetadata])
/// where it describes the field. Bytes fields (keys) are edited as base64;
/// repeated bytes (admin keys) as a list. Other repeated fields are shown
/// read-only. Nested messages are created only when one of their fields is
/// edited, so viewing never marks a draft dirty.
class ProtoFieldList extends StatelessWidget {
  const ProtoFieldList({
    super.key,
    required this.message,
    required this.writable,
    required this.changed,
    this.hiddenFields = const {},
    this.notice,
    this.firmwareVersion,
  });

  /// The radio's firmware, for settings that need a newer one; null when
  /// unknown (then nothing is gated).
  final String? firmwareVersion;

  /// The values to display. May be a read-only default for an unset field.
  final GeneratedMessage message;

  /// Returns the writable message to edit, creating it if needed.
  final GeneratedMessage Function() writable;

  final VoidCallback changed;

  /// Field numbers of [message] not shown; their values are left as they are.
  final Set<int> hiddenFields;

  /// Shown above the fields, e.g. why some are hidden.
  final String? notice;

  static int _base(int type) => PbFieldType.baseType(type);

  static bool _isInt32(int base) => const {
    PbFieldType.INT32_BIT,
    PbFieldType.SINT32_BIT,
    PbFieldType.UINT32_BIT,
    PbFieldType.FIXED32_BIT,
    PbFieldType.SFIXED32_BIT,
  }.contains(base);

  static bool _isInt64(int base) => const {
    PbFieldType.INT64_BIT,
    PbFieldType.SINT64_BIT,
    PbFieldType.UINT64_BIT,
    PbFieldType.FIXED64_BIT,
    PbFieldType.SFIXED64_BIT,
  }.contains(base);

  static bool _isUnsigned(int base) => const {
    PbFieldType.UINT32_BIT,
    PbFieldType.FIXED32_BIT,
    PbFieldType.UINT64_BIT,
    PbFieldType.FIXED64_BIT,
  }.contains(base);

  /// "positionBroadcastSecs" → "Position broadcast secs".
  static String label(String name) {
    final words = name
        .replaceAllMapped(RegExp(r'(?<=[a-z0-9])([A-Z])'), (m) => ' ${m[1]}')
        .toLowerCase();
    return words.isEmpty ? words : words[0].toUpperCase() + words.substring(1);
  }

  static String enumLabel(ProtobufEnum value) => value.name
      .split('_')
      .map((w) => w.isEmpty ? w : w[0] + w.substring(1).toLowerCase())
      .join(' ');

  void _set(int tag, Object value) {
    final target = writable();
    // A value this build can't read is kept in unknownFields and written
    // after the known fields, so it would silently win over the edit.
    if (target.unknownFields.hasField(tag)) {
      target.unknownFields.clearField(tag);
    }
    target.setField(tag, value);
    changed();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (message is Config_LoRaConfig &&
          BastionRadioPolicy.showUsNotice(message as Config_LoRaConfig))
        const Padding(
          padding: EdgeInsets.all(12),
          child: Text(BastionRadioPolicy.usNotice),
        ),
      if (message is Config_LoRaConfig)
        const Padding(
          padding: EdgeInsets.all(12),
          child: Text(BastionRadioPolicy.compatibilityNotice),
        ),
      if (notice != null)
        Padding(padding: const EdgeInsets.all(12), child: Text(notice!)),
      for (final field in message.info_.sortedByTag)
        if (!hiddenFields.contains(field.tagNumber)) _field(context, field),
    ],
  );

  Widget _field(BuildContext context, FieldInfo<dynamic> field) {
    final tag = field.tagNumber;
    final meta = BastionFieldMetadata.of(message, field);
    final language = Localizations.localeOf(context).languageCode;
    final name = BastionFieldMetadata.translate(meta?.label, language) ?? label(field.name);
    final help = BastionFieldMetadata.translate(meta?.description, language);
    final unit = meta?.unit;
    final base = _base(field.type);
    final value = message.getField(tag);

    switch (BastionFieldMetadata.fit(meta, firmwareVersion)) {
      case FieldFit.tooNew:
        return ListTile(
          key: ValueKey('proto-too-new-$tag'),
          contentPadding: EdgeInsets.zero,
          title: Text(name),
          subtitle: Text(AppLocalizations.of(context).formNeedsFirmware(meta!.sinceFirmware!)),
          enabled: false,
        );
      case FieldFit.retired when !message.hasField(tag):
        // The radio no longer reads it; shown only while it holds a value.
        return const SizedBox.shrink();
      case _:
        break;
    }

    // The generic editor must honor the same capability gate as the LoRa page.
    if (message is Config_LoRaConfig &&
        tag == 106 &&
        !BastionRadioPolicy.canControlLna(message as Config_LoRaConfig)) {
      return const ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('External LNA'),
        subtitle: Text(
          'This radio has not reported a controllable external LNA',
        ),
        enabled: false,
      );
    }

    if (message is Config_SecurityConfig && tag == 9) {
      if (firmwareVersion != null && !BastionSigningPolicy.supported(firmwareVersion)) {
        final l = AppLocalizations.of(context);
        return ListTile(
          key: const ValueKey('signing-policy-unsupported'),
          contentPadding: EdgeInsets.zero,
          title: Text(l.sigPolicyTitle),
          subtitle: Text(l.sigPolicyUnsupported),
          enabled: false,
        );
      }
      if (!message.unknownFields.hasField(tag)) {
        return SigningPolicyField(
          value: value as Config_SecurityConfig_PacketSignaturePolicy,
          onChanged: (v) => _set(tag, v),
        );
      }
    }

    if (field.isRepeated && !field.isMapField && base == PbFieldType.BYTES_BIT) {
      return _BytesListValue(
        key: ValueKey('proto-bytes-list-$tag'),
        keyLength: message is Config_SecurityConfig ? 32 : null,
        // The radio stores at most three admin keys (config.options
        // admin_key max_count:3); more would make it reject the write.
        maxCount: message is Config_SecurityConfig ? 3 : null,
        label: name,
        help: help,
        sensitive: meta?.sensitive ?? false,
        initial: [for (final b in value as List) List<int>.from(b as List<int>)],
        onChanged: (list) {
          final target = writable();
          if (target.unknownFields.hasField(tag)) target.unknownFields.clearField(tag);
          final repeated = target.getField(tag) as List;
          repeated
            ..clear()
            ..addAll(list);
          changed();
        },
      );
    }
    if (field.isRepeated || field.isMapField) {
      final count = (value as List).length;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(name),
        subtitle: Text(
          '$count item${count == 1 ? '' : 's'} • not editable here',
        ),
      );
    }
    if (field.isGroupOrMessage) {
      GeneratedMessage nested() {
        final parent = writable();
        if (!parent.hasField(tag)) parent.setField(tag, field.subBuilder!());
        return parent.getField(tag) as GeneratedMessage;
      }

      return ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text(name),
        childrenPadding: const EdgeInsetsDirectional.only(start: 16, bottom: 8),
        children: [
          ProtoFieldList(
            message: value as GeneratedMessage,
            writable: nested,
            changed: changed,
            firmwareVersion: firmwareVersion,
          ),
        ],
      );
    }
    if (field.isEnum && message.unknownFields.hasField(tag)) {
      // Newer firmware set a value this app doesn't know. Showing the
      // default instead would mislead, so it is shown and left alone.
      final raw = message.unknownFields.getField(tag)?.varints.lastOrNull;
      return ListTile(
        key: ValueKey('proto-newer-$tag'),
        contentPadding: EdgeInsets.zero,
        title: Text(name),
        subtitle: Text(AppLocalizations.of(context).formNewerValue('${raw ?? '?'}')),
        enabled: false,
      );
    }
    if (field.isEnum) {
      final values = field.enumValues!;
      final current = value as ProtobufEnum;
      return DropdownButtonFormField<ProtobufEnum>(
        initialValue: values.contains(current) ? current : null,
        isExpanded: true,
        decoration: InputDecoration(labelText: name, helperText: help, helperMaxLines: 3),
        items: [
          for (final v in values)
            DropdownMenuItem(value: v, child: Text(enumLabel(v))),
        ],
        onChanged: (v) {
          if (v != null) _set(tag, v);
        },
      );
    }
    if (base == PbFieldType.BOOL_BIT) {
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(name),
        subtitle: help == null ? null : Text(help),
        value: value as bool,
        onChanged: (v) => _set(tag, v),
      );
    }
    // Keys are 32 bytes. The public key follows from the private key, so it
    // is shown, not edited.
    final isKey = message is Config_SecurityConfig && (tag == 1 || tag == 2 || tag == 3);
    if (base == PbFieldType.BYTES_BIT && message is Config_SecurityConfig && tag == 1) {
      final key = base64Encode(value as List<int>);
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(name),
        subtitle: SelectableText(key.isEmpty ? '-' : key),
      );
    }
    if (base == PbFieldType.BYTES_BIT) {
      final l = AppLocalizations.of(context);
      String? check(String v) {
        final bytes = decodeBase64(v);
        if (bytes == null) return l.formBase64Invalid;
        // An empty private key makes the radio generate a new identity (and,
        // on 2.8, a new node number), so it is never saved from here.
        if (isKey && bytes.length != 32 && (tag == 2 || bytes.isNotEmpty)) return l.formKeyLength;
        return null;
      }
      return _TextValue(
        key: ValueKey(tag),
        label: name,
        help: help ?? l.formBase64Help,
        secret: meta?.sensitive ?? false,
        initial: base64Encode(value as List<int>),
        validator: check,
        onChanged: (v) {
          if (check(v) == null) _set(tag, decodeBase64(v)!);
        },
      );
    }
    if (base == PbFieldType.STRING_BIT) {
      return _TextValue(
        key: ValueKey(tag),
        label: name,
        help: help,
        secret: meta?.sensitive ?? false,
        initial: value as String,
        onChanged: (v) => _set(tag, v),
      );
    }
    if (base == PbFieldType.DOUBLE_BIT || base == PbFieldType.FLOAT_BIT) {
      return _TextValue(
        key: ValueKey(tag),
        label: name,
        help: help,
        unit: unit,
        initial: '$value',
        keyboardType: const TextInputType.numberWithOptions(
          decimal: true,
          signed: true,
        ),
        validator: (v) {
          final parsed = double.tryParse(v);
          if (parsed == null) return 'Enter a number';
          return BastionFieldMetadata.outOfRange(meta, parsed);
        },
        onChanged: (v) {
          final parsed = double.tryParse(v);
          if (parsed != null && BastionFieldMetadata.outOfRange(meta, parsed) == null) _set(tag, parsed);
        },
      );
    }
    if (_isInt32(base) || _isInt64(base)) {
      final unsigned = _isUnsigned(base);
      int? parse(String v) {
        final parsed = int.tryParse(v.trim());
        if (parsed == null || (unsigned && parsed < 0)) return null;
        if (_isInt32(base) &&
            (unsigned ? parsed > 0xffffffff : parsed.abs() > 0x7fffffff)) {
          return null;
        }
        return parsed;
      }

      return _TextValue(
        key: ValueKey(tag),
        label: name,
        help: help,
        unit: unit,
        initial: '$value',
        keyboardType: TextInputType.numberWithOptions(signed: !unsigned),
        validator: (v) {
          final parsed = parse(v);
          if (parsed == null) {
            return unsigned ? 'Enter a whole number, 0 or more' : 'Enter a whole number';
          }
          return BastionFieldMetadata.outOfRange(meta, parsed);
        },
        onChanged: (v) {
          final parsed = parse(v);
          if (parsed != null && BastionFieldMetadata.outOfRange(meta, parsed) == null) {
            _set(tag, _isInt64(base) ? Int64(parsed) : parsed);
          }
        },
      );
    }
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(name),
      subtitle: Text('$value'),
    );
  }
}

/// Bytes from base64 text (blank is empty), or null when it isn't base64.
List<int>? decodeBase64(String text) {
  final t = text.trim();
  if (t.isEmpty) return const [];
  try {
    return base64Decode(t.length % 4 == 0 ? t : t.padRight(t.length + (4 - t.length % 4), '='));
  } on FormatException {
    return null;
  }
}

class _TextValue extends StatefulWidget {
  const _TextValue({
    super.key,
    required this.label,
    required this.initial,
    required this.onChanged,
    this.keyboardType,
    this.validator,
    this.help,
    this.unit,
    this.secret = false,
  });

  final String label;
  final String initial;
  final ValueChanged<String> onChanged;
  final TextInputType? keyboardType;
  final String? Function(String)? validator;
  final String? help;
  final String? unit;

  /// A password or key: hidden until the person asks to see it.
  final bool secret;

  @override
  State<_TextValue> createState() => _TextValueState();
}

class _TextValueState extends State<_TextValue> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  String? _error;
  late bool _hidden = widget.secret;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _controller,
      keyboardType: widget.keyboardType,
      obscureText: _hidden,
      enableSuggestions: !widget.secret,
      autocorrect: !widget.secret,
      decoration: InputDecoration(
        labelText: widget.label,
        errorText: _error,
        helperText: widget.help,
        helperMaxLines: 3,
        suffixText: widget.unit,
        suffixIcon: widget.secret
            ? IconButton(
                tooltip: _hidden
                    ? AppLocalizations.of(context).formReveal
                    : AppLocalizations.of(context).formHide,
                icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                onPressed: () => setState(() => _hidden = !_hidden),
              )
            : null,
      ),
      onChanged: (v) {
        setState(() => _error = widget.validator?.call(v));
        widget.onChanged(v);
      },
    );
  }
}

/// A list of keys (repeated bytes, such as the admin keys) edited as base64,
/// one per line, with add and remove.
class _BytesListValue extends StatefulWidget {
  const _BytesListValue({
    super.key,
    required this.label,
    required this.initial,
    required this.onChanged,
    this.help,
    this.sensitive = false,
    this.keyLength,
    this.maxCount,
  });

  final String label;
  final String? help;
  final bool sensitive;

  /// The length every entry must have, when fixed (32 for keys).
  final int? keyLength;

  /// The most entries the radio keeps, when limited.
  final int? maxCount;
  final List<List<int>> initial;
  final ValueChanged<List<List<int>>> onChanged;

  @override
  State<_BytesListValue> createState() => _BytesListValueState();
}

class _BytesListValueState extends State<_BytesListValue> {
  late final List<TextEditingController> _rows = [
    for (final b in widget.initial) TextEditingController(text: base64Encode(b)),
  ];
  final _errors = <int, String>{};

  @override
  void dispose() {
    for (final c in _rows) {
      c.dispose();
    }
    super.dispose();
  }

  bool _wrongLength(List<int> bytes) =>
      widget.keyLength != null && bytes.isNotEmpty && bytes.length != widget.keyLength;

  void _publish() {
    final values = <List<int>>[];
    for (final c in _rows) {
      final bytes = decodeBase64(c.text);
      if (bytes == null || _wrongLength(bytes)) return;
      if (bytes.isNotEmpty) values.add(bytes);
    }
    final max = widget.maxCount;
    if (max != null && values.length > max) return;
    widget.onChanged(values);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final type = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(widget.label, style: type.titleSmall),
        if (widget.help != null) Text(widget.help!, style: type.bodySmall),
        for (var i = 0; i < _rows.length; i++)
          Row(children: [
            Expanded(
              child: TextField(
                key: ValueKey('${widget.key}-row-$i'),
                controller: _rows[i],
                obscureText: widget.sensitive,
                decoration: InputDecoration(
                  labelText: '${widget.label} ${i + 1}',
                  helperText: l.formBase64Help,
                  errorText: _errors[i],
                ),
                onChanged: (v) {
                  setState(() {
                    final bytes = decodeBase64(v);
                    if (bytes == null) {
                      _errors[i] = l.formBase64Invalid;
                    } else if (_wrongLength(bytes)) {
                      _errors[i] = l.formKeyLength;
                    } else {
                      _errors.remove(i);
                    }
                  });
                  _publish();
                },
              ),
            ),
            IconButton(
              tooltip: l.formRemove,
              icon: const Icon(Icons.remove_circle_outline),
              onPressed: () {
                setState(() {
                  _rows.removeAt(i).dispose();
                  _errors.clear();
                });
                _publish();
              },
            ),
          ]),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: ValueKey('${widget.key}-add'),
            icon: const Icon(Icons.add),
            label: Text(l.formAdd),
            onPressed: widget.maxCount != null && _rows.length >= widget.maxCount!
                ? null
                : () => setState(() => _rows.add(TextEditingController())),
          ),
        ),
      ]),
    );
  }
}

/// Compatible / Balanced / Strict with what each does, and a confirmation
/// before Strict, which drops every unsigned packet.
class SigningPolicyField extends StatelessWidget {
  const SigningPolicyField({super.key, required this.value, required this.onChanged});

  final Config_SecurityConfig_PacketSignaturePolicy value;
  final ValueChanged<Config_SecurityConfig_PacketSignaturePolicy> onChanged;

  Future<void> _choose(BuildContext context, Config_SecurityConfig_PacketSignaturePolicy choice) async {
    if (choice == value) return;
    if (BastionSigningPolicy.needsConfirmation(choice)) {
      final l = AppLocalizations.of(context);
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          icon: const Icon(Icons.warning_amber_rounded),
          title: Text(l.sigPolicyStrictConfirmTitle),
          content: Text(l.sigPolicyStrictConfirmBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(MaterialLocalizations.of(dialog).cancelButtonLabel),
            ),
            FilledButton(
              key: const ValueKey('signing-strict-confirm'),
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(l.sigPolicyStrictConfirm),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    onChanged(choice);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    String title(Config_SecurityConfig_PacketSignaturePolicy p) => switch (p.value) {
      1 => l.sigPolicyBalanced,
      2 => l.sigPolicyStrict,
      _ => l.sigPolicyCompatible,
    };
    String help(Config_SecurityConfig_PacketSignaturePolicy p) => switch (p.value) {
      1 => l.sigPolicyBalancedHelp,
      2 => l.sigPolicyStrictHelp,
      _ => l.sigPolicyCompatibleHelp,
    };
    return Column(
      key: const ValueKey('signing-policy'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 4),
          child: Text(l.sigPolicyTitle, style: Theme.of(context).textTheme.titleSmall),
        ),
        RadioGroup<Config_SecurityConfig_PacketSignaturePolicy>(
          groupValue: value,
          onChanged: (v) {
            if (v != null) _choose(context, v);
          },
          child: Column(children: [
            for (final p in BastionSigningPolicy.choices)
              RadioListTile<Config_SecurityConfig_PacketSignaturePolicy>(
                key: ValueKey('signing-${p.value}'),
                contentPadding: EdgeInsets.zero,
                value: p,
                title: Text(title(p)),
                subtitle: Text(help(p)),
              ),
          ]),
        ),
      ],
    );
  }
}
