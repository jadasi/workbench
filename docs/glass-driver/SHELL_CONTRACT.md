# Shell and seed contract

STATUS: v1 — owner-reviewed (2026-12-20). Phase C5 deliverable; the owner's
answers to the v0 open questions are in section 8. Phase D builds the shell
on it: D0 to D2 (seed, spaces, widgets, wire revision 8) are implemented;
the implementation choices are listed in `PHASE_D_PLAN.md` ("Decisions
made during D0 to D2").
Governing direction: `INTERFACE_CHARTER.md`.

The shell is not a designed app. It is the small fixed frame that
agent-made surfaces live in: what shows with no agent, how several agents
share one display, where their surfaces persist, and what they may change.
Everything here is a contract that agents program against. Screens come
from agents.

## 1. The no-agent seed

What the wearer sees when no agent is connected, every endpoint is down, or
slice mode has just turned on. The seed is the only screen the phone
composes by itself.

| Element | Content | Why it is fixed |
|---|---|---|
| Time | Local time, minutes (owner: shown, even though the glasses' native UI may show it too) | The minimum reason to glance |
| Link | Glasses, ring, and phone link state, with text labels | The wearer must trust what is connected |
| Capture | Whether the microphones are streaming, with a text label | Privacy: the wearer must always know |
| Agents | `n connected` and `n queued` decisions, no names unless one is connected | Shows whether anything can respond |
| Reach | One footer hint: how to reach the agent (the voice wake phrase) | Discoverability with no agent present |

Layout (v2): the clock and the link, capture, and agent lines keep the left
third. The current widget has the right two thirds, seven rows of about 28
characters, and may draw figures. The header and status icons of the first
seed are gone. "Off the record" replaces "Mics on" while sharing is paused.

The phone composes one other thing: a notice, a few seconds long, that quotes
a request addressed to an agent ("To Hermes") or confirms a local request.
It covers an agent's focus surface briefly, never a decision or an alert,
and any new agent surface replaces it.

Rules:

- The seed is the arbiter's fallback document (today: the B3 ambient status
  document, extended with these fields in D).
- It never shows transcript text, message text, or notifications.
- An agent may replace it only with a surface it owns (section 2); when that
  surface ends, the seed returns.
- With every endpoint down, any pending decision is shown as expired, not
  silently left on glass.

## 2. Shared display space

One display, many independent endpoints. Isolation rules from the voice
bridge apply: no global gate, queue, or ordered tail across endpoints.

### Spaces

| Space | Holds | Owner | Lifetime |
|---|---|---|---|
| `interrupt` | Decisions and urgent alerts (`p0`/`p1`) | The requesting endpoint | Until answered, dismissed, or TTL |
| `focus` | The surface the wearer is working in | One endpoint at a time | Until replaced, cleared, or idle timeout |
| `glance` | Home-screen widgets: small agent-generated items (a next event, a timer, a count), usually per project | Any endpoint may own several widgets; the home screen shows one at a time, beside the clock column, and the wearer swipes between them | Until cleared or TTL |
| `seed` | The section 1 seed | The phone | Always underneath |

### Arbitration

1. `interrupt` beats `focus`, and `focus` beats `glance`. The existing
   arbiter priorities `p0` to `p3` map onto this order.
2. Within a space, the newest request from the endpoint the wearer last
   interacted with wins. Others queue, each in its own endpoint's queue.
3. A wearer action always beats an agent request. A swipe-away dismisses
   for that endpoint, and the same `documentId` cannot reclaim `focus` for a
   cool-down period of 60 s (owner-confirmed) unless it is a decision.
4. An endpoint never sees, replaces, or clears another endpoint's surface.
   Ownership is the scoped id already enforced by `HudBridgeRouter`.
5. Disconnecting an endpoint keeps its surfaces until their TTL. Removing or
   editing its configuration clears them immediately. Both are already C0
   behavior.

### Display sleep and wake

The glasses have one display, so sleep is one state of the surface, owned
by the arbiter — never a per-screen timer (owner decision, 2026-12-22):

1. After idle (`idleTimeout`, default 15 s) with no wearer activity, the
   arbiter blanks the page through the driver. The current document, the
   queues, and every countdown stay alive; a document whose TTL expires
   during sleep expired because the wearer looked away.
2. While a decision is answerable, the longer `decisionIdleTimeout`
   (default 60 s) applies. Both windows are owner settings in Tools.
3. Any gesture is wearer attention and resets the idle window; a gesture
   during sleep wakes by redrawing the current surface unchanged — the same
   "redraw without changing state" semantic as the reconnect repaint.
4. Wake sources: any gesture (unconditional) and a spoken agent address —
   a finalized raw transcript that begins with the leading-hey evidence and
   contains a configured agent name as a complete phrase wakes the display,
   through the same match the router uses (`routeForTranscript` with the
   raw transcript as evidence). The wake runs on the queued raw transcript
   before correction is queued, so a slow, timed-out, or failed Gemma
   correction can never delay or swallow the wake. A bare "hey …" with no
   configured agent never wakes. A future revision is expected to open the addressed
   agent's chat surface on that wake instead of redrawing the current
   surface (not designed yet; owner note, 2026-12-22). Head lift through
   the IMU (`imuControl`, EvenHub command 19; gravity-normalized x/y/z on
   the sys-event path) is built but off by default (owner decision,
   2026-12-22): the firmware streams at ~1 Hz regardless of the requested
   pace, too slow for a reliable lift. The detector's polarity is
   unconfirmed; the Tools switch re-enables the source when it is worth
   revisiting. Wear-detection events remain a follow-up wake source to
   probe.
5. While asleep, state-advance renders (expiry, queue advance, receipts)
   and non-interrupt arrivals stay blank; an interrupt-space document is
   attention and reaches the glasses. The bridge never hears a `ui.rendered`
   receipt for a page the wearer cannot see.

### Wearer preferences beat agents

The wearer can set per endpoint: allowed spaces (for example, glance only),
quiet hours (interrupts only), and a mute. Preferences live on the phone,
are never sent to agents except as their effect (`ui.rendered` reports
`deferred` or `muted`), and survive restarts.

## 3. Agent-authored templates and surfaces

What an agent makes once and reuses.

- **Template**: a named, parameterized composition. Shape: `{name, version,
  params (a JSON Schema subset), body (flat components with
  ${param} slots)}`. It must pass lint to be saved. It is rendered with
  `{type: "template", name, data}`, the slot already reserved in the
  design system.
- **Ownership**: each template belongs to one endpoint and is addressed as
  `<endpoint>/<name>@<version>`. Another endpoint cannot read or use it
  unless the wearer promotes it (section 5).
- **Persistence**: app-private storage, following the correction-prompt
  pattern. A validated copy is mirrored to the selected shared folder as
  `workbench-hud-templates.json`. That copy has no secrets and no user
  content, only templates. On recovery, a shared template is validated again
  before use, and an invalid edit never replaces the last validated copy.
- **Validation before every use**: lint runs at save and again at render.
  A template that no longer lints after a contract revision change is
  disabled, and its owner gets a `ui.rendered` rejection naming the template.
- **No restore routing**: a saved template is inert until a live session
  renders it. Nothing renders on its own after a restart except the seed.
- **Limits**: proposed 32 templates per endpoint, 8 KB each.

## 4. What agents may change

### Open (agent-owned)

- Content and composition of `focus`, `interrupt` (decisions only through
  `decision.request`), and their own `glance` item.
- Their templates, and data bindings and live updates.
- Gesture intents within the fixed grammar: which footer hints a surface
  offers (`tap` for open, `swipe` for page, and so on), mapped to the
  document's own actions.
- Notification policy for their own messages: which become glance items,
  which interrupt (subject to wearer preferences).

### Fixed floor (phone-owned)

- The gesture grammar itself (design system §6 v3.4): tap selects, swipe
  moves focus, double-tap is back and dismiss (and back to the seed), and
  two consecutive swipes arm a high-risk decision. Double-tap is never
  agent-defined and never an update request.
- Hold opens one shell-owned menu: the surface's agent `menuItems`, then the
  phone's own controls, then Home. Agents contribute items and never claim
  the gesture or the phone's entries. No surface may depend on hold.
- Decision rendering, nonce, TTL, and acknowledgement.
- The seed's content, and connection and capture status.
- Tokens, glyph allowlist, lint, budgets, and image pacing.
- Space ordering and wearer preferences.

### Discovery

Everything open is discoverable through `ui.capabilities`: contract
revision, components, limits, spaces and their current owner (yours or
"other"), the wearer's preference effect for this endpoint, and the
templates this endpoint owns. Phase D extends the C0 message additively.

## 5. Catalog growth

The catalog grows from use, not guesswork.

1. Telemetry, local only: counts of component types, templates, lint codes,
   and `CHART_UNWARRANTED`/degradation events per contract revision. It
   records no content, documents, or ids beyond template names.
2. A template used often across sessions is a promotion candidate. The phone
   lists candidates in a Tools-page section. The wearer can export a
   candidate (body and params, no data) for owner review.
3. The owner promotes a reviewed template into the curated catalog: a new
   built-in template, or a new component if it needs renderer support. Each
   promotion bumps the contract revision.
4. Lint gates promotion, and goldens cover every promoted template.

### How the phone implements this (Phase D5, contract revision 9)

- **Telemetry** (`lib/src/glass/hud_telemetry.dart`): app-private counters
  per contract revision, at most four revisions kept. Component types and
  lint codes come from the closed catalogs; the only free-form key is a
  template name, capped at 64 distinct names per revision (more count as
  overflow). Events are `degraded`, `rejected`, and `templateDisabled`.
  `CHART_UNWARRANTED` is counted from the document-level lint at render.
  Counters saturate and are written at most every 10 s.
- **Candidates**: a template rendered in at least three distinct sessions.
  A session is one live HUD session of an endpoint (a fresh, not resumed,
  `connection.ready`, or a new arbiter, starts a new one); the session
  identity is never stored, only the per-template count. Counters are
  per revision, so a contract revision bump restarts the count.
  Telemetry is keyed by template name only, never by endpoint, so when two
  endpoints own the same name they count together and the export picks the
  highest version.
- **Tools page**: the "Template candidates" section lists each candidate
  that the phone still holds, with its session and render counts and an
  **Export candidate** button. Export needs a selected shared folder.
- **Export** writes `workbench-template-candidate-<name>.json`
  (`{version, kind, contractRevision, name, templateVersion, params,
  body}`): body and params only, never data, never an endpoint id.
- **Promotion stays an owner and code action.** The phone never promotes
  anything. To promote: review the exported file; add the composition as a
  built-in (a curated template in code, or a new component if it needs
  renderer support); add a golden for it and run lint over it; bump
  `hudContractRevision`; update the wire reference, agent guide, tool schema
  (regenerate it) and eval cases in the same change.

## 6. Legacy retirement

STATUS: removed on the glasses (Phase D6, 2026-12-20, owner request). The
Agent HUD is the only glasses interface; with it off the glasses show nothing
from Work Bench. There is no slice-mode-off fallback.

| Legacy behavior | Decision | Outcome |
|---|---|---|
| Hub soft-kiosk pulse page | Retire | Removed. The seed (section 1) shows capture state as text; a voice-level indicator, if wanted, becomes a `glance` item |
| R1 gesture display beside the pulse | Retire | Removed. Diagnostics stay in the phone log |
| Agent-history selector and detail | Re-express | Removed. The history stays on the phone (Messages tab). An agent-composed `focus` surface over the history index, offered as a built-in template, is a follow-up; selection would use `list`/`choice` |
| Memo paging | Retire | Removed. Compiler paging covers long text |
| Queued-transcript tap actions | Re-express | Removed. Real decisions use `decision.request`; the rest retired, including the tap that prioritized a queued correction |
| Double-tap "agent update" | Retire | Removed. Double-tap stays back (owner, 2026-12-20). An agent that wants a refresh action offers it as a tap target in its own surface |
| Legacy direct `G2Connection` writers | Retire | Removed. Every write goes through the driver and arbiter (`G2HudPageSink`); the calibration probes keep their own explicit methods |

Not part of the retirement (still present, phone side): `home_page.dart` and
`home_history_panel.dart`. Their reduction is a later slice.

The Kokoro audio validation and the C1 comparisons never asserted glasses
display text. Their baseline is the shell: Agent HUD on shows the seed, off is
a blank page; the operator records which of the two was active (the runner does
not read it).

## 7. New wire surface Phase D needs

All additive, behind a contract revision bump:

- `ui.event {documentId, kind, elementId?}` (outbound): wearer actions that
  are not decisions, such as open, page, and dismiss. They go to the owning
  endpoint only.
- `ui.rendered.status` gains `deferred` and `muted`.
- `{type: "template", ...}` render form, plus `ui.template.save` and
  `ui.template.delete` with `ui.template.result`.
- `ui.capabilities` gains spaces, preference effects, and owned templates.

## 8. Owner decisions (2026-12-20)

1. Glance is one line, not three fixed slots, so each item gets the full
   width (superseded in part by 7: the wearer swipes between widgets on the
   home screen; there is no automatic rotation).
2. The focus cool-down after a wearer dismisses is 60 s.
3. Templates are shareable between endpoints only after explicit promotion.
4. The seed shows the time.
5. Double-tap stays a fixed-floor back and dismiss; the double-tap update
   request is retired.
6. Hold is reserved for a shell-owned global menu whose use is not yet
   settled (design system §6 v3.4).
7. (2026-12-20, second pass) Glance lives on the home screen (the seed)
   only. Its items are widgets, and widgets belong to projects more than to
   agents: one agent may own several. The wearer swipes through the
   widgets; nothing auto-rotates between them. A widget may refresh its own
   content at most every 8 s (the widget refresh token).
8. Agent HUD becomes the default and persists across restarts once the
   shell's spaces land (D1), and the legacy interface is removed (D6, done).
9. The hold menu is designed as one gesture covering both a contextual
   menu and a global quick menu, together (D7).
10. (2026-12-22) The display sleeps after 15 s idle by default and wakes
    on a tap, a swipe, or a spoken agent address ("hey <agent-name>" for
    a configured agent). Head-lift wake is built but off (firmware IMU
    pace too slow). All timeout values are adjustable in Tools. Sleep
    blanks the page without touching document state; wake redraws the
    current surface unchanged. An agent-chat surface on the spoken wake is
    a future, undesigned revision.

11. (2026-12-22) The hold menu also carries the phone's own controls, after
    the surface's agent items and before Home. The first is Pause mics /
    Resume mics. Agents cannot add, remove, or trigger these entries, so
    hold now opens a menu on the idle home screen too.