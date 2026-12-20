# Using the map without seeing it: what works and what doesn't

This page lists the limits of the non-visual map in NOTORYX Connect (issue #231). It describes what **Map as a list** can and can't tell you, where its numbers come from, how it behaves offline, what it means for privacy, and which assistive technology has been tested.

**Status, 20 December 2026:** the list, its screen-reader labels and its keyboard order are checked by automated tests (`test/map_list_test.dart`, `test/map_list_a11y_test.dart`, `test/map_list_parity_test.dart`). **No one has yet used it with TalkBack, VoiceOver or a keyboard on a real device.** The device script is in [A11Y-WALKTHROUGH-MAP.md](A11Y-WALKTHROUGH-MAP.md). Until it has been run, read this page as how the app is built, not as tested behaviour.

## What Map as a list gives you

Open it from the map's toolbar (**Map as a list**). Every row is read as one item, and the words spoken are the same words shown on screen.

| Section | Each row says |
|---|---|
| Trip contacts | Name; distance and compass direction from your radio; when last heard; how old its position is; "approximate, within …" when the position was rounded; "stale" when quiet longer than your stale setting |
| Nodes | Same as trip contacts |
| Waypoints | Name; distance and direction |
| Weak coverage areas | "Weak area, 1.2 km north-east" (numbered if two would sound the same); number of readings and average SNR; when the last reading was taken |
| Fair coverage areas | Same as weak areas, folded away under a heading until opened |
| Recent radio routes | "Radio route to …"; each hop with its signal in dB and as a word (strong / fair / weak), or "no answer"; when it was traced |

The top of the page gives the same summary as the map: how many nodes are placed, and, when there are coverage readings, how many areas are strong, fair and weak.

**Search** matches names, node IDs (with or without `!`), direction words ("north-east"), "weak", and relay names in a route. After you stop typing, the number of matches is announced once.

**Order:** *Nearest first* or *Most recent first*. While the page is open, distances and ages keep updating, but rows don't move. If new things arrive or the order would change, the page says so once and offers **Sort again**, so nothing moves under a screen reader's focus.

**Tap or Enter** on a node or trip contact opens its details, where *Point me to it* and *Check terrain* are. On a radio route, it opens that node's traceroute.

## Not supported

These are things the map shows that the list doesn't, or can't, give you:

- **Shapes on the ground.** Terrain, the exact edges of a coverage square, zones, range rings and the offline-map area outline are drawn as shapes. The list gives a point and a distance, not a shape.
- **Clusters and lines.** Which pins sit together, movement trails, and the link lines between nodes aren't described. The network diagram is visual only.
- **Strong coverage areas** aren't listed as rows. The summary counts them.
- **Areas with no readings** aren't listed. A gap in the list doesn't mean there is no coverage there, only that this phone has no reading there.
- **Point me to it for waypoints and coverage areas.** The compass guidance works for nodes only. Waypoint and area rows give distance and direction, and can't be tapped.
- **Walking routes.** "Radio route" means the radios a message went through, never a path on the ground. Saved trail and walking routes aren't in the list.
- **Planning a route, adding a zone or placing a waypoint** still needs the map.
- **The map's toolbar order for keyboards:** on the map screen, a keyboard user tabs through the toolbar buttons to reach Map as a list. A follow-up will put it first.
- **SOS from a desktop keyboard:** the hold-to-send SOS on Home can't yet be reached with Tab. Screen-reader double-tap opens a confirm dialog, but a keyboard can't. This is tracked separately and isn't part of the list.

## Where the numbers come from, and how far to trust them

- **Distance and direction** are measured from **your radio's last GPS position**, not from your phone. If your radio has no position, rows say "Distance unknown: your radio has no position" and areas are numbered instead. Direction is a compass bearing (north is true north), not "ahead" or "left": the list doesn't know which way you're facing. *Point me to it* uses the phone's compass for that.
- **Ages** say when a node was last heard and how old its position is. A position can be hours old even when the node was heard a minute ago. The list can't tell whether someone has moved since.
- **Rounded positions:** nodes that share a rounded position (channel position precision) are marked "approximate, within …". The distance is to the middle of the rounded box.
- **Coverage areas** come only from readings this phone recorded on drives, for the radio connected now. Average SNR uses the same bands as the heatmap: strong ≥ the strong line, fair ≥ the fair line, weak below it.
- **Radio routes** are the newest traceroute this phone ran to each node, saved on this phone. Routes change; an old route may no longer work.

## Offline

- The list needs **no map tiles and no internet**. It works the same with no signal, in airplane mode with the radio over Bluetooth or USB, and with or without an offline map file.
- It shows only what your radio has heard and what this phone recorded. Nothing is fetched to fill in gaps.

## Privacy

- The list shows **the same positions the map shows**, including other people's, to anyone who can see or hear your screen. A screen reader speaks them aloud: use headphones where that matters.
- Opening the list **sends nothing**: no packet to the mesh, nothing to the internet. Search runs on the phone.
- Screen readers and text-to-speech are **operating-system services**. Some text-to-speech voices run in the cloud and may send what they read to their provider. That's outside the app: choose an on-device voice if this matters to you.
- Coverage readings and traceroutes are kept on this phone, as before (traceroutes are included in phone backups). Sending drives to the public coverage map is a separate setting, off unless you turn it on, and the list doesn't change it.

## Assistive technology: tested or not

| Technology | Status |
|---|---|
| Automated Flutter semantics checks (labels, headings, live regions, tap targets, contrast, keyboard Tab order) at 1×, 2× and 3.12× text on 320 and 390 pt wide screens | Passing (automated tests, run with the rest of the suite) |
| Android TalkBack, largest font and display size | **Not yet tested.** Script ready: [A11Y-WALKTHROUGH-MAP.md](A11Y-WALKTHROUGH-MAP.md) |
| Windows keyboard only (Tab, Shift+Tab, Enter, Esc) | **Not yet tested.** Same script |
| macOS VoiceOver / Full Keyboard Access | Not tested |
| iOS VoiceOver | Not tested (iOS isn't released) |
| Windows Narrator | Not tested |
| Android Switch Access, Voice Access | Not tested |
| Linux screen readers | Not supported or tested |
| Braille displays | Not tested |

Widget tests prove the semantics tree, not what a screen reader actually says or how it feels to use. Only the device walkthrough closes that gap.
