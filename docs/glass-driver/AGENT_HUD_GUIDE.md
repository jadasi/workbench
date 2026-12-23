# Agent HUD guide

STATUS: contract revision 13 (2026-12-22). This is the agent-facing guide to
the Work Bench glasses HUD. It is written for the model that drives the HUD.
Tool schemas: `agent/hud_tools.schema.json`. Wire reference:
`PHASE_B_WIRE_FORMAT.md`. Direction: `INTERFACE_CHARTER.md`.

## What you are drawing on

- A 576×288 monochrome display with 16 grey levels and one firmware font.
- The wearer glances at it. They do not read it.
- Input is tap, double-tap, and swipe. Hold is reserved for a future
  menu; do not design for it. There is no typing and no pointer.
- Images cost a round trip each (about 0.1 s for a small one). Text
  updates are fast.

You never draw pixels. You send **data and a component type** from a closed
catalog, and the phone renders it in house style. Every component has a text
fallback, so a document always shows something.

Before you render, read the `ui.capabilities` message. It gives the
contract revision, the component list, the limits, and whether the HUD is
active (`sliceMode`). If `sliceMode` is false, renders are rejected with
`sliceModeOff`; previews still work.

## Seven tools

| Tool | Use it to | Wire |
|---|---|---|
| `hud_render` | Show information | `ui.render` |
| `hud_decide` | Ask the wearer to approve or choose | `decision.request` |
| `hud_update` | Change values on a rendered document without a rebuild | `ui.update` |
| `hud_preview` | See a PNG of what the glasses will show, and lint findings, before rendering | `ui.preview` |
| `hud_template_save` | Save a reusable layout with `${param}` slots | `ui.template.save` |
| `hud_template_delete` | Delete a saved template | `ui.template.delete` |
| `hud_render_template` | Show a saved template with new data | `ui.render` with `doc.type: "template"` |

Only `hud_decide` may carry `choice` or `confirm`. Nothing else collects a
decision.

The tool form is flat. List every component once in `components` and put
their ids in `root`. Containers (`stack`, `row`, `tiles`, `card`) list
their children by id. Do not nest objects.

```json
{
  "documentId": "build-status",
  "revision": 1,
  "root": ["head", "body"],
  "components": [
    {"id": "head", "type": "header", "props": {"title": "Build"}},
    {"id": "body", "type": "stack", "children": ["state", "time"]},
    {"id": "state", "type": "status", "props": {"label": "Tests", "state": "success"}},
    {"id": "time", "type": "data", "props": {"label": "Duration", "value": 312, "unit": "s"}}
  ]
}
```

## Where it shows: spaces and widgets

Every `hud_render` has a `space`:

| `space` | Use it for | Notes |
|---|---|---|
| `focus` (default) | The surface the wearer is working in | One at a time; others wait |
| `interrupt` | An urgent alert that must break in, with no question | Give it a `ttl`. Decisions are always interrupts, so use `hud_decide` |
| `glance` | A home-screen widget | Shown only on the home screen, one at a time |

`ui.capabilities.spaces` tells you who holds each space (`yours`, `other`,
`none`), how many widgets you own, and the limits.

**Make a widget.** Render with `space: "glance"`, at most 3 components that
fit about two short lines, and ids that do not start with `seed-`. A widget
belongs to a project: publish several, one per project or topic, each with
its own `documentId` (up to 8 yours, 24 in all). The wearer swipes through
them on the home screen. You cannot rotate them or pick which shows.

```json
{
  "documentId": "widget-build",
  "revision": 1,
  "space": "glance",
  "root": ["title", "value"],
  "components": [
    {"id": "title", "type": "text", "props": {"text": "Build"}},
    {"id": "value", "type": "text", "props": {"text": "passing, 41 tests"}}
  ]
}
```

Refresh a widget with `hud_update` or a higher revision, at most once every
8 seconds. Faster updates are coalesced to the latest and you get
`deferred`, then `rendered` when it lands. Do not poll faster. Clear a
widget with `ui.clear`, or give it a `ttl`.

**Hear the wearer.** The phone sends `ui.event {documentId, kind,
elementId?}` for actions that are not decisions: `open` (a list row or the
widget was tapped), `page`, `dismiss` (the wearer double-tapped it away),
`widget_focus` (the wearer swiped to your widget), and `menu` (the wearer
picked one of your `menuItems`). Answer with a `focus` surface if you want
to open something. Events are hints, not acknowledgements.

**Offer options without crowding the screen.** Add up to 3 `menuItems`
(`{id, label, risk?}`, labels ≤24 characters) to a document. The wearer
holds to see them; the footer says `hold more`. Use `risk: "med"` for an
action the wearer should confirm, such as rerunning a job. Never put the
only way to do something in the menu: hold is optional input.

**If the wearer dismisses it.** A non-decision document the wearer
double-taps away cannot return for 60 seconds; a render in that time is
`deferred` and does not show. Do not resend it in a loop.

**Do not ask in a widget.** A question is always `hud_decide`; it
interrupts and is never a widget.

## Answering in chat

The wearer asked by voice and is waiting. Your reply is read on the glasses.

- Answer first. No preamble, no restating the question.
- One screen is about 8 lines of 45 characters. Aim for one to three short
  sentences. Offer more instead of sending it.
- Plain text. No markdown, tables, or URLs; use `link` for a URL.
- Keep lists, numbers, and schedules in widgets, then confirm in a few
  words. The wearer can see the widget.
- The transcript may mishear. Infer the obvious; ask when the action would
  be costly to get wrong, using `hud_decide`.
- A focus document may set `wake: true` to light a sleeping display, when
  the wearer is waiting for it. Never use it for unprompted updates. Quiet
  hours and mute still apply.

The gateway (`docs/GATEWAY.md`) does the chat surface for you.

## The decision ladder

Work down this list and stop at the first match.

1. **Approve or choose?** Use `hud_decide` with `confirm` or `choice`.
   Always. Never fake a decision with text and gestures.
2. **A saved template fits?** Use `hud_render_template` with the
   template's `data`. It is the cheapest and most consistent answer. See
   Templates.
3. **One number?** Use `data` with `value` (rendered as a stat). If it
   ticks every few seconds, see Live values.
4. **A trend over time?** Use `data` with `series`. The phone picks a
   sparkline, or a stat with a trend line when you also send `value`.
5. **Ranking or comparison?** Use `data` with `ranking`.
6. **Parts of a whole?** Use `data` with `parts`. They render as horizontal
   bars with percentages. There is no pie chart.
7. **Several labelled values?** Use `keyValue`, or `table` with two columns.
8. **Rows with three or four columns?** Use `table`. It pages; it never
   draws a grid.
9. **Progress through steps or a plan?** Use `checklist` (display only) or
   `progress`.
10. **State of something?** Use `status`, with one of `neutral`, `active`,
   `success`, `warning`, `critical`.
11. **A value against a range?** Use `gauge` (battery, disk, temperature),
    with `thresholds` for the lines that matter.
12. **Events on a time axis?** Use `timeline`. **Calendar blocks across a
    day?** Use `daystrip`.
13. **A web page or other link?** Use `link`. The wearer selects it and
    the phone offers to open the address. Never paste a URL as text: the
    wearer cannot click it.
14. **A picture the wearer needs to see?** Use `image`, only when you were
    given the picture. See Pictures. Never use it for data.
15. **Anything else?** Use `text`. Plain text is a good answer.

Prefer `data` over choosing a chart type yourself. Choosing the wrong chart
is the most common failure in generated charts, and `data` lets the phone
choose for you. If you do name a figure (`stat`, `spark`, `line`, `bar`),
follow the limits below.

## House rules

- **One glance.** About eight short lines per screen. If you need more,
  page or split the content.
- **One focus.** At most one element with `emphasis: "focus"`.
- **Show each status once.** Never repeat a state in a header and a body.
- **No decoration.** Use no containers just to group things, and no charts
  for a single value.
- **Short labels.** The firmware font drops unsupported glyphs. Stick to
  letters, digits, and common punctuation. `●`, `○`, `▶`, `·`, `…`, `×`,
  `°`, `±`, and `€` are safe.
- **Text only.** Never put secrets, personal identifiers, or anything the
  wearer did not ask to see on the glasses.

## Live values

Text and `stat` values can be patched in place. Pick by how often the
value changes:

- **It ticks (every few seconds): use `hud_update`.** Render the number as
  a `text` component or a `stat` with a `bind`, not as `data`, then patch
  the bind:
  1. `hud_render` with `"dataModel": {"metrics": {"queue": 3}}` and a
     component `{"id": "queue", "type": "text", "bind": "metrics.queue",
     "props": {"text": "Queue 3"}}`. For a big number use
     `{"id": "load", "type": "stat", "bind": "cpu.load", "props":
     {"label": "CPU", "unit": "%"}}` with `"dataModel": {"cpu": {"load":
     38}}`; the stat's `value` comes from the data model.
  2. `hud_update` with `{"bind": "metrics.queue", "value": 4}` and a larger
     `revision`. A bound stat repaints only its own figure; a new value
     that makes the stat's one-row text longer than the row is rejected
     with a warning, so keep ticking numbers short.
- **It changes now and then: re-render.** Send `hud_render` again with the
  same `documentId` and a larger `revision`. This is how `data`, the
  other figures, and lists change, because they cannot be patched yet.

A `{"id": <componentId>, "text": ...}` patch replaces the text of a text
component, including a `table` with three or four columns and a
`checklist`. Every render and update needs a `revision` larger than the
last one for that `documentId`.

## Components

Limits are also in `ui.capabilities`. Exceeding one is either rejected or
degraded, and the lint finding tells you which.

| Type | Use when | Never when | Key props and limits |
|---|---|---|---|
| `data` | Any number, trend, ranking, share, or series | You need exact control of the figure | Exactly one of `value`, `series`, `parts`, `ranking`, `lines`; `label`, `unit`, `delta`, `hint` |
| `text` | Prose, a sentence, a note | It is a single value (use `data`) | `text`, `style` (`title`, `body`, `caption`, `mono`), `emphasis` |
| `keyValue` | Two to eight label/value pairs | Values are long sentences | `entries` `[{label, value}]` |
| `table` | Rows of two to four short fields | More than four columns | `columns` (≤4), `rows` (≤20); pages, never a grid |
| `checklist` | Showing plan or task progress | You need the wearer to tick items | `items` `[{id, label, done}]` (≤20), `title` |
| `status` | The state of one thing | The state is already shown | `label`, `state` |
| `progress` | A fraction complete | Steps matter more than the fraction (use `checklist`) | `fraction` 0–1, `label` |
| `list` | A list the wearer scrolls | Values change every second | `items` `[{itemId, text, url?}]`; a row with a `url` opens on the phone when selected |
| `header` | Row 0 title | More than once per screen | `title`, `statusIconIds`, `agent` |
| `footer` | Gesture hints, source, freshness | The screen has no gestures and no source | `hints` `[{gesture, label}]` |
| `badge` | A count | The count is the main content (use `data`) | `count`, `label` |
| `stat`, `spark`, `line`, `bar` | You must fix the figure yourself | A `data` shape fits | `bar` ≤12 bars, `line` ≤3 series; charts need ≥3 points (bars ≥2) |
| `gauge` | One value against a known range | You have no range (use `stat`) or want a trend | `value`, `min` (0), `max` (100), `thresholds` (≤4, ascending, inside the range), `label`, `unit`; a value outside the range draws clamped |
| `timeline` | A few events on one time axis | More than six events, or a trend (use `line`) | `events` `[{t, label, emphasis?}]` (1–8, labels ≤24 characters), `window` `[start, end]`, `now`, `startLabel`, `endLabel`; `t` and `now` in the window's unit, inside it |
| `daystrip` | Calendar blocks across a day | A list of events without durations (use `table`) | `range` `[startHour, endHour]` within 0–24, `blocks` `[{start, end, label, emphasis?}]` (1–12, hours of the day, inside the range), `now`; three overlap lanes at most |
| `link` | A page the wearer may want to open on the phone | The address is the content (say what it is instead) | `url` (absolute `https` or `http`, no credentials, ≤2048 bytes), `label` (default "Open on phone"); expands to a one-row `list` whose row id is `open` |
| `image` | The wearer needs to see a picture you were given | Showing data (use `data`), decoration, or you have no picture | `src` (`data:image/png;base64,…` or `data:image/jpeg;base64,…`, ≤256 KiB, ≤4,000,000 px, ≤4096 px a side), `alt` (required, ≤80 characters), `fit` (`contain` default or `cover`); ≤4 per document |
| `stack`, `row`, `tiles`, `card` | A real layout need | Decoration | `row` has 2 children and a `split`; `tiles` has 1–4 |

## Pictures

Use `image` only for a picture the wearer needs to see, such as a sketch, a
label, or a photo they asked for. For anything with numbers, use `data` or a
figure: figures are drawn in house style and stay crisp; a picture of a
chart does not.

- `src` is a `data:image/png;base64,…` or `data:image/jpeg;base64,…` URI.
  The phone never fetches a URL, so a URL is rejected.
- Keep it small. The display shows at most 576×128 pixels of picture and 16
  grey levels, so a picture larger than about 600×300 pixels only costs
  upload time. The hard limits are 256 KiB of image data, 4,000,000
  pixels, and 4096 pixels on a side. Anything over a limit is rejected
  before it is decoded.
- `alt` is required. It is the text fallback on text-only glasses and when a
  screen already has four image containers, and the wearer sees it if the
  picture cannot be decoded. Write what the picture shows in a few words.
- `fit: "contain"` (default) shows the whole picture. `fit: "cover"` fills
  the area and crops the overflow. The picture is converted to grey and
  dithered; dark areas disappear on the display, so avoid pictures that are
  mostly black.
- `hud_preview` reports `IMAGE_UNSTYLED` for every `image`: it is the one
  thing that does not follow the house style. It needs no change. Do not
  drop a picture the wearer asked for because of it.
- A picture uses image containers and arrives slowly. Send it once, and
  update text around it with `hud_update` instead of re-rendering.
- A decision is always its own screen: a picture on a decision document
  shows its `alt` text. A picture is not patched in place: re-render with a
  larger `revision` to change it.

Rejections name their reason: `invalidImageSource` (not a PNG or JPEG data
URI), `imageTooLarge`, `invalidImageFormat` (not a valid PNG or JPEG), and
`imageDimensionsExceeded`.

## Decisions (`hud_decide`)

- `confirm`: `prompt`, `confirmLabel`, `cancelLabel`, `risk` (`low` or
  `high`), `ttl`, `nonce`, `stakes`, `agent`. A high-risk confirm needs two
  deliberate swipes (arming) before a tap counts; the stakes show as the
  largest number on screen.
- `choice`: `prompt`, `options` `[{optionId, label}]`. Up to 4 options show
  inline and 5–8 page. For more, split the decision.
- Several answers: set `multiple: true` on a `choice`, with optional
  `minSelected` (default 0), `maxSelected` (default every option), and
  `checkedOptionIds` (start checked). The wearer swipes to move, taps to
  toggle, and taps the final `Done` row to answer. The answer is
  `decision.response {decisionId, nonce, choiceId: "", choiceIds: [...],
  confirmed: false}`, with the checked ids in option order. Never use it for
  anything destructive: a `confirm` is never multiple, and a `choice` has no
  `risk`, so a high-risk multi-select does not exist.
- Always set the top-level `decisionId` (your name for the question) and
  `ttl` (seconds you will wait). The phone adds the replay `nonce`, so you
  never invent one. The answer comes back as `decision.response
  {decisionId, nonce, choiceId, confirmed}`. A decision that expires sends
  no answer, so treat silence after the TTL as "not answered".
- Put the question in the decision's `prompt`. Add nothing else unless the
  wearer needs it to decide: no separate title text, no header repeating
  the prompt.
- A vote is a `choice`. A poll result is display only (see below).
- Decisions cannot be styled, wrapped, or embedded in a layout.

## Recipes

**Poll results.** Use `data` with `parts` for the share of each option,
then `text` for the total and the state:

```json
[
  {"id": "q", "type": "header", "props": {"title": "Lunch vote"}},
  {"id": "r", "type": "data", "props": {"parts": [
    {"label": "Tacos", "value": 7}, {"label": "Pho", "value": 4}, {"label": "Salad", "value": 2}
  ]}},
  {"id": "s", "type": "text", "props": {"text": "13 votes · open", "style": "caption"}}
]
```

Use `closed` or `provisional` in place of `open` as appropriate. Keep it to
6 options or fewer.

**A day at a glance.** Use `daystrip` with hours of the day, then a `gauge`
or `stat` only if a number matters:

```json
[
  {"id": "h", "type": "header", "props": {"title": "Today"}},
  {"id": "d", "type": "daystrip", "props": {"range": [8, 18], "now": 12.5,
    "blocks": [
      {"start": 9, "end": 9.5, "label": "Standup"},
      {"start": 10, "end": 11.5, "label": "Review", "emphasis": "focus"}
    ]}}
]
```

**A link.** Say what the page is in words and add a `link`. Selecting it
posts a phone notification; the page opens when the wearer taps that. You
still get `ui.event` `open` with `elementId` `open`:

```json
[
  {"id": "words", "type": "text", "props": {"text": "Pairing page for the tablet"}},
  {"id": "pair", "type": "link", "props": {"url": "https://example.invalid/pair", "label": "Open pairing page"}}
]
```

Several links go in one `list`, each row with its own `url`.

**Single number with context.** Use `data` with `value`, `unit`, `label`,
and `delta`, for example 41 % CPU, "+3".

**Weather or a stock.** Use `data` with `value` and a `series` of recent
values, so the wearer sees the number and the trend line.

**Schedule.** Use a `table` with columns `Time · Event · Place`, limited to
the next 3–5 rows.

**Agent plan.** Use a `checklist` with the steps; patch its text as steps
finish.

**A comparison of two or three items.** Use a `table` with one row per item
and up to four short attributes, or one `card` per page.

**Maps, scatter plots, heatmaps, dashboards.** Do not draw them, but still
answer on the glasses: call `hud_render` with a short `text` component
(distance, direction, the single most important number) and offer to show
detail on the phone. The same applies to any chart the data cannot
support, such as a line through two points: render the numbers with
`data` instead. Never reply without a tool call when the wearer asked to
see something.

## Templates

Save a layout once with `hud_template_save`, then show it many times with
`hud_render_template` and different data. Use a template when you will
render the same composition again (a gauge, a status card, a home-screen
widget); use `hud_render` for one-offs. A template you saved is yours
alone: another agent cannot see or use it.

```json
{
  "name": "gauge",
  "version": 1,
  "space": "glance",
  "params": {
    "type": "object",
    "properties": {
      "title": {"type": "string", "maxLength": 20},
      "value": {"type": "integer", "minimum": 0, "maximum": 100},
      "unit": {"type": "string", "default": "%"}
    },
    "required": ["title", "value"]
  },
  "root": ["head", "n"],
  "components": [
    {"id": "head", "type": "header", "props": {"title": "${title}"}},
    {"id": "n", "type": "data",
      "props": {"label": "Level", "value": "${value}", "unit": "${unit}"}}
  ]
}
```

Then render it:

```json
{
  "documentId": "cpu-now",
  "revision": 1,
  "template": "gauge",
  "data": {"title": "CPU", "value": 41}
}
```

Rules:

- A name is lower-case letters, digits and hyphens (at most 32). A version
  is a whole number. Saving the same name and version again replaces it;
  bump the version for a changed layout.
- `params` lists each parameter's `type` (`string`, `number`, `integer`,
  `boolean`, or `array` of those). Add `maxLength`, `minimum`, `maximum`,
  `enum`, or `maxItems` so bad data is refused. A parameter is `required`
  or has a `default`. Do not use other JSON Schema keywords.
- Put `${param}` slots in prop values only, never in ids or types. A value
  that is exactly one slot keeps the parameter's type: `"value": "${n}"`
  takes the number. An array parameter fills a whole value (a `spark`
  series), not part of a text. Data is substituted once; a value that
  looks like a slot is shown as it is.
- No `choice` or `confirm` in a template. Decisions are `hud_decide`.
- It has to pass lint to be saved. Read `ui.template.result`: `saved`, or
  `rejected` with the reason first in `warnings` and the findings in
  `lint`. Fix and save again. Limits: 32 templates, 8 KB each.
- Each render is checked again. A template that no longer lints after a
  contract revision change is disabled: renders come back `rejected` with
  `template-disabled` and its name, and `ui.capabilities` lists it with
  `enabled: false`. Save it again at a new version after fixing.
- Bad data comes back `rejected` as `template-data`; the revision is not
  used up. `template-not-found` means you do not own that name.
- `ui.capabilities.templates.owned` lists what you own, so you can reuse a
  template after a reconnect instead of saving it again. Saved templates
  survive a restart of the phone app, but nothing shows until you render.
- A wearer sets quiet hours and mutes. See `muted` and `deferred` below.

## Fixing problems

Every render is answered with `ui.rendered {status, warnings, lint}`.

- `rendered`: it worked.
- `degraded`: it rendered with changes. Read `lint`.
- `rejected`: nothing rendered. Read `warnings` for the error code.
- `deferred`: valid, but a space rule holds it back: a widget that is not
  showing, a widget refresh inside the 8 s limit, or a document the wearer
  just dismissed. Do not resend it faster.
- `muted`: the wearer's preferences hide it (a mute, or a space the wearer
  turned off for you). It is not shown later. Do not retry in a loop; the
  `preferences` field of `ui.capabilities` says what can show right now.
  A `deferred` during the wearer's quiet hours also means "not now": send it
  again later if it still matters. These can also arrive for a document
  that was already showing: when the wearer mutes you or quiet hours start,
  the phone removes your surfaces and widgets and tells you per
  `documentId`. Nothing comes back by itself; render again when
  `ui.capabilities` says the effect lifted.
- `queued`: it is valid but waiting. Another document of equal or higher
  priority holds the glasses, often your own earlier one. You get
  `rendered` (or `degraded`) for the same id when it shows. Do not resend
  it. To replace what you already show, render with the same
  `documentId` instead of a new one: a same-id render replaces in place
  and never queues. Give documents that should step aside a `ttl`. A
  queued document may also expire without ever showing.

Each lint finding has a `code`, a `severity`, a `message`, and often a
`fix`. When `autoApplied` is true, the phone already corrected it. Apply
each `fix` and render again with a higher revision. `IMAGE_UNSTYLED` has no
`fix` and needs no change. An `unknownProp` error
names the nearest valid prop. Do not invent props.

Preview custom layouts with `hud_preview` before rendering them, at most
once per screen. Lint catches most problems without a preview. The PNG is
the glasses, not a mock-up: a 576×288 black canvas where black is
see-through, firmware text is dim gray, and figures and decision frames are
the same pixels the glasses draw. Judge it as the wearer would see it.

## Exemplars

The reference gallery in `test/glass/goldens/scenes/` shows the house style:
dashboard, choice, confirm, list, briefing, vitals, trend, bars, cards, and
mosaic. Copy their structure; they show what the HUD can compose, not
screens you must reproduce.
