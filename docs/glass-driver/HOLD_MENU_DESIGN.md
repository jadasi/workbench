# Hold menu design (D7)

STATUS: built (contract revision 12, 2026-12-20); see "Built" below for
what shipped and what changed from this proposal. Mockups: `hold_menu_global`, `hold_menu_contextual`,
`hold_menu_sheet` in `lib/src/glass/preview/scene_gallery.dart`, goldens in
`test/glass/goldens/scenes/`.

Fixed-floor contracts extended: **gestures** (design system section 6 v3.4:
hold gains its one meaning) and **shell** (`SHELL_CONTRACT.md` section 4: the
fixed floor owns the gesture; agents contribute items through
`ui.capabilities`, never claim hold). Wire additions land with the D2
revision 8 bump (agent contract). Owner decisions 7-9 apply: one gesture,
contextual and global menus designed together.

## 1. Interaction model

One gesture, one shell-owned surface: **hold opens the menu**; the menu is a
single list with a contextual section (top) and a global section (below).

- **Open on `hold_start` (code 9).** The wearer gets feedback while still
  holding. The matching `hold_release` (code 10) is swallowed, and tap
  selection is ignored for 400 ms after open, so lifting the finger can
  never select an item. If the latency probe (section 6) shows `hold_start`
  is late or unreliable, fall back to opening on `hold_release`; the rest of
  the design is unchanged.
- **Inside the menu** (the fixed grammar, nothing new): swipe moves focus
  (cursor-only update), tap selects the focused item, double-tap closes and
  returns to the surface underneath; hold again also closes.
- **Close:** double-tap, hold, selecting an item (except a submenu or a
  confirm), a 6 s idle timeout, or a higher-priority surface claiming the
  display (an interrupt closes the menu and wins; the menu does not return).
- **Timeout** counts from the last gesture and is a shell constant, not
  agent-tunable. Timeout closes without acting.
- The footer is the standard `focus / select / back` strip, so the menu
  teaches itself with the same glyphs as every other screen.
- While the menu is open, the surface underneath keeps its state and its
  agent keeps rendering; renders are queued and shown when the menu closes
  (a wearer action beats an agent request, arbitration rule 3).

## 2. One list, two sections

Window and budget facts that shape the list:

- Firmware text shows up to 9 rows, but the cursor dot column is one raster
  image capped at 288 x 144 px, so a **window is 4 rows** (4 x 32 px). Cursor-
  only updates therefore work for exactly four rows. Moving past the window
  edge pages the list (a text rewrite, once per page).
- Image budget: header mark (optional), header status, cursor column,
  footer = 4. The section break is drawn inside the cursor column image (a
  short dashed rule), so no fifth image is needed.

Ordering and limits:

1. **Contextual section first** (at most 3 items), a dashed break, then the
   **global section** (fixed, 4 items): Home, Mute all for 1 h, Quiet hours
   (shows its state, `off` or `on`), and one pinned project. At most 7 rows
   in two windows (`1 of 7` in the header status).
2. Agent HUD status is not a row: it rides in the header status strip
   (`HUD on`), a read-only fact.
3. Contextual rows come first because the likely intent is about what the
   wearer is looking at; the first row is focused on open. On the home
   screen there is no contextual section, the global list is one window, and
   the first useful row (Mute all) is focused.
4. Row text is firmware text (channel rule: words are firmware text); the
   dot and the rule are raster; focus is the dot, no borders. State
   suffixes use a middle dot (`Quiet hours · off`).

## 3. Contextual items per surface

| Surface | Contextual items (<= 3) | Notes |
|---|---|---|
| Focus (agent surface) | Pin as widget, Mute (this agent), Open on phone | Pin makes the surface's document a home widget (glance), subject to the 8 s widget refresh cap |
| Widget on the home screen | Open, Remove from home, Reorder | Reorder is a swipe-to-move mode; double-tap commits |
| Decision (interrupt) | none | See section 5 |
| Seed (home) | none | Global list only |
| Menu itself | none | Hold closes |

"Open on phone" is a phone intent with no agent involvement. "Pin as widget",
"Remove from home" and Mute are phone-side wearer preferences, local only.

## 4. Agent-contributed items

Agents never see or claim the gesture. They may declare, per rendered
surface, a bounded `menuItems` list (a D2/D3 wire addition):

```
"menuItems": [{"id": "snooze", "label": "Snooze 10 min", "risk": "low"}]
```

- Phone-validated before use: at most 3 per surface (shared with the shell's
  own contextual items, which come first and are never displaced), label at
  most 24 characters from the allowed glyph set, id charset-limited, `risk`
  is `low` or `med` only (an agent cannot declare a high-risk item).
- Overflow is dropped and reported in `ui.rendered.status`
  (`menuItems: truncated`).
- Selection emits `ui.event {documentId, kind: "menu", elementId: <id>}` to
  the **owning endpoint only** (per-endpoint isolation, no broadcast). It
  uses the bounded FIFO and acknowledgement discipline of other outbound
  messages; the menu shows `Sent` only after the acknowledgement.
- `ui.capabilities` advertises the limits (max items, label length) and
  whether the wearer has muted the endpoint, so agents can degrade.
- The global section is never agent-writable. The pinned project is chosen
  on the phone (D4 preferences).

## 5. Safety

- **Decisions keep their fixed grammar.** A decision is a trust surface
  (Sentinel principle): it must always look and behave identically, with
  agent name and countdown always visible. Hold during any decision does
  nothing at all (no menu, no feedback), so a stray hold can neither answer,
  arm, nor hide one. Mute and quiet hours need no mid-decision menu:
  decisions expire on TTL and double-tap cancels.
- **High-risk decisions:** hold does nothing, and a stray hold breaks the
  two-swipe arming streak, like an ignored tap.
- **No destructive action without confirm.** Remove from home opens a
  one-row confirm with the same focus-then-tap rules as a `risk: med`
  confirm, default cancel. Mute all is reversible (it expires in 1 h) and
  needs none, but shows a receipt (`Muted · 1 h`) for about two seconds.
- Agent items are low or med only; a `med` agent item always inserts a
  confirm row. A selection never executes on open or on release.
- The menu never shows transcript, message, or notification text; agent
  labels are the only agent-controlled strings and are length- and
  charset-bounded.
- Where hold delivery is not proven (ring), the menu is simply unreachable
  and **no surface depends on it** (shell contract section 4). Every menu
  action has a phone path.

## 6. Hardware considerations

- Hold was verified on the temple over direct BLE (probe 9, firmware
  2.5.0.14: ordered `hold_start`/`hold_release`, unconsumed). Ring holds are
  untested. Hold latency (finger down to `hold_start` arrival) is unmeasured;
  a probe measures it before any code.
- Focus moves inside the menu are cursor-only updates (P24, one small
  image). Paging is a text rewrite plus one cursor repaint and obeys the
  existing image pacing.
- Container budget: text <= 8 (menu uses 1 to 2), images <= 4 (menu uses 3
  or 4). `GlassScene.check()` reports zero findings for all three mockups.
- Opening is a page rebuild, and so is closing. Do not stream agent updates
  while the menu is open.

## 7. Variants

- **A. Full list (recommended).** `hold_menu_global` and
  `hold_menu_contextual`: one list, contextual rows above the dashed break,
  four-row window, header count. Pros: one pattern, matches every other list
  in the system, cursor-only focus. Cons: hides the surface while open;
  seven rows need a page flip.
- **B. Contextual on hold, global on double-hold.** Two menus on two
  gestures. Pros: each list is short. Cons: double-hold is untested and
  close to double-tap, and it breaks "one gesture" (owner decision 9).
  Rejected.
- **C. Bottom sheet (`hold_menu_sheet`).** A bordered sheet over the lower
  half of the surface with three rows plus `More` (which opens variant A).
  Pros: the surface stays readable. Cons: only three rows fit, more rebuild
  churn, two layouts to maintain, and the border spends emphasis. Fits
  contextual-only; global items hide behind `More`.

Recommendation: **A**, opening on `hold_start` with a probe-driven fallback.
Add C later only if wearers want the surface kept in view.

## Built

Built 2026-12-20 (contract revision 12) from the owner's answers:

1. Opens on `hold_start`; the release is swallowed and taps within 400 ms
   of opening are ignored.
2. Idle timeout 20 s, counted from the last gesture.
3. Global section: Home only for now (it dismisses the current surface,
   like double-tap). On the home screen with no widget items, hold does
   nothing.
4. Mute: not built (no mute item yet).
5. Hold during a decision does nothing.
6. Agents may contribute up to 3 `menuItems` per surface. A surface with
   items shows `hold more` in its footer.
7. Pinning: not built (the faster option). Shell contextual items (Pin,
   Remove from home, Reorder, Open on phone) are deferred.
8. No separate latency probe; hold delivery was tested earlier.

The menu is drawn as a plain shell list (the dashed section break and the
header count of the mockups are not built). Agent renders and updates keep
changing the state underneath and are shown when the menu closes; a
decision or an interrupt closes the menu and wins. On the home screen the
items come from the widget being shown. `med` items ask for a Cancel /
Confirm pair with Cancel focused. Code: `display_arbiter.dart` (hold menu
section); tests: `test/glass/hud_hold_menu_test.dart`; mock scenario
`menu`.

Owner hardware check of build 230 (2026-12-20): hold on the card opened
the menu, swipes moved focus, and Home dismissed the card (the owner
received `ui.event` `dismiss`). Holds arrive as ordered `hold_start` /
`hold_release` (codes 9/10). One earlier hold in the same session coincided
with a firmware `foreground_exit` / `system_exit` that the connection's
page-session recovery restored within about a second; it did not repeat.
Watch for it: if a hold can drop the glasses to the firmware menu, the
menu needs a guard there.

## 8. Open questions for the owner (answered, see Built)

1. Open on `hold_start` (immediate, recommended) or on `hold_release`?
2. Idle timeout 6 s, or should the menu never time out?
3. Which items are global? Proposal: Home, Mute all for 1 h, Quiet hours,
   one pinned project. Is Agent HUD status fine as a header strip rather
   than a row?
4. Does Mute mean 1 h or until undone, and per agent or per project?
5. Is hold doing nothing during a pending decision acceptable, or should it
   show a one-line "answer first" note? (Recommended: nothing.)
6. May agents contribute up to 3 items at first release, or ship shell-only
   items and defer agent items to a later revision?
7. May any focus surface be pinned as a widget, or only surfaces the agent
   marks `pinnable` (a pinned surface can go stale)?
8. Approve a hardware probe of hold latency and ring holds before code (D7
   gate).
