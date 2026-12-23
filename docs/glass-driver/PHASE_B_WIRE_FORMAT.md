# Phase B HUD wire format

Reference for the agent-driven HUD wire layer. Source of truth: the pinned
codec in `lib/src/glass/hud_wire.dart` and the schema section of
`docs/glass-driver/G2_HUD_DESIGN_SYSTEM.md` §3. If this document and the
codec disagree, the codec wins — fix this document.

Status: the HUD session is attached to the live voice bridge (Phase C0), one
session per endpoint. See `lib/src/glass/hud_bridge_router.dart` and
`lib/src/websocket/voice_websocket_hud_bridge.dart`.

All examples use synthetic values only. Nothing on this wire may carry a
person's name, account, location, transcript text beyond the routed
transcript contract, secrets, or device identifiers (repo privacy gate).

## Transport

HUD envelopes ride the existing voice WebSocket bridge (`docs/VOICE_WEBSOCKET.md`).

- Additive: inbound envelope types the HUD layer does not know keep the
  bridge's existing swallow behavior; they are never errors.
- Per endpoint: each configured agent endpoint owns its own socket, FIFO,
  and state. There is no global HUD queue, ready gate, or cross-endpoint
  ordering (repo voice-bridge contract).
- Outbound feedback (`ui.rendered`, `ui.preview.result`, `ui.template.result`,
  `ui.capabilities`) is best-effort: sent when the endpoint is ready,
  otherwise dropped. `decision.response` uses its own small bounded queue
  per endpoint, separate from the agent-message FIFO, with the same
  acknowledgement discipline; a missing or negative acknowledgement never
  claims delivery.
- Routing is by the complete configured agent name only; no broadcast, no
  failover.

## Inbound envelopes

### `ui.render`

Full tree plus initial data. Replaces any document with the same
`documentId`.

```json
{
  "type": "ui.render",
  "documentId": "status-card",
  "revision": 1,
  "doc": {
    "documentId": "status-card",
    "revision": 1,
    "title": "Status",
    "priority": "p2",
    "ttl": 60,
    "nonce": "render-1",
    "blocks": [
      {"id": "head", "type": "header", "props": {"title": "Status"}},
      {"id": "stat", "type": "stat", "props": {"value": "41", "unit": "%", "label": "CPU"}},
      {"id": "note", "type": "text", "props": {"text": "all systems nominal"}}
    ]
  }
}
```

The envelope `documentId`/`revision` must match the document's own
(`documentIdMismatch` / `revisionMismatch` otherwise).

### `ui.update`

In-place data patches over the current document; never rebuilds the page.
Text and data-model patches map to the driver's `updateText`; a patch whose
geometry does not fit is a warning, not a page rebuild.

```json
{
  "type": "ui.update",
  "documentId": "status-card",
  "revision": 2,
  "patches": [
    {"id": "stat", "text": "CPU 63%"},
    {"bind": "metrics.queueDepth", "value": 4}
  ]
}
```

Patch forms (an entry that is neither form is a machine-readable
rejection, never a silent no-op):

- `{"id": <componentId>, "text": <string>}` — replaces the text of a text
  component. Patching a non-text component yields an
  `unsupportedPatchTarget` warning and the patch is skipped.
- `{"bind": <path>, "value": <string|number|boolean|null>}` — patches the
  data model at a dot-separated path (optional `$.` prefix); every text
  component bound to the path re-resolves to its formatted new value
  (null formats as empty text). A `stat` bound to the path (contract
  revision 10) takes the formatted value as its `value`: on a raster page
  only that figure's image repaints and the page keeps its shape; on a text
  page the stat's one-row text fallback updates in place. A new value whose
  text fallback no longer fits its row is a `driverUpdateRejected` warning,
  and the next full render shows it.

Good patches apply even when other patches warn.

### `ui.clear`

```json
{"type": "ui.clear", "documentId": "status-card"}
```

Releases the surface when the id is the current document; a non-current id
is a no-op warning. A cleared document starts a fresh revision sequence, so
a later render of the same id at revision 1 is accepted again.

### `ui.preview`

```json
{"type": "ui.preview", "doc": {"documentId": "preview-doc", "blocks": [...]}}
```

The phone compiles the document with the G2 profile and answers with
`ui.preview.result`, an image of what the G2 glasses would show: the
decision frame for a stand-alone decision, text and image containers for a
page with figures or pictures, and the full-page firmware text otherwise.
It is drawn by the same planners the driver uses (design system §3), so the
preview matches the glasses, including firmware text at its measured
brightness. It never touches the glasses. No envelope id or revision: a
preview is not a surface.

### `decision.request`

A decision document in the same versioned envelope as `ui.render` — one
schema, no second wire form (design system §6). The `choice`/`confirm`
blocks carry `decisionId`, optional `ttl` (folded into the layout deadline;
timeout cancels the decision with no response), optional `nonce`, and
`agent` vocabulary hints.

```json
{
  "type": "decision.request",
  "documentId": "decision-doc",
  "revision": 1,
  "doc": {
    "documentId": "decision-doc",
    "revision": 1,
    "ttl": 30,
    "blocks": [
      {
        "id": "ask",
        "type": "choice",
        "props": {
          "prompt": "Proceed?",
          "options": [
            {"optionId": "go", "label": "Go"},
            {"optionId": "halt", "label": "Halt"}
          ],
          "decisionId": "decision-1",
          "nonce": "nonce-1"
        }
      }
    ]
  }
}
```

## Document schema

`doc` fields (pinned; unknown keys are `unknownProp` rejections):

| Field | Type | Notes |
|---|---|---|
| `documentId` | string | Stable logical identity; required |
| `blocks` | component[] | Required, non-empty after validation |
| `priority` | `p0`\|`p1`\|`p2`\|`p3` | Default `p2` |
| `ttl` | int ≥ 0 | Seconds; expiry dismisses to fallback |
| `nonce` | string | Replay guard with `documentId` |
| `title` | string | Anchored as the footer row |
| `revision` | int ≥ 0 | Must equal envelope `revision` |
| `dataModel` | object | Bound values resolve against it |
| `space` | `interrupt`\|`focus`\|`glance` | Contract revision 8. Where the document lives; see "Spaces" below. Default `focus`, or `interrupt` for a `p0`/`p1` priority. Decisions are always `interrupt`. `glance` with a decision is `invalidDocument` |

## Components

Every component is `{id, type, props, bind?}`. `props` keys are pinned per
type; unknown props are rejections. `bind` (a dot-separated data-model path)
is supported on `text` components and on `stat` values (contract revision
10); binding any other type is `invalidBind`. A bound `stat` may omit its
static `value`: the data model supplies it, and a stat with neither is
`invalidDocument`.

| Type | Pinned props |
|---|---|
| `text` | `text`, `style`, `emphasis` |
| `keyValue` | `entries` (`{label, value}` objects) |
| `status` | `label`, `state` |
| `progress` | `fraction`, `label` |
| `list` | `items` (`{itemId, text, url}`), `selectedItemId` |
| `choice` | `prompt`, `options` (`{optionId, label}`), `selectedOptionId`, `decisionId`, `ttl`, `nonce`, `agent`, `multiple`, `minSelected`, `maxSelected`, `checkedOptionIds` |
| `confirm` | `prompt`, `confirmLabel`, `cancelLabel`, `selectedOptionId`, `decisionId`, `risk`, `ttl`, `nonce`, `stakes`, `agent` |
| `icon` | `iconId` |
| `divider` | — |
| `header` | `title`, `statusIconIds`, `agent` |
| `badge` | `count`, `label` |
| `footer` | `hints` (`{gesture, label}`), `source`, `freshness` |
| `stat` | `value`, `unit`, `label`, `delta`, `trend` |
| `spark` | `series`, `label`, `range` |
| `line` | `series`, `xLabel`, `yLabel` |
| `bar` | `bars`, `orientation` |
| `gauge` | `value`, `min`, `max`, `thresholds`, `label`, `unit` |
| `timeline` | `events` (`{t, label, emphasis}`), `window`, `now`, `startLabel`, `endLabel` |
| `daystrip` | `range`, `blocks` (`{start, end, label, emphasis}`), `now` |
| `image` | `src`, `alt`, `fit` |
| `stack` | `children` |
| `row` | `split`, `children` |
| `tiles` | `children` |
| `card` | `children`, `title` |
| `table` | `columns`, `rows` |
| `checklist` | `items` (`{id, label, done}`), `title` |
| `data` | `label`, `value`, `unit`, `delta`, `series`, `parts`, `ranking`, `lines`, `hint` |
| `link` | `url`, `label` |

Enums: `status.state` is `neutral|active|success|warning|critical`;
`text.style` is `title|body|caption|mono`; `confirm.risk` is `low|high`
(high risk requires hold-to-focus before a tap can answer).

### `gauge`, `timeline`, `daystrip` (contract revision 10)

Three Tier 2 figures on the C2 raster path. Each keeps a text fallback for
text-only drivers and for a page whose four image containers are spent. All
numbers are plain JSON numbers; the phone never formats times or time zones,
so any readable label is the agent's own string. Labels are at most 24
characters with no control characters.

| Component | Props | Rules |
|---|---|---|
| `gauge` | `value` (required), `min` (default 0), `max` (default 100), `thresholds` (ascending, strictly inside `(min, max)`, at most 4), `label`, `unit` | `min < max`; `value` outside the range is drawn clamped. A reading at or past the last threshold also shows a warning mark. Text fallback `label: value unit (min-max)` |
| `timeline` | `events` (1 to 8 of `{t, label, emphasis?}`), `window` (`[start, end]`, `start < end`), `now`, `startLabel`, `endLabel` | `t` and `now` are in the window's unit, inside the window. `emphasis` is `primary` (default), `secondary`, or `focus`. Fallback: labels in time order, `(n)` |
| `daystrip` | `range` (`[startHour, endHour]`, `0 <= start < end <= 24`), `blocks` (1 to 12 of `{start, end, label, emphasis?}`), `now` | Hours of the day, fractions allowed (9.5 is 09:30); every block lies inside the range. Overlapping blocks stack in up to 3 lanes. Fallback `H:MM Label, ...` |

Limits appear in `ui.capabilities.limits` as `maxGaugeThresholds`,
`maxTimelineEvents`, `maxDaystripBlocks`, and `maxFigureLabelCharacters`.
Violations are `invalidDocument` (or `malformed` for a wrong type,
`unknownProp` for an extra prop). Lint `FIGURE_DENSITY` (warning) fires for
a timeline with more than 6 events and a daystrip that needs more than 3
lanes. None of the three binds (`invalidBind`) and `ui.update` cannot patch
them: re-render with a larger revision. Revision 10 also had a `qr` figure;
revision 11 removed it (an unknown type is now `unknownBlockType`).

### Links (contract revision 11)

A `list` item may carry `url`: an absolute `https` or `http` address with a
host and no credentials, at most 2048 UTF-8 bytes (`maxLinkUrlBytes`). Any
other scheme (`javascript:`, `file:`, `intent:`, `tel:`), a relative path,
or embedded credentials is `invalidDocument`. When the wearer selects such
a row, the phone posts an "Open on phone" notification titled with the row
text; the address opens in the phone browser only when the wearer taps it.
The glasses never show or fetch the address, and the phone never logs it.
The owner still receives `ui.event` `open` with the row's `elementId`.

`link {url, label?}` is shorthand for a one-row `list` with row id `open`
and text `label` (default "Open on phone").

### Multi-select `choice` (contract revision 10)

`choice` with `multiple: true` asks for any number of answers. Extra props:

| Prop | Rule |
|---|---|
| `multiple` | `true` for the multi-select form. Needs a `decisionId`; send it with `hud_decide`. A `confirm` has no `multiple`, and a `choice` has no `risk`: a high-risk multi-select cannot be expressed |
| `minSelected` | Fewest options that must be checked before `Done` answers (default 0, at most the option count) |
| `maxSelected` | Most options that may be checked (default every option, at least 1) |
| `checkedOptionIds` | Options that start checked, each an option id, within `maxSelected` |

The wearer swipes to move focus, taps the focused option to toggle it, and
taps the final `Done` row to submit (the gesture grammar is unchanged: tap
selects, swipe moves focus, double-tap goes back). A check past
`maxSelected` and a `Done` below `minSelected` are ignored; the `Done` label
reads `Done (pick N more)` while short. The decision frame shows a checkbox
for every option in the cursor column, so a toggle and a focus move each
repaint that one image. The answer is a `decision.response` carrying
`choiceIds` (see below).

### `image` (contract revision 6)

`image {src, alt, fit}` shows a picture. It is a pinned block, not a
composition, and the only component whose payload is binary.

| Prop | Rule |
|---|---|
| `src` | Required. Exactly `data:image/png;base64,<payload>` or `data:image/jpeg;base64,<payload>`. No URL is ever fetched. |
| `alt` | Required, non-blank, at most 80 characters, no control characters. The text fallback for text-only drivers, for a page past its four image containers, and for a body that cannot be decoded. |
| `fit` | Optional. `contain` (default) scales the whole picture into the area; `cover` fills it and center-crops. |

Agent bytes are bounded at parse time, before anything is decoded. The
parser checks, in this order: the data-URI prefix; the base64 text length;
base64 validity; the decoded size; the magic bytes against the declared
type; the width and height read by hand from the PNG `IHDR` or the first
JPEG `SOF0`/`SOF1`/`SOF2` header (JPEG segments are walked with bounds
checks; arithmetic and lossless JPEG are refused); and for a PNG, a dry
inflate of the `IDAT` stream into a counting sink that stops at the size the
header allows (so a small file cannot expand into a huge buffer). Decoding
happens later, only in the raster step, in a background isolate.

| Limit | Value | `ui.capabilities` key |
|---|---|---|
| Decoded image bytes | 262144 (256 KiB) | `maxImageBytes` |
| Source pixels | 4000000 | `maxImagePixels` |
| Source width or height | 4096 | `maxImageSidePx` |
| `image` components per document | 4 | `maxImageBlocks` |
| `alt` characters | 80 | `maxImageAltCharacters` |

Rejections use their own wire codes and fixed messages that never echo the
payload: `invalidImageSource` (not a PNG or JPEG data URI, or bad base64),
`imageTooLarge`, `invalidImageFormat` (bad header, a type that does not match
the declared MIME, an `IDAT` stream that expands beyond its declared size, or
an unsupported JPEG kind), and `imageDimensionsExceeded`. A missing or blank
`alt` or `src` is `malformed`; an unknown `fit` or prop is `unknownProp`; an
over-long `alt` or a fifth image is `invalidDocument`.

On the G2 the page planner gives a `contain` picture an image container the
size of the fitted picture, centered in its four-row (128 px) area, so a 4:3
picture needs one 288 px container instead of two. A `cover` picture fills the
area and splits across two containers at 288 px. The raster converts to
luminance (alpha over black), fits, and dithers to 16 levels with
Floyd–Steinberg, the only dithering the design system allows. Lint marks every
`image` `IMAGE_UNSTYLED` (a warning). `bind` is not supported on `image`, and
`ui.update` cannot patch it: re-render with a larger revision.

### Compositions (C4b)

Contract revision 3 adds `table`, `checklist`, and `data`. They are agent
conveniences. The parser expands each one into an existing pinned block and
keeps the component id. They never reach the compiler as new block types.

- `table {columns, rows}`: 1 to 4 columns and 1 to 20 rows. Each row must
  have one cell per column. Cells are text, numbers, or booleans (`yes` or
  `no`; whole numbers print without `.0`). One column becomes a `keyValue`
  with empty values. Two columns become a `keyValue` of label and value.
  Three or four columns become one text block: a header line joined with
  ` · `, then one line per row. Never a grid. More columns or rows is
  `invalidDocument`; a wrong cell count is `malformed`.
- `checklist {items, title}`: 1 to 20 items, each `{id, label, done}` with no
  other keys. It becomes one text block. The first line is `N of M done`, or
  `<title> · N of M done`. Each item is one line, `●` when done and `○` when
  pending. A checklist is display only and never collects input.
- `data`: carries exactly one shape, or a bare `value`. `hint` (`stat`,
  `spark`, `line`, `bar`) is advisory and the phone may override it.
  - `value` alone becomes a `stat` with `unit`, `label`, and `delta`.
  - `series` of 3 or more numbers becomes a `spark`. With `value` it becomes
    a `stat` with the series as its trend, unless `hint` is `spark`. With
    `hint` `stat` and no `value`, it is a `stat` of the last sample with the
    series as trend.
  - `series` of fewer than 3 becomes a `stat` of the last sample (or `value`)
    with no trend.
  - `parts` (`{label, value}`) becomes a horizontal `bar`. Each label ends
    with its rounded percentage and the values sum to about 100. Parts that
    sum to 0 are rejected. Pie charts are not a type.
  - `ranking` (`{label, value}`) becomes a horizontal `bar`, largest first,
    at most 6 bars. Extra entries fold into a last bar labelled `Other`.
  - `lines` (`{name, points}`) becomes a `line`.
  - Two shapes at once, no shape and no value, or an unknown `hint` is
    rejected.

A text patch (`ui.update`) by component id applies only where the
composition expanded to a text block: a table of 3 or 4 columns, or a
checklist.

## Revision semantics

- Every `documentId` carries a monotonically increasing `revision` on both
  `ui.render` and `ui.update`.
- The phone-side registry (bounded to 64 tracked ids) drops stale or
  duplicate revisions with `ui.rendered {status: rejected}` carrying the
  `STALE_REVISION` lint code; an older revision never renders over a newer
  one.
- `ui.clear` forgets the id, restarting its revision sequence.
- A fresh server session restarts every revision sequence for that
  endpoint: a `connection.ready` that did not follow a `connection.resume`
  (first connect, or a reconnect after the server restarted). A restarted
  agent may start again at revision 1. The endpoint's documents also leave
  the glasses, because the server that owned them can no longer update or
  clear them; the agent re-renders what it wants shown. A resumed
  connection keeps the history and the documents, so replayed events are
  still rejected.

## Outbound feedback

### `ui.rendered`

```json
{
  "type": "ui.rendered",
  "documentId": "status-card",
  "status": "rendered",
  "warnings": [],
  "lint": []
}
```

`status` is `rendered` (composed as intended), `degraded` (rendered after
deterministic degradation or lint errors — the agent should fix the
composition), `rejected` (nothing rendered; `warnings[]` carries the
machine-readable reason), or `queued` (contract revision 7: valid, but
waiting behind a document of equal or higher priority that holds the
glasses; `warnings[]` carries a `queued:` explanation). A queued document
gets a second `ui.rendered` with `rendered` or `degraded` when it reaches
the glasses. It can also leave the queue without showing (TTL expiry,
queue overflow, `ui.clear`, or a fresh server session), in which case no
second message follows. Contract revision 8 adds two statuses:

- `deferred`: valid, but a space rule holds it back for now. A widget that
  is not the one on the home screen, a widget refresh inside the 8 s widget
  refresh limit (the latest content is kept and applied when the limit
  allows), or a document the wearer dismissed less than 60 s ago. A
  widget gets `rendered` for the same id when it shows or its refresh
  lands. A document inside the dismiss cool-down never shows; resend it
  after the cool-down.
- `muted`: the wearer's preferences hide it (revision 9 produces it): a
  mute, or a space the wearer did not allow for this endpoint. The agent is
  told the effect, never the preference, and nothing is held back: a muted
  document is not shown later.

Contract revision 9 also produces `deferred` for the wearer's quiet hours
(see "Wearer preferences (contract revision 9)"). A document hidden by a
preference does not use up its revision.

A widget over a limit is `rejected` with a `space-limit` warning. `lint[]`
entries are `{code, severity, message, elementId?}`.

### `ui.preview.result`

```json
{
  "type": "ui.preview.result",
  "png": "<preview-path>",
  "lint": [],
  "budget": null
}
```

`png` is the rendered preview image; the glasses are never touched. Over the
bridge it is a `data:image/png;base64,` URI (576×288, 8-bit grayscale of the
glasses' 16 levels, black is see-through), because a remote agent cannot
open a phone path. Local tools may still return a file path.

### `decision.response`

```json
{
  "type": "decision.response",
  "decisionId": "decision-1",
  "nonce": "nonce-1",
  "choiceId": "halt",
  "confirmed": false,
  "request_id": "req-1"
}
```

Emitted when the user resolves the decision on the glass. `nonce` echoes
the decision block's nonce for correlation (empty string when the block
carries none). Expired or replaced decisions never emit a response.

A multi-select answer (contract revision 10) adds `choiceIds`, the checked
option ids in option order (possibly empty when `minSelected` is 0), and
sends an empty `choiceId` and `confirmed: false`:

```json
{
  "type": "decision.response",
  "decisionId": "decision-2",
  "nonce": "nonce-2",
  "choiceId": "",
  "choiceIds": ["sales", "ops"],
  "confirmed": false,
  "request_id": "req-2"
}
```

A single answer never carries `choiceIds`.

`request_id` is generated by the phone. It is reused across ambiguous
retries after an acknowledgement timeout or connection loss. The bridge
answers with one of:

- `message.accepted {request_id, ok: true}`: terminal success.
- `message.error {request_id}` or an `ok: false` answer: terminal. The phone
  never retries a rejected decision.

An explicit `agent_busy` answer is not a rejection: the phone retries with
a fresh `request_id` until the decision expires. A response still queued
past its decision TTL is dropped with no delivery claim. The TTL is the block `ttl`, else the document `ttl`, else 2 minutes.
The queue is bounded to 8 responses per endpoint; the oldest is dropped.
Timeout retries never close the socket.

### `ui.event`

Contract revision 8. A wearer action that is not a decision, sent only to
the endpoint that owns the document. It carries no content, only what
happened.

```json
{"type": "ui.event", "documentId": "widget-build", "kind": "open"}
{"type": "ui.event", "documentId": "menu", "kind": "open", "elementId": "item-2"}
```

| `kind` | When |
|---|---|
| `open` | The wearer tapped a list row (`elementId` is the row's item id) or tapped the widget shown on the home screen |
| `page` | The wearer turned a page of a multi-page document |
| `dismiss` | The wearer double-tapped the document away (never sent for a decision) |
| `widget_focus` | The wearer swiped to this widget on the home screen |
| `menu` | Contract revision 12: the wearer picked one of the document's `menuItems` from the hold menu (`elementId` is the item id). A `med` item is sent only after the wearer confirms |

Events are best-effort and never acknowledged. Document ids are the ones the
agent sent, never the phone's scoped ids.

### `menuItems` (contract revision 12)

A document may carry `menuItems`: at most 3 (`maxMenuItems`) of
`{id, label, risk?}`. `id` follows the element id rules and is unique in
the list; `label` is 1 to 24 characters (`maxMenuLabelCharacters`) with no
control characters; `risk` is `low` (default, acts on select) or `med` (the
wearer confirms first). There is no high risk. Anything else is
`invalidDocument` or `malformed`. The wearer holds to open the shell's menu:
these items first, then Home. The footer of a surface with items shows
`hold more`. Hold does nothing during a decision. On the home screen the
items of the widget being shown are offered.

### `ui.capabilities`

```json
{
  "type": "ui.capabilities",
  "contractRevision": 13,
  "sliceMode": true,
  "components": ["text", "keyValue", "status", "progress", "list", "choice",
    "confirm", "icon", "divider", "header", "badge", "footer", "stat",
    "spark", "line", "bar", "gauge", "timeline", "daystrip", "image",
    "stack", "row", "tiles", "card", "table", "checklist", "data", "link"],
  "display": {
    "widthPx": 576,
    "heightPx": 288,
    "grayLevels": 16,
    "maxTextContainers": 8,
    "maxImageContainers": 4,
    "holdGestures": true,
    "inPlaceTextUpdate": true
  },
  "limits": {
    "maxTextBytes": 2000,
    "maxBlocks": 24,
    "maxOptions": 8,
    "maxListItems": 32,
    "maxLineSeries": 3,
    "maxBarEntries": 12,
    "maxGaugeThresholds": 4,
    "maxTimelineEvents": 8,
    "maxDaystripBlocks": 12,
    "maxFigureLabelCharacters": 24,
    "maxLinkUrlBytes": 2048,
    "maxMenuItems": 3,
    "maxMenuLabelCharacters": 24,
    "maxContainerDepth": 3,
    "maxImageBlocks": 4,
    "maxImageAltCharacters": 80,
    "maxImageBytes": 262144,
    "maxImagePixels": 4000000,
    "maxImageSidePx": 4096
  },
  "spaces": {
    "interrupt": {"owner": "none"},
    "focus": {"owner": "yours"},
    "glance": {"owner": "none", "widgetsOwned": 1,
      "maxWidgetsPerEndpoint": 8, "maxWidgetsTotal": 24,
      "widgetRefreshMinMs": 8000}
  },
  "preferences": {"effect": "none",
    "allowedSpaces": ["interrupt", "focus", "glance"]},
  "templates": {
    "owned": [{"name": "gauge", "version": 1, "enabled": true}],
    "maxPerEndpoint": 32,
    "maxBytes": 8192
  }
}
```

`spaces` (revision 8) reports who holds each space right now: `yours`,
`other`, or `none`. An endpoint never learns which other endpoint holds a
space. It is a snapshot when the message is sent, not a subscription.
`preferences` (revision 9) is the current effect of the wearer's settings
for this endpoint, never the settings: `effect` is `none`, `restricted`
(some spaces hidden), `quietHours` (only decisions and interrupt alerts
show), or `muted` (only decisions show), and `allowedSpaces` lists the
spaces that can show right now (decisions always can). Quiet-hour times and
the mute flag themselves are never sent. It is re-sent when the wearer
changes a setting, and is a snapshot otherwise: a quiet-hours boundary
passing does not send a new one. `templates.owned` (revision 9) lists the
templates this endpoint owns, with `enabled: false` for one that no longer
lints; bodies are never listed.

Lets an agent discover what the HUD supports before it renders. The phone
sends it on every `connection.ready`, including after a resume, and again
whenever slice mode changes. It is sent per endpoint. It carries no device
identifiers, battery state, or user content. Limit values mirror `HudDocument`.

## Spaces (contract revision 8)

One display, many endpoints. A document lives in one space, strongest
first: `interrupt` (decisions and urgent alerts, `p0`/`p1`), `focus` (the
surface the wearer is working in), `glance` (home-screen widgets), and the
phone's own seed underneath. Set it with `doc.space`.

- A stronger space preempts a weaker one. The displaced document waits in
  its endpoint's queue and returns when the stronger one ends.
- Within a space the newest request from the endpoint the wearer last
  interacted with takes the display. Everything else waits in its own
  endpoint's queue (`queued`). A pending decision is never displaced by an
  equal-tier request.
- Each endpoint has its own queue (8 documents). One endpoint never fills,
  evicts, or reorders another's.
- A wearer dismiss (double-tap) keeps that `documentId` off the display for
  60 s, except decisions. A render in that time is `deferred` and never
  shows.
- With every endpoint down, any decision on the glasses or waiting is shown
  as expired and dropped.

### Widgets (`space: "glance"`)

A widget is a small document shown only on the home screen (the seed), one
at a time, full width under the seed's chrome. Widgets belong to projects
more than agents: one endpoint may own several. The wearer swipes up and
down between them; nothing rotates by itself. Tap reports `ui.event open`.

| Limit | Value |
|---|---|
| Widgets per endpoint | 8 |
| Widgets in total | 24 |
| Components per widget | 3, and it must fit one page: about two short lines |
| Refresh | At most one per 8 s per widget; faster refreshes coalesce to the latest |
| Element ids | Must not start with `seed-` |
| Decisions | Not allowed; use `decision.request` |

A widget is replaced by rendering the same `documentId` with a higher
revision, or changed with `ui.update`. `ui.clear` removes it, and a `ttl`
expires it. A widget that is not the one showing reports `deferred`, then
`rendered` when the wearer swipes to it.

## Templates (contract revision 9)

A template is a named, versioned, parameterized composition an endpoint
saves once and renders many times with new data. It belongs to the endpoint
that saved it and is stored under that endpoint's stable configured id.
Another endpoint can never read, render, replace, or delete it; sharing
happens only by promotion into the curated catalog (owner action, see
"Catalog growth" in `SHELL_CONTRACT.md`).

### `ui.template.save`

```json
{
  "type": "ui.template.save",
  "name": "gauge",
  "version": 1,
  "params": {
    "type": "object",
    "properties": {
      "title": {"type": "string", "maxLength": 20},
      "value": {"type": "integer", "minimum": 0, "maximum": 100},
      "unit": {"type": "string", "default": "%"}
    },
    "required": ["title", "value"]
  },
  "body": {
    "space": "glance",
    "blocks": [
      {"id": "head", "type": "header", "props": {"title": "${title}"}},
      {"id": "n", "type": "data",
        "props": {"label": "Level", "value": "${value}", "unit": "${unit}"}}
    ]
  }
}
```

- `name`: lower-case letters, digits and hyphens, starting with a letter,
  at most 32 characters. `version`: a whole number from 1 to 9999.
  Saving the same `name@version` again replaces it.
- `params` is a JSON Schema subset: an object with `properties` and
  `required`. A property has a `type` of `string`, `number`, `integer`,
  `boolean`, or `array` (with `items.type` one of the scalar types), and
  may carry `enum`, `minimum`, `maximum`, `maxLength` (up to 200),
  `maxItems` (up to 20), and `default`. Anything else is rejected. A
  parameter must be `required` or have a `default`. At most 12 parameters.
- `body` is a document body: `blocks` (the nested wire form) or the flat
  `root` plus `components` form of the agent tools, optionally with
  `title`, `priority`, `space`, and `ttl` defaults. No `documentId`,
  `revision`, or `dataModel`.
- `${param}` slots go inside component prop values only, never in ids,
  types, `bind`, or keys. A prop value that is exactly one slot takes the
  parameter's type (a number stays a number, an array stays an array); a
  slot inside longer text becomes that value as text. An array parameter can
  fill a whole value only (for example a `spark` series). Substitution is a
  single pass: data that happens to contain `${x}` is never substituted
  again. A slot naming an undeclared parameter is rejected.
- No `choice` or `confirm` anywhere in a template: every decision is a
  `decision.request`.
- Limits: 32 templates per endpoint (distinct `name@version`), and at most
  8192 bytes of UTF-8 for the `params` and `body` JSON together.
- Lint: the body is expanded with sample data (defaults, enum values, or
  placeholders), parsed exactly like a `ui.render`, and linted. Any
  lint error or wire error rejects the save.

A template holds whatever
`ui.render` can hold. Element ids are the template's own ids, so a
`ui.update` patch addresses `id` as usual.

### `ui.template.delete`

```json
{"type": "ui.template.delete", "name": "gauge", "version": 1}
```

`version` is optional: without it every version of `name` is deleted.

### `ui.template.result`

```json
{
  "type": "ui.template.result",
  "name": "gauge",
  "version": 1,
  "status": "saved",
  "lint": [],
  "warnings": []
}
```

`status` is `saved`, `deleted`, or `rejected`. A rejection puts a
machine-readable reason first in `warnings[]` (`name:`, `version:`,
`params:`, `body:`, `slot:`, `size:`, `limit:`, `decision:`,
`template-not-found:`, or a wire or lint reason) and the lint findings in
`lint[]`. `version` is null when a delete named no version. Messages carry
names and counts, never data values. Saving and deleting work with slice
mode off (they only touch the phone's storage).

### Rendering a template

```json
{
  "type": "ui.render",
  "documentId": "cpu-now",
  "revision": 1,
  "doc": {
    "type": "template",
    "name": "gauge",
    "version": 1,
    "data": {"title": "CPU", "value": 41},
    "title": "CPU"
  }
}
```

`doc.type` is `template`; `version` is optional (the highest version you
own); `title`, `priority`, `space`, `ttl`, and `nonce` may override the
template's defaults. `data` must satisfy the template's params: unknown or
missing parameters, wrong types, and out-of-range values are rejected with a
`template-data:` warning and do not use up the revision. After substitution
the document is parsed and submitted exactly like a `ui.render`, so every
space, queue, widget, and lint rule applies and the same `ui.rendered`
feedback follows. A `{type: "template"}` document is not valid in
`ui.preview` or `decision.request`.

A template is linted again at every render. One that no longer lints (for
example after a contract revision changed the renderer or lint) is
disabled: the render is `rejected` with a `template-disabled:` warning
naming `name@version` and the lint findings, `ui.capabilities` reports it
with `enabled: false`, and it stays disabled until saved again. A name the
endpoint does not own, including one another endpoint owns, is
`template-not-found:`.

### Persistence

Templates are stored app-private per endpoint and mirrored, validated, to
the wearer's selected shared folder as `workbench-hud-templates.json`. The
mirror holds templates only. It is read back only when the app-private copy
is missing, is validated before use, and an invalid or partial edit never
replaces the last validated copy. A restored template is inert: nothing
renders after a restart until a live session sends a render. Templates of an
endpoint the wearer removes from the configuration are deleted; editing an
endpoint keeps them.

## Wearer preferences (contract revision 9)

The wearer sets, per endpoint, on the phone only: the spaces that may show,
quiet hours, and a mute. Agents never see the settings, only their effect.
Applied to a new `ui.render` before it reaches the arbiter:

1. A document with a decision always shows (decisions are `interrupt`).
2. A mute hides everything else: `ui.rendered` `muted`.
3. A space the wearer did not allow hides its documents: `muted`.
   Interrupt alerts obey this setting.
4. During quiet hours only an `interrupt` shows; every other space is
   `deferred`. Quiet hours are a local wall-clock range and may cross
   midnight; equal start and end means off.

Nothing is queued or replayed after a preference lifts: send the document
again when it still matters. Preferences also reach what is already
showing. When the wearer changes a setting, and every 30 seconds while the
HUD is on (which is how a quiet-hours start takes effect), the phone removes
your non-decision documents that may no longer show: the current surface,
queued documents, and home-screen widgets. You get one `ui.rendered` with
`muted` or `deferred` for each removed `documentId`. Removal is not a wearer
dismiss: no 60 s cool-down starts and no `ui.event` is sent. The revision
for that id is forgotten, so you can render it again (even at revision 1)
once the preference lifts. A later `ui.update` to a removed document is
`rejected` like any update to a document that is not showing. A decision is
never removed. `ui.capabilities` is re-sent whenever the effect changes,
including when quiet hours start or end.

## Telemetry (local only)

Revision 9 adds nothing to the wire for telemetry. The phone counts, per
contract revision and on the phone only, component types, template names
(the only free-form key), lint codes, and the `degraded`, `rejected`, and
`templateDisabled` events. It stores no content, documents, data, or ids.

## Slice mode off

When slice mode is off, HUD envelopes other than `ui.preview`,
`ui.template.save`, and `ui.template.delete` get
`ui.rendered` with status `rejected` and a warning starting `sliceModeOff:`.
Nothing is rendered.

## Endpoint isolation

- Each endpoint has its own session and revision registry.
- Document ids are scoped per endpoint. Two endpoints may use the same
  `documentId` without interfering.
- A decision answer goes only to the endpoint whose document carried it.
- Removing or editing an endpoint clears only its documents.
- Inside the phone, ids are scoped by an opaque token, never the configured
  endpoint id, so phone logs never name an endpoint. Agents always see their
  own unscoped ids.
- When slice mode turns on again, every endpoint starts a fresh revision
  sequence: the previous documents are gone, so an agent may replay its
  last state at any revision after it sees `ui.capabilities` with
  `sliceMode: true`.
- `ui.preview` runs off the main isolate, at most one per endpoint at a
  time; extra previews sent while one is rendering are dropped.
- Nothing about a document is persisted. A document restored after a restart
  never renders or answers. Templates are persisted but inert until a live
  session renders them.

## Error codes

`ui.rendered {status: rejected}` warnings name one of:

| Code | Meaning |
|---|---|
| `malformed` | Missing required field or wrong JSON type |
| `unknownBlockType` | Component `type` is not a pinned block name |
| `unknownProp` | Field not in the pinned schema (component, props, patch) |
| `invalidBind` | Bad bind path grammar, or bind on a component that is neither text nor a stat |
| `invalidDocument` | Structure parsed but document validation rejected it |
| `documentIdMismatch` | Envelope `documentId` differs from the document's |
| `revisionMismatch` | Envelope `revision` differs from the document's |
| `invalidImageSource` | `image` `src` is not a PNG or JPEG base64 data URI, or its base64 is invalid |
| `imageTooLarge` | `image` payload is larger than 256 KiB |
| `invalidImageFormat` | `image` bytes are not a well-formed PNG or JPEG of a supported kind |
| `imageDimensionsExceeded` | `image` declares more than 4,000,000 pixels or 4096 pixels on a side |

## Lint codes

`ui.rendered` and `ui.preview.result` carry lint findings with these wire
codes (severity `warning` unless noted):

`MULTIPLE_FOCUS`, `LIT_BUDGET`, `TRUNCATED`, `GLYPH_DROPPED`,
`CONTAINER_BUDGET`, `FIGURE_DENSITY`, `RAW_STYLE`, `DECISION_EMBEDDED`,
`NO_FOOTER_ACTION`, `IMAGE_UPDATE_RATE`, `STALE_REVISION`,
`CHART_UNWARRANTED`, `DUPLICATE_STATUS`, `IMAGE_UNSTYLED`.

`CHART_UNWARRANTED` (document level): a `spark` with fewer than 3 samples, a
`line` whose every series has fewer than 3 points, or a `bar` with fewer than
2 bars. `DUPLICATE_STATUS` (document level): two `status` components with the
same label (trimmed, case-insensitive), or a `status` whose label equals the
header title. `IMAGE_UNSTYLED` (document level): every `image` component. It is
informational: it needs no change, carries no `fix`, never makes a document
invalid, and never changes the `ui.rendered` status. Document-level lint
reaches an agent in `ui.preview.result`.

Each lint entry may also carry these optional fields (additive; absent when
not applicable, so older consumers are unaffected):

- `path`: dot/bracket path to the offending element, when computable.
- `fix`: one short actionable sentence telling the agent what to change. It
  never contains document text.
- `autoApplied`: `true` only when the phone already performed the correction
  (currently `TRUNCATED` and `GLYPH_DROPPED`); omitted otherwise.

`unknownProp` errors name the nearest pinned prop when one is within edit
distance 2, for example `Unknown prop "lable" ...; did you mean "label"?`.
`ui.capabilities` reports the current `contractRevision` (13 added the document field `wake`: a `focus` document with `wake: true` lights a sleeping display, after wearer preferences; 12 added `menuItems`, `ui.event` `menu`, and the `maxMenuItems` and `maxMenuLabelCharacters` limits; 11 removed `qr` and added links: `url` on `list` items and the `link` shorthand; 10 added the `gauge`, `timeline`, `daystrip`, and `qr` figures, the multi-select `choice` with `choiceIds` on `decision.response`, and `bind` on `stat` values; 9 added templates, the `muted` and quiet-hours `deferred` preference effects, and the capabilities `preferences` and `templates` content; 8 as of spaces, widgets, `ui.event`, and the `deferred`/`muted` statuses; 7 added `queued`; 6 added the `image` component; `path`, `fix`, and `autoApplied` arrived in revision 2).

## Validation harness

- In-process E2E: `test/glass/hud_session_e2e_test.dart` runs the full
  wire path over the shared scenario builders in
  `tool/hud_e2e_scenarios.dart` (render + tick without page rebuild,
  stale-revision rejection, decision nonce echo, TTL expiry, clear,
  preview, paging).
- Real-socket rehearsal: `tool/mock_voice_websocket_server.dart` with
  `MOCK_HUD_SCENARIO=card|tick|decision|stale|list|templates` pushes the scripted
  scenario and logs captured `decision.response` lines
  (`MOCK_HUD_STEP_MS` spaces the pushes; default off).
