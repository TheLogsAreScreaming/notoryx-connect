import 'package:flutter/foundation.dart';

import 'bastion_drive_log.dart';

/// Packets one relaying node carried to this radio during a drive.
@immutable
class RelayStat {
  const RelayStat({
    required this.relayByte,
    required this.candidates,
    required this.packets,
    this.meanSnr,
    this.bestSnr,
  });

  /// The last byte of the relaying node's number, as the firmware gives it.
  final int relayByte;

  /// Nodes that may be the relayer, most likely first: those heard
  /// directly on the same drive, else known nodes, whose number ends in
  /// [relayByte]. Empty when none is known.
  final List<int> candidates;

  /// Packets it passed on to this radio.
  final int packets;

  /// Signal of the last hop, from the relayer to this radio.
  final double? meanSnr;
  final double? bestSnr;

  /// Whether exactly one node can be the relayer.
  bool get certain => candidates.length == 1;
}

/// Works out which nodes passed packets on to this radio during a drive.
///
/// The firmware gives only the last byte of the relayer's number, so 256
/// nodes share each value. A node heard directly on the same drive is far
/// more likely than any other, so those are tried first.
abstract final class BastionRelayStats {
  /// The most relayers returned, busiest first.
  static const limit = 12;

  static List<RelayStat> build(
    Iterable<DriveSample> samples, {
    Iterable<int> knownNodes = const [],
  }) {
    final direct = <int>{};
    final byRelay = <int, List<DriveSample>>{};
    for (final s in samples) {
      if (s.hops == HopClass.direct) direct.add(s.from);
      final relay = s.relayByte;
      if (s.hops == HopClass.relayed && relay != null) {
        byRelay.putIfAbsent(relay, () => []).add(s);
      }
    }
    final known = knownNodes.toSet();
    final stats = [
      for (final e in byRelay.entries)
        () {
          bool ends(int n) => n & 0xff == e.key;
          final heard = [
            for (final n in direct)
              if (ends(n)) n,
          ]..sort();
          final others = [
            for (final n in known)
              if (ends(n) && !direct.contains(n)) n,
          ]..sort();
          final snrs = [
            for (final s in e.value)
              if (s.snr case final v? when v.isFinite) v,
          ];
          return RelayStat(
            relayByte: e.key,
            candidates: heard.isNotEmpty ? heard : others,
            packets: e.value.length,
            meanSnr: snrs.isEmpty
                ? null
                : snrs.reduce((a, b) => a + b) / snrs.length,
            bestSnr: snrs.isEmpty ? null : snrs.reduce((a, b) => a > b ? a : b),
          );
        }(),
    ]..sort((a, b) => b.packets.compareTo(a.packets));
    return stats.take(limit).toList();
  }
}
