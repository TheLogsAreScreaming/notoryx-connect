import 'package:bastion/generated/meshtastic/config.pb.dart';
import 'package:bastion/generated/meshtastic/mesh.pb.dart';
import 'package:bastion/services/bastion_radio_policy.dart';
import 'package:bastion/services/bastion_region_presets.dart';
import 'package:flutter_test/flutter_test.dart';

typedef P = Config_LoRaConfig_ModemPreset;
typedef R = Config_LoRaConfig_RegionCode;

final _map = LoRaRegionPresetMap(
  groups: [
    LoRaPresetGroup(presets: [P.LONG_FAST, P.LONG_TURBO, P.MEDIUM_FAST], defaultPreset: P.LONG_TURBO),
    LoRaPresetGroup(presets: [P.LONG_FAST, P.MEDIUM_SLOW], defaultPreset: P.LONG_FAST, licensedOnly: true),
  ],
  regionGroups: [
    LoRaRegionPresets(region: R.US, groupIndex: 0),
    LoRaRegionPresets(region: R.EU_868, groupIndex: 1),
  ],
);

void main() {
  test('offers the presets the radio says the region allows', () {
    expect(BastionRegionPresets.presetsFor(_map, R.US), [P.LONG_FAST, P.LONG_TURBO, P.MEDIUM_FAST]);
    expect(BastionRegionPresets.presetsFor(_map, R.EU_868, current: P.SHORT_TURBO),
        [P.LONG_FAST, P.MEDIUM_SLOW, P.SHORT_TURBO], reason: 'the radio’s current preset stays visible');
    expect(BastionRegionPresets.allows(_map, R.EU_868, P.SHORT_TURBO), isFalse);
    expect(BastionRegionPresets.licensedOnly(_map, R.EU_868), isTrue);
    expect(BastionRegionPresets.licensedOnly(_map, R.US), isFalse);
  });

  test('without a map, or for a region it lacks, every preset is offered', () {
    expect(BastionRegionPresets.presetsFor(null, R.US), P.values);
    expect(BastionRegionPresets.presetsFor(_map, R.JP), P.values);
    expect(BastionRegionPresets.allows(null, R.US, P.SHORT_TURBO), isTrue);
  });

  test('choosing a region moves an illegal preset to the region default', () {
    final draft = Config_LoRaConfig(region: R.US, usePreset: true, modemPreset: P.LONG_TURBO);
    BastionRadioPolicy.chooseRegion(draft, R.EU_868, '2.8.3', presets: _map);
    expect(draft.modemPreset, P.LONG_FAST);

    final legal = Config_LoRaConfig(region: R.EU_868, usePreset: true, modemPreset: P.MEDIUM_SLOW);
    BastionRadioPolicy.chooseRegion(legal, R.EU_868, '2.8.3', presets: _map);
    expect(legal.modemPreset, P.MEDIUM_SLOW, reason: 'a legal choice is kept');

    final fresh = Config_LoRaConfig();
    BastionRadioPolicy.chooseRegion(fresh, R.US, '2.8.3', presets: _map);
    expect(fresh.usePreset, isTrue);
    expect(fresh.modemPreset, P.LONG_TURBO, reason: 'first setup takes the map default');
  });
}
