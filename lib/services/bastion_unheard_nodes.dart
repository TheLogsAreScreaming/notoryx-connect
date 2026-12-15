import 'bastion_radio_policy.dart';
import 'meshtastic_node_database.dart';

/// Nodes the radio hasn't heard since its LoRa settings changed (firmware
/// 2.8 applies a new preset or region live and reports
/// NodeInfo.heard_on_current_lora per node; after Meshtastic-Android #7055).
abstract final class BastionUnheardNodes {
  /// Whether the radio reports the flag: firmware 2.8 or later, and at least
  /// one node marked heard (older firmware, and 2.8 builds before the field,
  /// leave it unset for every node, which must not read as "all unheard").
  static bool supported(String? firmware, Iterable<MeshtasticNode> nodes) =>
      firmware != null &&
      BastionRadioPolicy.firmwareAtLeast28(firmware) &&
      nodes.any((n) => n.heardOnCurrentLora);

  /// Whether [node] counts as unheard: heard over RF before (so not a node
  /// only known from MQTT or a shared contact), not on the current settings.
  static bool isUnheard(MeshtasticNode node, {int? localNum}) =>
      node.num != localNum &&
      !node.heardOnCurrentLora &&
      !node.viaMqtt &&
      node.lastHeard != null;

  /// Nodes to mark, or none when the radio doesn't report the flag.
  static List<MeshtasticNode> of(
    Iterable<MeshtasticNode> nodes, {
    required String? firmware,
    int? localNum,
  }) {
    final list = nodes.toList();
    if (!supported(firmware, list)) return const [];
    return [for (final n in list) if (isUnheard(n, localNum: localNum)) n];
  }

  /// Of [unheard], the ones offered for removal: favourites and ignored
  /// nodes (the app's or the radio's) are kept, so their marks survive.
  static List<int> prunable(
    Iterable<MeshtasticNode> unheard, {
    required Set<int> favorites,
    Set<int> ignored = const {},
  }) => [
    for (final n in unheard)
      if (!n.radioFavorite &&
          !n.radioIgnored &&
          !favorites.contains(n.num) &&
          !ignored.contains(n.num))
        n.num,
  ];
}
