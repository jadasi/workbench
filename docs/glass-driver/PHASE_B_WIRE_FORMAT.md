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
- Outbound feedback (`ui.rendered`, `ui.preview.result`,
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
  (null formats as empty text).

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
is supported on `text` components only — binding any other type is
`invalidBind`.

| Type | Pinned props |
|---|---|
| `text` | `text`, `style`, `emphasis` |
| `keyValue` | `entries` (`{label, value}` objects) |
| `status` | `label`, `state` |
| `progress` | `fraction`, `label` |
| `list` | `items` (`{itemId, text}`), `selectedItemId` |
| `choice` | `prompt`, `options` (`{optionId, label}`), `selectedOptionId`, `decisionId`, `ttl`, `nonce`, `agent` |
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
| `image` | `src`, `alt`, `fit` |
| `stack` | `children` |
| `row` | `split`, `children` |
| `tiles` | `children` |
| `card` | `children`, `title` |
| `table` | `columns`, `rows` |
| `checklist` | `items` (`{id, label, done}`), `title` |
| `data` | `label`, `value`, `unit`, `delta`, `series`, `parts`, `ranking`, `lines`, `hint` |

Enums: `status.state` is `neutral|active|success|warning|critical`;
`text.style` is `title|body|caption|mono`; `confirm.risk` is `low|high`
(high risk requires hold-to-focus before a tap can answer).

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
- `muted`: the wearer's preferences hide it (Phase D4). The status is
  defined now so agents can handle it; nothing produces it yet. The agent
  is told the effect, never the preference.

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

Events are best-effort and never acknowledged. Document ids are the ones the
agent sent, never the phone's scoped ids.

### `ui.capabilities`

```json
{
  "type": "ui.capabilities",
  "contractRevision": 8,
  "sliceMode": true,
  "components": ["text", "keyValue", "status", "progress", "list", "choice",
    "confirm", "icon", "divider", "header", "badge", "footer", "stat",
    "spark", "line", "bar", "image", "stack", "row", "tiles", "card"],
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
  "templates": {"owned": [], "maxPerEndpoint": 32}
}
```

`spaces` (revision 8) reports who holds each space right now: `yours`,
`other`, or `none`. An endpoint never learns which other endpoint holds a
space. It is a snapshot when the message is sent, not a subscription.
`preferences` and `templates` are placeholders with fixed shape: the
wearer's preference effect for this endpoint (Phase D4) and the templates it
owns (Phase D3).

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

## Slice mode off

When slice mode is off, HUD envelopes other than `ui.preview` get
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
- Nothing is persisted. A document restored after a restart never renders or
  answers.

## Error codes

`ui.rendered {status: rejected}` warnings name one of:

| Code | Meaning |
|---|---|
| `malformed` | Missing required field or wrong JSON type |
| `unknownBlockType` | Component `type` is not a pinned block name |
| `unknownProp` | Field not in the pinned schema (component, props, patch) |
| `invalidBind` | Bad bind path grammar, or bind on a non-text component |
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
`ui.capabilities` reports the current `contractRevision` (8 as of spaces, widgets, `ui.event`, and the `deferred`/`muted` statuses; 7 added `queued`; 6 added the `image` component; `path`, `fix`, and `autoApplied` arrived in revision 2).

## Validation harness

- In-process E2E: `test/glass/hud_session_e2e_test.dart` runs the full
  wire path over the shared scenario builders in
  `tool/hud_e2e_scenarios.dart` (render + tick without page rebuild,
  stale-revision rejection, decision nonce echo, TTL expiry, clear,
  preview, paging).
- Real-socket rehearsal: `tool/mock_voice_websocket_server.dart` with
  `MOCK_HUD_SCENARIO=card|tick|decision|stale|list` pushes the scripted
  scenario and logs captured `decision.response` lines
  (`MOCK_HUD_STEP_MS` spaces the pushes; default off).
