import 'bastion_firmware.dart';
import 'meshtastic_node_database.dart';

/// One change to the radio's favourite or ignore list.
enum RadioListChange { favorite, unfavorite, ignore, unignore }

/// Keeps the radio's own favourite and ignore flags in step with the app's
/// lists (Meshtastic-Android #8251 manages them on the radio too).
///
/// The app's lists stay the source of truth; the radio copy means a
/// favourite survives the radio pruning its NodeDB and an ignored node is
/// dropped by the radio itself. Nothing set on the radio by another app is
/// ever removed by a reconcile: only explicit changes in this app remove.
abstract final class BastionRadioLists {
  /// set_favorite_node and remove_favorite_node.
  static const favoritesSince = (2, 5, 0);

  /// set_ignored_node and remove_ignored_node; conservative floor.
  static const ignoreSince = (2, 6, 0);

  /// Most writes one reconcile sends after connecting.
  static const maxReconcileWrites = 40;

  static bool supports(RadioListChange change, String? firmwareVersion) =>
      switch (change) {
        RadioListChange.favorite ||
        RadioListChange.unfavorite =>
          BastionFirmware.atLeast(firmwareVersion, favoritesSince),
        RadioListChange.ignore ||
        RadioListChange.unignore =>
          BastionFirmware.atLeast(firmwareVersion, ignoreSince),
      };

  /// Writes that bring the radio's flags up to the app's lists, for nodes
  /// the radio already knows. Additions only.
  static List<(int, RadioListChange)> reconcile({
    required List<MeshtasticNode> radioNodes,
    required Set<int> favorites,
    required Set<int> ignored,
    required int? localNodeNum,
    required String? firmwareVersion,
  }) {
    final out = <(int, RadioListChange)>[];
    for (final node in radioNodes) {
      if (node.num == localNodeNum) continue;
      if (ignored.contains(node.num)) {
        if (!node.radioIgnored &&
            supports(RadioListChange.ignore, firmwareVersion)) {
          out.add((node.num, RadioListChange.ignore));
        }
      } else if (favorites.contains(node.num) &&
          !node.radioFavorite &&
          supports(RadioListChange.favorite, firmwareVersion)) {
        out.add((node.num, RadioListChange.favorite));
      }
      if (out.length >= maxReconcileWrites) break;
    }
    return out;
  }
}
