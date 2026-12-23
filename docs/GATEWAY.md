# Agent gateway

The phone connects to a server that speaks the protocol in
`docs/VOICE_WEBSOCKET.md`. `tool/gateway` is that server. It gives any agent
the same abilities on the glasses and owns the state that must outlive a
restart: widgets and the speech you chose to share.

```text
glasses ── phone ── WebSocket ── gateway ── backend: Claude, Hermes, any model
                                    │
                                    └── MCP /mcp (tools for agents that loop themselves)
```

## Run it

```sh
dart run tool/gateway/main.dart --agent Claude=claude
```

Then on the phone, **Tools → Agent servers**: the computer's address, port
8787, the secret from `<home>/.workbench-gateway/secret`, and the agent name
`Claude`. Say "Hey Claude, create a shopping list and add milk."

The default bind is `127.0.0.1`. Use `--host <trusted-lan-address>` for a
phone on the same network, or `adb reverse tcp:8787 tcp:8787` over USB. The
connection is plain `ws://`: outside a network you trust, run it through a
VPN such as Tailscale or WireGuard.

## Backends

`--agent NAME=KIND`, repeatable. `NAME` is the wake name.

| Kind | What it is | Configuration |
|---|---|---|
| `claude` | The Claude Code CLI, one resumed session per name, with only the gateway's tools: no file, shell, or web access, and none of your own settings | A signed-in `claude`; `--model` optional |
| `hermes` | A Hermes API server. Hermes runs its own tools, so also add the gateway's MCP server to its configuration | `HERMES_URL`, `API_SERVER_KEY` |
| `openai` | Any OpenAI-compatible chat endpoint with tool calls, including a local model server | `OPENAI_BASE_URL`, `OPENAI_API_KEY`, `--model` |
| `scripted` | Fixed commands, no model, for testing | none |
| `command:…` | Your program: message on stdin, reply on stdout, instructions in `WORKBENCH_SYSTEM_PROMPT` | point it at the MCP config |

For Hermes, enable its API server with a key, give the gateway the same key, and
add the gateway's tools to `config.yaml`, using the token from
`<home>/.workbench-gateway/mcp-token`:

```yaml
mcp_servers:
  glasses:
    url: http://127.0.0.1:8787/mcp
    headers:
      Authorization: "Bearer <mcp-token>"
```

The `/mcp` endpoint accepts only loopback connections, so Hermes and the gateway
run on the same computer.

The Claude and scripted backends have been run end to end against the phone
simulator. So has Hermes (0.17.0), with a stand-in model: its API server called
the gateway's tools over MCP and the widget appeared. It has not been run with a
real model. The OpenAI backend has not been run against a live server.

## Tools an agent gets

`reminder_set`, `reminder_list`, `reminder_cancel`, `widget_list`, `checklist_edit`, `widget_set_stats`, `widget_set_agenda`,
`widget_show`, `widget_remove`, `transcript_conversation`,
`transcript_recent`, `transcript_search`, `hud_render`, `hud_decide`.

The same list is served over MCP at `http://127.0.0.1:8787/mcp`, with the
ready-made client configuration in `<home>/.workbench-gateway/mcp.json`. It
requires its own token, not the phone's secret.

## What appears on the glasses

- A widget edit opens that widget for twelve seconds.
- A written reply opens a chat page, newest first, with earlier turns on
  later pages. Swipe to page.
- After 1.5 seconds without a result, the page shows "thinking".
- A due timer or reminder wakes the display with an alert for a minute and is
  saved in the Messages tab. If the glasses cannot show it, the gateway tries
  again every 30 seconds for an hour. The gateway must be running.
- Every reply also goes to the phone's Messages tab.
- One phone at a time: a new connection replaces the old one, so two phones
  pointed at one gateway will keep displacing each other.

## What it stores

Everything is under `--state` (default `<home>/.workbench-gateway`), readable
only by you:

| File | Contents |
|---|---|
| `secret`, `mcp-token`, `mcp.json` | Credentials |
| `widgets.json` | Widget contents |
| `reminders.json` | Pending timers and reminders |
| `transcripts/<day>.jsonl` | Speech from a phone that turned on **Share all speech** |
| `sources.json` | Data feeds you wrote; see `tool/gateway/sources.dart` |

Transcripts are kept until you delete them or say "forget the last …". They
may include other people's words; check what consent the law where you are
requires before turning sharing on. Nothing is removed from text before it is
stored or sent to the model you chose.

The gateway logs counts, timings, and states, never words.

## Test without glasses

`tool/sim` runs the phone's real connection, HUD, and display code with a
picture where the glasses would be and a text box where speech would be.

```sh
WORKBENCH_GATEWAY_SECRET=synthetic-token dart run tool/gateway/main.dart --agent Hermes=scripted
SIM_SERVERS='Hermes@127.0.0.1:8787' flutter test tool/sim/phone_sim.dart
```

Open `http://127.0.0.1:8790`. It does not cover audio, speech recognition,
correction, or Bluetooth.
