import 'package:bastion/services/bastion_node_vault.dart';
import 'package:bastion/services/meshtastic_node_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  final t0 = DateTime(2026, 12, 11, 12);
  const node = MeshtasticNode(num: 5, longName: 'Ridge');

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  /// Encounters as stored, read through a fresh vault.
  Future<int?> saved() async {
    final again = BastionNodeVault();
    await again.useRadio(9);
    final records = again.records.where((r) => r.num == node.num);
    return records.isEmpty ? null : records.single.encounters;
  }

  test('a newly met node is saved straight away', () async {
    final vault = BastionNodeVault();
    await vault.useRadio(9);
    await vault.observe(node, at: t0);
    expect(await saved(), 1);
  });

  test('repeat sightings are batched, then saved after the window', () async {
    final vault = BastionNodeVault();
    await vault.useRadio(9);
    await vault.observe(node, at: t0);
    await vault.observe(node, at: t0.add(const Duration(seconds: 5)));
    await vault.observe(node, at: t0.add(const Duration(seconds: 10)));
    expect(await saved(), 1, reason: 'held back inside the 30 s window');

    await vault.observe(node, at: t0.add(const Duration(seconds: 31)));
    expect(await saved(), 4);
    expect(vault.records.single.encounters, 4);
  });

  test('pending sightings are written when the radio changes', () async {
    final vault = BastionNodeVault();
    await vault.useRadio(9);
    await vault.observe(node, at: t0);
    await vault.observe(node, at: t0.add(const Duration(seconds: 5)));

    vault.detach();
    await Future<void>.delayed(Duration.zero);
    expect(await saved(), 2);
  });
}
