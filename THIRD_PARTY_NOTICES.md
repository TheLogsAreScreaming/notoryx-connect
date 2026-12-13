# Third-party notices

NOTORYX Connect is licensed under GPL-3.0 (see [LICENSE](LICENSE)). It includes
or reimplements logic from the projects below. Their copyright notices and
licences apply to the parts listed. Meshtastic® is a registered trademark of
Meshtastic LLC; NOTORYX Connect is an independent app and is not affiliated
with or endorsed by Meshtastic LLC.

## meshtastic/protobufs (GPL-3.0)

Generated protocol bindings in `lib/generated/` come from
<https://github.com/meshtastic/protobufs> v2.8.3. Licence text:
`licenses/meshtastic-protobufs-GPL-3.0.txt`.

## Behaviour reimplemented from official Meshtastic clients (GPL-3.0)

No source files were copied. The following behaviours were reimplemented in
Dart after reading the upstream change. Copyright © Meshtastic contributors,
GPL-3.0 (same licence text as above).

| Where in Connect | Upstream reference |
|---|---|
| `lib/services/meshtastic_handshake.dart`: handshake watchdog that extends while data arrives | Meshtastic-Android PR #6848 |
| `lib/services/meshtastic_handshake.dart`: re-send `want_config` until `my_info` | meshtastic/python PR #1018 |
| `lib/services/bastion_contact_refresh.dart`: hand the radio a DM recipient's contact (`add_contact`) before sending | meshtastic/web PR #1554 (v2.8.0) |
| `lib/services/bastion_firmware.dart`: firmware gate thresholds (refuse below 2.3.15, full support from 2.5.14) | Meshtastic-Android PR #7623, Meshtastic-Apple PR #2445 |
| `lib/services/bastion_radio_lists.dart`: keep favourites and ignored nodes on the radio as well as in the app | Meshtastic-Android PR #8251 |
| `lib/services/meshtastic_stream_transport.dart`: periodic TCP heartbeat (300 s in the Python client), never nonce 1 | meshtastic/python `TCPInterface` heartbeat; Meshtastic-Android PR #7078 |
| `lib/services/bastion_channel_identity.dart`: key channel conversations by channel (name and key), not slot | Meshtastic-Apple PR #2942 |
| `lib/services/bastion_radio_identity.dart`: keep a radio's data when it changes node number on the same link or with the same public key | Meshtastic-Apple PR #2398; firmware PR #11732 (node number from public key) |
| `lib/services/bastion_ble_reconnect.dart`, `BastionBondLost` in `lib/services/bastion_link_errors.dart`: scan before reconnecting, scan-only after repeated failures, lost pairing ends retries | Meshtastic-Android #5912, #6871, #5967; Meshtastic-Apple PR #2442 |
| `lib/services/bastion_phone_position.dart`: rest the phone GPS after 3 fixes in one precision cell, wake on movement | Meshtastic-Android PR #8144 |
| `lib/services/bastion_unheard_nodes.dart`: mark and offer to prune nodes not heard on the current LoRa settings | Meshtastic-Android PR #7055; protobufs #1061 |
| `lib/services/bastion_node_trust.dart`, `SigningPolicyField` in `lib/proto_form.dart`: packet signing policy with confirmation before Strict; node marks (key mismatch > verified > signed > lock) | firmware PR #11422; protobufs #983, #1141; Meshtastic-Android #5976, #6178, #7117; web #1555 |
| `lib/services/bastion_key_verification.dart`, `lib/key_verification_sheet.dart`: key verification (security number, then compare characters) over the admin and ClientNotification messages | firmware PR #6892 and later (KeyVerificationModule); protobufs `KeyVerificationAdmin` |
