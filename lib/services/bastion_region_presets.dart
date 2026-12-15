import '../generated/meshtastic/config.pb.dart';
import '../generated/meshtastic/mesh.pb.dart';

/// The firmware's region→preset map (FromRadio.region_presets, firmware
/// 2.8+; protobufs #951): which modem presets each region allows, its
/// default, and whether it is for licensed operators only. Older firmware
/// sends none, and then every preset is offered as before.
abstract final class BastionRegionPresets {
  static LoRaPresetGroup? groupFor(LoRaRegionPresetMap? map, Config_LoRaConfig_RegionCode region) {
    if (map == null) return null;
    for (final entry in map.regionGroups) {
      if (entry.region == region) {
        final i = entry.groupIndex;
        return i >= 0 && i < map.groups.length ? map.groups[i] : null;
      }
    }
    return null;
  }

  /// Presets to offer for [region]: the map's list, plus [current] when the
  /// radio is set to one the map doesn't list (so it is shown, not lost).
  static List<Config_LoRaConfig_ModemPreset> presetsFor(
    LoRaRegionPresetMap? map,
    Config_LoRaConfig_RegionCode region, {
    Config_LoRaConfig_ModemPreset? current,
  }) {
    final group = groupFor(map, region);
    if (group == null || group.presets.isEmpty) return Config_LoRaConfig_ModemPreset.values;
    return [
      ...group.presets,
      if (current != null && !group.presets.contains(current)) current,
    ];
  }

  /// Whether [preset] is allowed in [region]; true when the radio sent no map.
  static bool allows(LoRaRegionPresetMap? map, Config_LoRaConfig_RegionCode region, Config_LoRaConfig_ModemPreset preset) {
    final group = groupFor(map, region);
    return group == null || group.presets.isEmpty || group.presets.contains(preset);
  }

  static bool licensedOnly(LoRaRegionPresetMap? map, Config_LoRaConfig_RegionCode region) =>
      groupFor(map, region)?.licensedOnly ?? false;
}
