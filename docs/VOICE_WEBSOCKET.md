# Voice WebSocket bridge

Work Bench can forward finalized local transcripts to an authenticated agent
server and save the server's messages. The bridge is optional and downstream of
durable capture, VAD, STT, raw transcript persistence, shared folder export,
and Gemma correction. The glasses show only Agent HUD documents (Phase D6
removed the legacy `Queued:`/`Sending:`/`Sent:`/`Saved:`/`Received:` pages); the
same lifecycle is shown on the phone in the Messages tab.

```text
G2 audio → durable capture → VAD → final raw transcript
                                      ├→ raw transcript file
                                      └→ Gemma correction
                                             ├→ corrected transcript file
                                             └→ configured agent match
                                                        ↓
                                             authenticated WebSocket
                                                        ↓
                                  ┌─ message.accepted → transcript marked sent
                                  └─ retry window expires → stays saved

Acknowledged send → durable `.sent.message.txt`
WebSocket inbound event → durable `.received.message.txt`
```

## Configuration

**Tools → Agent connection** is a registry of up to eight independent servers.
Use **Add server**, **Remove server**, and **Save servers** to manage it. Each
server accepts:

- a different IPv4 address containing four numeric octets;
- its own numeric port from 1 through 65535;
- its own masked authentication secret stored in app-private storage;
- `Authorization: Bearer` or `X-Voice-Api-Token` upgrade authentication;
- one to four case-insensitive, deduplicated agent names.

IP addresses and agent names are unique across all servers. A matched command
goes only to the server that owns that name; Work Bench does not broadcast or
fail over to another address. Home shows one horizontally scrollable
dot-and-address item per configured server IP. Each dot turns green
independently only after its own socket receives `connection.ready`. Addresses
remain UI-only and are excluded from logs.

Every endpoint owns its socket, stream subscription, inbound processing tail,
acknowledgement map, outbound FIFO, retry timers, resume cursor, and connection
generation. There is no global readiness gate or cross-endpoint queue. A
connect failure, authentication rejection, busy response, acknowledgement
timeout, reconnect, configuration edit, or inbound failure on one endpoint
cannot disconnect, reorder, or delay another endpoint. Editing an endpoint
restarts only that endpoint; unchanged sockets remain live.

The path is fixed to `/ws`. The complete validated schema is in
[`voice_websocket.example.json`](../voice_websocket.example.json). The runtime
file is `workbench/voice_websocket.json` under the platform application-support
directory. Atomic replacement prevents a partial save from becoming active,
and an invalid external edit leaves the last valid in-memory configuration
unchanged. Version-1 single-server files migrate in memory to the first
version-2 server entry and are written as version 2 on the next save.

The selected shared folder receives a separate
`workbench-agent-servers.json` recovery document containing only endpoint IDs,
IP addresses, ports, `/ws`, authentication-header modes, and agent names. Its
schema rejects a `secret` field. When the private runtime file is absent, these
rows prefill Tools but remain disconnected until the user enters every secret
and saves. Folders created by earlier builds can infer up to four likely agent
names from labeled received-message prefixes and create a loopback/8787 draft;
the user must verify that inferred endpoint before saving.

The secret is never shown in status text and is never written to Work Bench
logs. Plain `ws://` does not encrypt its upgrade headers or messages; use it
only over a trusted local connection. Android loopback addresses the phone. A
development server on a USB-connected computer can be exposed explicitly:

```sh
adb -s <android-serial> reverse tcp:8787 tcp:8787
```

## Connection protocol

The HTTP upgrade includes exactly one configured authentication header. Work
Bench sends no client hello and waits for a version-1 `connection.ready`
message before sending agent traffic. Both the HTTP upgrade and the subsequent
ready wait have independent ten-second bounds. A stalled upgrade is abandoned,
any socket that completes after that bound is closed, and the endpoint resumes
its normal reconnect and FIFO retry schedule.

## Messages tab

The Messages tab shows `All` followed by one horizontally scrollable 48dp
agent button for every configured name across every endpoint. A selected
button carries both the canonical agent name and its endpoint ID. Filtering,
direct sends, drafts, sending state, and success or failure feedback are scoped
to that destination. A pending send on one endpoint never disables another
endpoint's agent buttons or composer. `All` continues to combine durable
messages and transcripts from every endpoint.

A direct send enters that endpoint's bounded live FIFO immediately, so the
composer never waits indefinitely for a socket acknowledgement. The draft
clears after queue admission. While delivery is active, the agent's message view
shows the message as `Queued` with `Sending…`. If the socket write or
acknowledgement times out, the endpoint immediately leaves the ready state, its
Home dot becomes inactive, and the row says: `Unable to send. Queued and will
retry when the connection returns.` The same row provides a 48dp **Delete
queued message** action that removes only that endpoint's item. Deletion is
best-effort if a prior write reached the server but its acknowledgement was
lost.

## Docker mock validation

The checked-in validation builds a temporary mock-server executable and Docker
image, starts two authenticated `/ws` servers on different container IPs with
different authentication secrets and agent names, confirms agent-name routing
plus acknowledged outbound and readable inbound signals on both, stops the first
server, and proves the second remains usable:

```sh
tool/run_multi_voice_websocket_docker_validation.sh
```

The runner gives every container, network, and image a unique task-scoped name.
Its exit trap removes both containers, the temporary network and image, and the
compiled temporary artifact on success and failure. The mock logs only signal
character counts; it does not log configured names, secrets, or message bodies.

The modern message envelope is:

```json
{
  "type": "message.send",
  "request_id": "<unique-request-id>",
  "agent": "Agent One",
  "message": "pull the latest changes"
}
```

A transcript is marked sent only after a matching version-1 `message.accepted`
with `ok: true` and no negative `result.sent`. An explicit non-busy rejection,
missing agent match, unavailable configuration, canceled queue, or exhausted
retry window leaves it saved. A corrected default-flow route shows as sending
before it waits for the acknowledgement.

For a live Gemma-corrected command, the durable raw STT transcript must begin
with the complete word `Hey`. Gemma may then recover the canonical configured
agent from a mispronounced or poorly recognized following word. A bare agent
alias, a mid-sentence `hey`, or a larger word such as `heyday` is never
activation evidence and stays saved without a WebSocket send.

If the connection closes, Work Bench reconnects and resends the modern request
with the exact same `request_id`. An acknowledgement timeout resends on the
still-ready socket first. If either outcome remains ambiguous after the
in-call attempts, the command stays at the head of the bounded outbound FIFO
and retries with the same ID. Servers must treat repeated request IDs
idempotently: return the prior acknowledgement without delivering the agent
command twice. An explicit non-busy `message.error` or negative
acknowledgement is not retried.

An `agent_busy` error, acknowledgement timeout, or connection loss keeps the
command in a 32-item, app-process-only FIFO. The head retries after bounded 2,
4, 8, 15, then 30-second backoff; a matching server completion may wake an
`agent_busy` head early. Later commands cannot pass the head, preserving spoken
order. Each explicit busy rejection starts a new request ID, while a retry for
an unknown acknowledgement reuses the original request ID. A command expires
after five minutes and resolves to saved so the queue cannot remain stuck
forever. Changing configuration, disconnecting, closing the client, restarting
the app, or explicitly deleting a row from the Messages tab cancels that item;
queued commands are never restored or surprisingly delivered in a later
process. The Messages tab displays live queue state only; acknowledged messages
continue into the durable sent-message archive.

Sent-message and inbound-response index snapshots are serialized. A progress
event that arrives immediately after its acknowledgement therefore cannot race
the sent-message snapshot or leave the live Messages view behind the durable
files. Every acknowledged send also refreshes the in-memory agent list even if
a reconnect caused the tab-activity hint to be stale.

App-private message persistence and history indexing do not await shared-folder
export. Small text exports run on an independent serialized tail with a
ten-second wait bound; a slow document provider therefore cannot delay Sent
history, inbound display, or later socket work. Explicit refresh and recovery
sync retain the durable app-private file as their source.

## Summary requests

The client no longer sends `summary.request`: Phase D6 retired the glasses
controls that issued it, and the dead client, connection-manager, and Android
validator code was removed afterward. An inbound `summary.result` from a server
still follows the ordinary atomic `.received.message.txt` and Messages-tab
path. An agent that wants a refresh offers it as a tap target in its own HUD
surface.

## Phone Messages agent filter and direct send


The phone **Messages** tab shows an **All** chip followed by the saved
configured agent names in one horizontally scrollable grayscale row. **All**
is selected by default and shows the ordinary combined shared-folder message
and transcript view without a message field. Selecting an agent chip filters
the body to the app-private sent and correlated received records for exactly
that agent and reveals one full-width `Message <agent>` field. Agent selection
immediately focuses that field and opens the keyboard; its **Send** action
submits the message. **All** clears focus and dismisses the composer and
keyboard.
The filtered history comes from the bounded exchange ledger, so it remains
available without requiring a shared folder and does not infer an agent from
private free-form text. Selecting
**All**, or deselecting the active agent, restores the ordinary combined view
and dismisses the message field.
Both views initially render 20 retained entries and append the next 20-row page
as a scroll ends near the bottom. The phone index keeps the newest 100 socket
messages and 100 transcripts available to this incremental view instead of
stopping after its first page; the atomic files remain the durable source.

Every readable inbound socket message is atomically saved as a received record
before the client acknowledges its event. This includes plain-text frames,
JSON-string frames, progress/completion summaries, and readable error updates,
whether or not they correlate to a configured-agent exchange. Protocol-only
connection, ping/pong, and positive-acknowledgement frames are not message
history.

A typed message uses the chip as explicit routing intent: it does not require
`Hey` or the agent name in the field. Modern delivery uses the same direct,
single-attempt acknowledgement path. Only a
matching positive `message.accepted` result clears the draft, shows success,
and archives/indexes the sent message. Rejection, busy, timeout, or connection
loss leaves the draft editable and shows an inline retryable failure. Message
text and configured agent names remain excluded from logs.

## Routing and delivery status

Configured names match as complete phrases, not substrings. Matching is
case-insensitive and the earliest match wins; a longer configured name wins a
tie. A leading spoken invocation such as `Agent One, pull the latest changes`
routes `pull the latest changes`. When the agent name appears later, the full
corrected transcript is preserved as the outgoing message.

The atomic raw transcript is saved without waiting for Gemma or the network.
The segment ID follows that item through correction and routing, and the
Messages tab shows it as saved, sending, or sent. Nothing about it is drawn on
the glasses.
The default live turn closes after VAD remains inactive for 1.5 seconds, or
about two seconds of acoustic silence including Silero qualification. Duration
chunks may enter the persistent STT FIFO earlier, but they only extend the
durable continuous transcript. Correction and routing occur once, using the
full transcript after the final endpoint. A transcript whose raw text does not
start with the complete word `Hey` stays saved without invoking Gemma or
sending a WebSocket message, and a later asynchronous raw fallback is
idempotent and cannot send it. When correction is enabled, saved agent names
are added to the validated correction instructions as local command
vocabulary; only the corrected result is eligible for agent matching and
WebSocket routing. Known configured agent names also receive conservative
acoustic alias guidance for leading command invocations. Routing independently
requires the complete word `Hey` at the start of the durable raw transcript and
the canonical agent phrase in the corrected transcript. A bare
acoustic variant, a mid-sentence `hey`, or a larger word such as `heyday` is not
activation evidence. Gemma may repair a
misheard agent name and command body only after the raw leading attention word
is present. The raw and corrected files remain separate. Explicitly disabling
correction permits the live raw transcript to route as a documented fallback.

The transcript is marked sent only after a positive acknowledgement; every
other outcome leaves it saved. After a positive acknowledgement, the message
save and shared-folder export run concurrently with the status update. The
message is never archived as sent before acknowledgement.

The agent server's `message.progress` and `message.completed` events carry
their concise user-facing text under `payload.summary` or
`payload.completion_message`. Work Bench also accepts `summary.result` text
under `result`, generic `message`, `text`, or `content` fields, nested `data`,
and non-JSON text frames. Connection and acknowledgement frames are not saved as
messages. Inbound text is saved and shown in the Messages tab only.

Every acknowledged outgoing command and readable inbound message is written
through a `.part` file and atomic rename in app-private support storage. The
final filename ends in `.sent.message.txt` or `.received.message.txt`. When
File storage is selected, completed records are exported to that shared
folder. Existing records are synchronized at startup and when the folder
changes. The **Messages** tab retains both directions with saved transcripts
and their playable WAV files. Its configured-agent chips filter exact
correlated sent/received history and expose the direct-send field described
above. The separate **Conversation** tab contains only optional
speaker-attributed turns. Normal tab loads use the app-private SQLite history
indexes; two rotating, integrity-checked SQLite recovery snapshots are also
saved in the selected shared folder after index updates. Reselecting the folder
after reinstall can seed the private index from the newest valid snapshot, and
the explicit refresh action reconciles the authoritative external WAV/TXT
files. A persistence, snapshot, or export failure never blocks the
WebSocket receive loop.

## Speech sharing and local requests

A server receives only what is addressed to one of its agents, unless the
wearer grants it more in **Tools → Display preferences**. Both grants are per
server, off by default, and stored on the phone only.

| Grant | Effect |
|---|---|
| Share all speech | Every other live utterance is sent as `transcript.segment` |
| Reply without "Hey" | For 20 seconds after this server answers a request, the next utterance of two or more words is sent to the same agent as an ordinary `message.send`. "Thanks", "stop", or "never mind" closes the window |

```json
{"type": "transcript.segment", "request_id": "…", "at": "2026-01-01T12:00:00Z", "text": "…"}
{"type": "transcript.purge", "request_id": "…", "since": "2026-01-01T11:50:00Z"}
```

The server answers each with `message.accepted`. The phone keeps unanswered
ones in memory, at most 200 per server, and resends them after a reconnect.
Speech restored after a restart is never sent. A shared utterance carries the
corrected text when Gemma corrected it and the raw transcript otherwise.

Some requests are handled by the phone and reach no agent. Say them after
"Hey [agent]":

- "off the record" stops all sharing and follow-ups until "on the record".
  It survives a restart. Requests you address to an agent still go.
- "forget the last ten minutes" (or "delete the last hour") sends
  `transcript.purge` to every configured server. The phone's own recordings
  and messages are kept. A server that is not Work Bench's gateway may ignore
  the request.
- "stop listening" (or "pause the mics") pauses listening, as below. There is
  no spoken way back.

**Pause mics** in the glasses hold menu, or **Pause listening** under
**Tools → Display preferences**, discards glasses audio on the phone before it
is stored, transcribed, or sent. The pause survives reconnects and restarts and
ends only when the wearer resumes. The glasses keep streaming audio to the
phone over Bluetooth, so this is a phone-side pause rather than a microphone
power switch. The separate phone-microphone button is not affected.

While a request is being spoken, the glasses show the words so far under
"To [agent]…", updated about once a second. The phone re-decodes the opening of
the utterance with the selected speech model; a draft is never stored, logged,
or sent, and it is skipped whenever a real transcription is waiting. Words
appear only after an agent's wake phrase, speech that is not for an agent stops
being drafted after about three seconds, and utterances longer than 15 seconds
are not drafted. Turn it off with **Show words while speaking** under
**Tools → Display preferences**. It is not available with MOSS.
`tool/sim/live_words.dart` runs the real workers on a computer against
synthesised speech; phone timing and accuracy have not been measured.

When an addressed request is heard, the glasses quote it under
"To [agent]" before correction finishes. Speech that names no agent is never
shown.

## Reliability and privacy boundaries

- WebSocket upgrade, ready, and acknowledgement waits are bounded.
- Modern `agent_busy` commands use a bounded, expiring, in-memory FIFO; its
  retry timer and pending futures are canceled on configuration changes,
  disconnect, and shutdown.
- Reconnect delay is bounded and all timers, subscriptions, and pending
  acknowledgements are canceled when configuration changes or the client
  closes.
- Socket errors never restart Bluetooth, VAD, STT, Gemma, or durable capture.
- The full raw transcript remains in its normal local file regardless of route
  outcome.
- Transcription and correction jobs restored after app or process restart may
  update their local files but can never send an old command. Only a
  transcription captured and corrected live in the current process is
  routable.
- Logs contain only generic state, authentication mode, agent count, character
  count, and sent/saved outcome. They exclude endpoint, secret, headers,
  request and server-session IDs, transcript text, and inbound content.

## Local protocol fixture

The repository includes a metadata-only local fixture for UI and device
validation. It accepts either supported upgrade header, sends
`connection.ready`, acknowledges modern messages, emits one generic inbound
event, and records only shape and character count:

```sh
dart run tool/run_voice_websocket_fixture.dart \
  --secret <local-secret> \
  --port 8787
```

Add `--busy-responses 1` to reject the first modern request with
`agent_busy`, then accept its queued retry. This provides a deterministic
device-side FIFO validation without invoking a real agent.

The checked-in Android validation target sends two synthetic commands and
requires the busy retry plus the following FIFO command to be acknowledged.
Increment the Android build suffix in `pubspec.yaml` immediately before the
`flutter run`, then use:

```sh
dart run tool/run_voice_websocket_fixture.dart \
  --secret synthetic-queue-validation-secret \
  --port 18787 \
  --busy-responses 1
adb -s <android-serial> reverse tcp:18787 tcp:18787
flutter run -d <android-serial> \
  -t tool/validate_voice_websocket_queue_on_android.dart \
  --dart-define=WORKBENCH_QUEUE_FIXTURE_PORT=18787
```

The validator exits successfully only when both sends complete in order and
the in-memory queue is empty. Remove the `adb reverse` rule after validation.

For an Android phone connected over USB:

```sh
adb -s <android-serial> reverse tcp:8787 tcp:8787
```

For a phone connecting directly over a trusted LAN, bind the fixture to all
IPv4 interfaces and save the computer's LAN address in Work Bench:

```sh
dart run tool/run_voice_websocket_fixture.dart \
  --host 0.0.0.0 \
  --secret <local-secret> \
  --port 8787
```

The fixture never prints the secret, agent message, request ID, or server
session ID. Use a synthetic secret and agent name for validation. The fixture
uses unencrypted `ws://`; never expose its all-interface bind beyond a trusted
local network.

## HUD wire envelopes

The same bridge carries the agent-driven HUD wire (additive; full reference in
`docs/glass-driver/PHASE_B_WIRE_FORMAT.md`). Inbound `ui.render`, `ui.update`,
`ui.clear`, `ui.preview`, and `decision.request` envelopes are parsed by the
phone-side HUD session; every other inbound type keeps the existing swallow
behavior, so agents and HUD envelopes can share one endpoint without
interference.

- Per endpoint: HUD envelopes obey the same endpoint-isolation, routing, and
  FIFO rules as agent messages. There is no global HUD queue or ready gate.
- Feedback: the phone answers with `ui.rendered` (rendered/degraded/rejected
  with lint codes), `ui.preview.result` (phone-only render, never the
  glasses), and `decision.response` (decisionId + block nonce + choiceId +
  confirmed). Outbound feedback reuses the bounded FIFO and acknowledgement
  discipline; a missing acknowledgement never claims delivery.
- Revisions: every `documentId` carries a monotonic revision; stale or
  duplicate revisions are rejected with the `STALE_REVISION` lint code and
  never render over a newer revision.
- Slice mode (the Agent HUD switch): while on, the HUD runtime owns the
  glasses channel; off leaves the glasses blank, since the legacy display was
  removed in D6. The phone-side Messages UI and the
  audio pipeline are never touched by HUD envelopes.
- Attached to the bridge (Phase C0): each endpoint owns its own HUD session
  and revision registry. Document ids are scoped per endpoint, a decision
  answer goes only to the endpoint whose document carried it, and removing or
  editing an endpoint clears only its documents. Nothing is persisted.
- `ui.capabilities`: sent on every `connection.ready` (including after a
  resume) and whenever slice mode changes. It carries the contract revision,
  component catalog, display and document limits. No device identifiers,
  battery state, or user content.
- `decision.response` carries a phone-generated `request_id`, reused across
  ambiguous retries. The bridge answers `message.accepted` (terminal) or
  `message.error` (terminal, never retried). A response queued past its
  decision TTL is dropped. The queue holds 8 per endpoint.
- Slice mode off: HUD envelopes other than `ui.preview`,
  `ui.template.save`, and `ui.template.delete` get `ui.rendered`
  `rejected` with a `sliceModeOff:` warning.
- `ui.preview.result.png` is a `data:image/png;base64,` URI over the bridge.
- Privacy: HUD envelopes carry no secrets. Preview images are synthetic
  renders; `decision.response` carries only ids and the block nonce.

The local mock server supports a scripted HUD rehearsal, off by default:

```sh
MOCK_HUD_SCENARIO=tick MOCK_HUD_STEP_MS=500 \
  dart run tool/mock_voice_websocket_server.dart
```

Scenarios (`card`, `tick`, `decision`, `stale`, `list`, `templates`, and the
others in `tool/hud_e2e_scenarios.dart`) push the scripted
`ui.*`/`decision.request` sequence after `connection.ready`; the mock logs
`hud_push_sent` lines and captured `decision.response` ids only — never
transcripts, secrets, or payload bodies. It also logs
`decision_response_received` (with `request_id_present=true|false`),
`hud_capabilities_received`, `hud_rendered_received`,
`hud_template_result_received` (name, status, warning count), and
`hud_preview_received bytes=<n>`: ids and counts only. A `decision.response`
with a `request_id` is answered with `message.accepted`; set
`MOCK_DECISION_REJECT=1` to answer `message.error` (`decision_rejected`)
instead. `MOCK_ACK_DELAY_MS` delays either answer. The shared scenario
builders live in `tool/hud_e2e_scenarios.dart`, the same bytes the
in-process E2E suite asserts.
