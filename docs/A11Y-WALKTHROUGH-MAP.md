# Walkthrough: the map without seeing it (TalkBack and keyboard, largest text)

A script for one person with a device, for issue #231. **It has not been run yet.** Fill in the blanks as you go. Don't tick a step from memory or from the automated tests: write down what was actually spoken.

Time: about 60–90 minutes for Part A (TalkBack) and 30 minutes for Part B (keyboard). The same layout is used for NOTORYX Core's walkthrough (core-releases #7), so both can be done in one sitting.

## Before you start

- [ ] Commit / build tested: `________`  Build type (signed APK / debug): `________`
- [ ] Phone, Android version, TalkBack version: `________`
- [ ] Radio connected and ready, with **at least 3 other nodes placed**, 1 waypoint, and, if possible, a trip with 1 trip contact.
- [ ] **Coverage readings:** at least one drive recorded (Tools → Drives) so that some weak and fair areas exist. Without them, skip A5–A6 and say so.
- [ ] **One traceroute** run to a node (node details → Traceroute), and one to a node that doesn't answer, if you can.
- [ ] Android **Settings → Accessibility → Font size: largest**, **Display size: largest**, **Bold text** on.
- [ ] TalkBack on. Use headphones. Use **swipe right / left** to move, **double-tap** to activate, and the TalkBack menu's **Headings** navigation where it says so.

How to fill in each row: **Spoken** is what TalkBack actually said (copy it as closely as you can). **Pass** means it said what's expected, in an order that made sense, and nothing important was missed or repeated.

## Part A: TalkBack, largest text and display size

| # | Do this | Expect to hear | Spoken | Pass / fail | Notes |
|---|---|---|---|---|---|
| A1 | Open the Map tab. Swipe right until **Map as a list**. | "Map as a list, button". How many swipes did it take? (Swipe count: ___) | | | |
| A2 | Double-tap it. | The page title "Map as a list", then the intro and the summary: "N of M nodes placed" and, with readings, "Coverage map: … strong, … fair, … weak areas, from … readings." | | | |
| A3 | Switch TalkBack to **Headings** and swipe down through them. | Each section heading with its count: "Trip contacts (1)", "Nodes (N)", "Waypoints (N)", "Weak coverage areas (N)", "Fair coverage areas (N), collapsed", "Recent radio routes (N)". | | | |
| A4 | Go to the first node row. | One item, read in one go: name, then "1.2 km north-east • heard 5 min ago • position from 2 h ago" (your numbers), then "double-tap to activate". No part read twice, no stray icons. | | | |
| A5 | Go to the first weak area. | "Weak area, [distance] [direction]", then "[n] readings, average SNR [x] dB • last reading [age]". Two areas never sound the same. | | | |
| A6 | Double-tap the **Fair coverage areas** heading. Swipe right. | It says "expanded", and the fair area rows follow, worded like weak ones. | | | |
| A7 | Go to a radio route row. | "Radio route to [name]", then "Route there: This radio to [relay], [x] dB, [word]; …", then "traced [age]". Never just "route". A node that didn't answer: "No answer: no radio route found". | | | |
| A8 | Double-tap the route row. | The traceroute page for that node opens. Go back: focus returns to the list near where you were. | | | |
| A9 | Double-tap the search field and type **weak** with the on-screen keyboard. Stop typing. | The field is read as "Search the map, edit box". About a second after you stop, "[n] matches" is announced **once**, not on every letter. | | | |
| A10 | Close the keyboard and swipe through the results. | Only the weak areas, plus any route with a weak hop. | | | |
| A11 | Clear the search and type a word that matches nothing, e.g. **zzz**. | "No matches", and on the list: "Nothing matches "zzz"". | | | |
| A12 | Clear the search. Find **Order** and double-tap **Most recent first**. | Each choice is read with whether it's selected ("Most recent first, selected"). The rows below change order. | | | |
| A13 | Double-tap a node row. | Node details open. Find **Point me to it** and open it: direction and distance are spoken. Go back twice to the list. | | | |
| A14 | Leave the list open, with TalkBack on, for **2 minutes** while the radio receives traffic. | No constant chatter. At most one "The map has changed since this list was put in order…" when new nodes or new order arrive, and rows don't jump while focus is on one. | | | |
| A15 | If that message appeared: double-tap **Sort again**. | The list re-sorts and the message goes away. | | | |
| A16 | Scroll to the bottom with TalkBack's scroll gesture. | Nothing cut off or overlapping at the largest text and display size. Each row's text wraps instead of being cut. | | | |
| A17 | Turn the radio's GPS off (or use a radio without a position) and reopen the list. | Rows say "Distance unknown: your radio has no position", and areas are named "Weak area 1", "Weak area 2". | | | |

## Part B: Keyboard only (Windows build; or a Bluetooth keyboard on Android)

Don't touch the mouse or screen. Use Tab, Shift+Tab, Enter, Space, Esc and the arrow keys.

| # | Do this | Expect | What happened | Pass / fail | Notes |
|---|---|---|---|---|---|
| B1 | On the Map screen, press Tab until **Map as a list** has focus. | It's the first toolbar button Tab reaches (at most 2 Tabs), with a focus outline you can see clearly. Its tooltip says "Map as a list (L)". (Tab count: ___) | | | |
| B1a | Press **L**. Then press Esc, and Tab back to **Map as a list**. | L opens Map as a list. Esc returns to the map. | | | |
| B2 | Press Enter. | Map as a list opens. | | | |
| B3 | Press Tab once. | The search field has focus. | | | |
| B4 | Type **north**, wait a second. | Rows facing north stay. With Narrator on, the count is announced once. | | | |
| B5 | Tab twice. | *Nearest first*, then *Most recent first*. Space or Enter selects one. | | | |
| B6 | Keep pressing Tab. | Each tappable row in turn, top to bottom, in the order shown. Rows that can't be opened (waypoints, areas) are skipped. The focused row is always scrolled into view. | | | |
| B7 | On a node row, press Enter. | Node details open. Esc or Alt+Left goes back to the list. | | | |
| B8 | Tab to **Fair coverage areas** and press Enter. | The fair rows appear. | | | |
| B9 | Shift+Tab back up to the search field. | Focus moves backwards in the same order. | | | |

## Results

| Part | Steps passed | Steps failed | Worst problem |
|---|---|---|---|
| A TalkBack | / 17 | | |
| B Keyboard | / 10 | | |

Tester: `________`  Date: `________`

Paste this table, and every failed row with its **Spoken** text, into issue #231. Then update the "Assistive technology" table in [ACCESSIBILITY-LIMITS.md](ACCESSIBILITY-LIMITS.md) and layers 4–5 in [ACCESSIBILITY_AUDIT.md](ACCESSIBILITY_AUDIT.md).
