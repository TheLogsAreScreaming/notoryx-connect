# NOTORYX Connect privacy policy

_Effective: [DATE OF FIRST PUBLIC RELEASE]_

NOTORYX Connect ("the app") is an independent Android app for talking to LoRa mesh radios that run Meshtastic® firmware. It is published by [PUBLISHER NAME]. This policy explains what the app stores, what it sends, and the choices you have.

## The short version
- There is **no account**, **no analytics** and **no advertising**. We do not sell any of your data. The only data we ever receive is what you choose to send through the optional **Community moderation** and **Coverage sharing** features, which are both off by default.
- What the app keeps stays in its private storage on your phone.
- The app only sends data off your phone when you use a feature that needs to: messaging through your radio, sharing your location if you turn that on, loading map images, looking up terrain heights in the link planner, carrying MQTT for your radio if you turn that on, Community moderation if you turn that on, and uploading a drive to the coverage map if you turn that on.

## What is stored on your phone
Stored in the app's private storage, which other apps cannot read. Uninstalling the app deletes it.
- Chat history and queued outgoing messages, kept separately for each radio (the newest 500 messages per radio).
- NodeVault: the mesh nodes your radios have heard, with any favorites and notes you add.
- Waypoints received from the mesh.
- Incident log entries and coverage records, only if you create them.
- App settings (alerts, bot replies, location sharing, appearance).
- Map images for areas you have viewed, kept so the map works offline.

## What leaves your phone, and where it goes
- **Messages you send** go over Bluetooth to your own radio, which transmits them on the mesh. Anyone with the same channel key can read them, and on public default channels that key is widely known. Mesh radio is not a secure or guaranteed delivery channel.
- **Your phone's location** is sent to your radio **only if you turn on "Share phone location"**. Your radio then broadcasts it to the mesh. You can choose to round it to about 360 m, 1.5 km or 6 km on your phone before it is sent. It is off by default.
- **Requests you start** (position, telemetry, traceroute, Store & Forward history) are sent through your radio to other nodes.
- **Map images** are downloaded from OpenStreetMap's tile servers when you view the map. Like any website, those servers see your IP address and the map area requested. See the [OpenStreetMap Foundation privacy policy](https://osmfoundation.org/wiki/Privacy_Policy).
- **Community moderation** is off unless you turn it on (Tools → Community moderation). While it is on, the app downloads the moderators' advisory ban list (node IDs and case numbers only) from sentinel-relay.meshmayhem.org every few hours. When you report a node, it sends that node's ID and name, the reason you pick, your optional note and, if you leave it ticked, the one message you reported (at most 280 characters). An appeal sends the case number, your statement and any contact you give. NOTORYX moderators read reports and appeals; your own name, node ID and location are not sent with a report, but the relay sees your IP address. Turning the feature off deletes the downloaded list and any unsent reports.
- **Coverage sharing** is off unless you turn it on (Drive → Share with the coverage map), and the app shows what is sent before it turns on. A drive goes only when you press Upload for it, unless you also turn on **Always upload when a drive ends**, which sends each drive as it ends without asking. An upload goes to coverage.meshmayhem.org and contains map areas about 1 km across where your radio heard a node directly, the quarter hour it happened, the signal strength, how many packets were heard, and the node numbers heard. It never contains your route, exact positions, message text or your radio's identity. The first and last 2 areas of each drive are left out. Uploads are signed with a key the app makes on your phone only for this, and can carry a mapper name if you enter one. The map is public and shows the areas, signal and node numbers; the mapper name is shown only to map members. Each upload also carries a random id the app makes for that drive (it says nothing about you or the drive) and, if you ran transmit tests, how many tests a nearby node passed on and how many it didn't, per area and quarter hour, with the same start and end areas left out. The server sees your IP address. **Show me on the leaderboard** is off unless you turn it on; it lists your phone's uploads under a handle you choose (or as Unnamed mapper), separate from the mapper name. **Make a link to this drive** creates a public link that shows the areas that drive uploaded and the days it ran, until you take it down. **Erase my uploads** removes everything your phone sent, including transmit test results, drive links and your leaderboard entry.
- **Backups** you create are encrypted with your password and saved wherever you choose (for example Files or Drive). We never receive them.

## Permissions
- **Bluetooth (nearby devices):** to find and connect to your radio. The scan does not determine your location.
- **Location:** only for sharing your phone's location with the mesh and recording coverage, both off unless you turn them on. While you record a drive, location keeps running with the screen off and a notification (Android) or the blue location indicator (iOS) shows; drive readings stay on your phone.
- **Camera:** only to scan channel QR codes when you choose to.
- **Notifications and foreground service:** to keep the radio connection open in the background and to show message and field alerts.
- **Internet:** to download map images, to look up terrain heights when you use the link planner (the points you plan between go to Open-Meteo), and, only if you turn on "Carry MQTT through this phone", to pass your radio's MQTT traffic to the broker set on your radio.

## Your choices
- Turn location sharing off at any time, or choose an approximate precision (Settings).
- Delete chat history, or all data the app stores, in **Settings → Privacy & data**. Uninstalling the app also deletes everything.
- Field alerts and bot replies are off or adjustable in Settings.
- Turn coverage sharing off, or erase everything you uploaded to the coverage map, on the Drive screen.

## Children
The app is not directed at children under 13.

## Changes
If this policy changes, the new version will be published at this address with a new effective date.

## Contact
[CONTACT EMAIL]

Meshtastic® is a registered trademark of Meshtastic LLC. NOTORYX Connect is independently developed and is not affiliated with, sponsored by, or endorsed by Meshtastic LLC.
