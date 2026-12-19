# Generative UI research: visual output from LLM agents

STATUS: research input for `PHASE_C_PLAN.md` (2026-12-19). This is not a
decision record. The C4 slice and the owner-decision list in the plan show
what was adopted and what still needs the owner.

**Source labels.** [S] = read in a source during the research pass. [M] =
from memory, not re-checked. Vendor limits change; re-verify any number
before you depend on it in code.

## 1. Survey of existing approaches

| System | Component model | How the model learns it | Interaction return path |
|---|---|---|---|
| Google A2UI v1.0 [S] | Flat list of `{id, component, ...}`. Children are ID references; `root` mounts the surface. Separate data model bound by JSON Pointer. Basic catalog of 18 components. | The catalog `instructions` Markdown is appended to the system prompt. The renderer advertises `supportedCatalogIds` and rejects anything outside them. | `action {name, context}`. A prompt → generate → validate loop returns `{code, surfaceId, path, message}`. |
| OpenAI ChatKit widgets [S] | Card/ListView root; Box, Row, Col, Text, Title, Badge, Icon, Button, Select, DatePicker, Divider. | Authored as a strict JSX subset in Widget Builder. | `onClickAction`/`onSubmitAction` → server. |
| OpenAI Apps SDK [S] | Inline card, carousel (3–8), fullscreen, PiP. | Tool metadata. | Inline cards: at most 2 actions, no nested scrolling. |
| MCP Apps, SEP-1865 [S] | A tool references a `ui://` HTML resource (sandboxed iframe). | Tool description. | JSON-RPC over postMessage. Servers must still return a meaningful text `content` fallback. |
| Vercel AI SDK [S] | Tool → app-owned React component, with typed tool parts. | Tool description plus Zod input schema. | Normal chat turns. |
| CopilotKit / AG-UI [S] | Three tiers: static (app owns components, agent fills in data), declarative (A2UI/Open-JSON-UI), open-ended (HTML). | Varies by tier. | Event stream. |
| Thesys C1 → OpenUI [S] | Compact line DSL; the vendor claims under half the tokens of JSON. | System prompt generated from the component library. | Not documented. |
| Microsoft Adaptive Cards [S] | `Input.ChoiceSet`, `Action.Execute`, `refresh`. Teams adds charts: donut, pie, gauge, bar variants, line (host-version dependent). | Schema plus Designer. | Invoke to the bot. |
| Slack Block Kit agent blocks [S] | Card, alert, carousel, task, plan, table. Chart block covers pie/bar/area/line: ≤12 series, ≤20 points, ≤2 charts per message. | Builder plus docs. | `block_actions`. |
| Meta Ray-Ban Display DAT [S] | FlexBox/Text/Button/Image/Icon at 600×600. | Native SDK. | Gestures. |
| Even Realities Even Hub [S] | 576×288, 16 greys, one firmware font. ≤4 image and ≤8 other containers. Lists ≤20 × 64 chars with no in-place update. | — | Tap/double-tap. |
| Apple Live Activities / complications [M] | Small fixed template families for one-glance, time-sensitive content. | Templates. | Deep-link tap. |

The production systems that work reliably are either **static** (the app owns
the components and the model supplies data) or **declarative with a closed
catalog**. Code-generating approaches need a browser engine and are slow. The
HUD's data-first, closed catalog is the right tier.

## 2. What is requested most

There is no direct usage data on visual-format requests. OpenAI's usage paper
classifies intent, not format [S]. Proxies:

- What vendors shipped for agents: cards, alerts, plans/task lists, tables,
  and bar/line/pie/area charts (Slack, Teams, ChatKit, A2UI) [S].
- What charts exist in the wild: the Beagle sample of over 41,000 web charts
  is mostly bar, line, scatter and map; pie is relatively rare [S].
- Option caps: Telegram polls 12, Discord 10, WhatsApp 12, Slack pie 12 [S].

How each request fares on the HUD:

| Request | HUD form |
|---|---|
| A single number (weather, stock, ETA) | `stat` with delta and trend (best fit) |
| Status, progress, plan | `status`, `progress`, display-only checklist |
| Trend | `spark` (1 series) / `line` (≤3) |
| Ranking | `bar`, preferring ≤6 horizontal bars with value text |
| Pie or donut | Degrade to horizontal bars with percentages |
| Table | ≤2 columns → `keyValue`; more → paged rows; never a grid |
| Comparison | 2–3 items × ≤4 attributes, or one page per item |
| Timeline, calendar | Next 3–5 events, text first |
| Map | Text directions plus an optional `qr` handoff; never a map raster |
| Scatter, heatmap, dashboard | Refuse; fall back to text or a phone handoff |

## 3. Polls

Group platforms (Telegram, Discord, WhatsApp, Teams) model a poll as
multi-voter and long-lived. Each has single- or multi-select, an anonymity
setting, tallies, and a close or expiry step. Discord marks counts as
provisional until the poll is finalized [S].

A HUD has exactly one voter. Anonymity, revoting and closing belong to the
platform on the agent's side. Conclusions:

1. **Casting a vote is a `choice` decision.** No new input type is needed.
2. **Multi-select is a real gap.** It collects a decision, so it cannot be an
   ordinary component (see the owner decisions in the plan).
3. **Showing group results is display-only**: horizontal bars with count and
   percentage as text, plus an `open | closed | provisional` state label.

## 4. Reliability techniques

1. **Grammar limits shape the tool schema.** Anthropic strict tool use
   disallows recursive schemas and `oneOf`, and caps optional and union
   parameters per request; OpenAI forbids an `anyOf` root and caps depth and
   size [S, dated; re-verify]. A recursive union over ~20 component types
   will not fit portably. The A2UI flat adjacency list
   (`{id, type, props, children:[ids]}`) does fit, and so does strict mode on a
   small envelope only. Either way, **the phone validator is the source of
   truth**.
2. **Consolidate tools.** Tool-selection accuracy drops as toolsets grow
   (LongFuncEval; practitioner reports) [S]. Anthropic recommends
   consolidating tools [S]. Use one render tool, one decide tool and one
   preview tool, not a tool per component.
3. **Descriptions and examples matter most.** Anthropic calls detailed
   descriptions the most important factor and supports schema-valid
   `input_examples` [S]. A2UI and Gemini's generative UI both depend on
   instructions, examples and post-processors [S].
4. **Data-first beats encoding-first.** Vega-Lite generation hallucinates
   fields and picks the wrong mark type. The LIDA single-try baseline produced
   30.6% invalid and 35.1% empty charts (VegaChat) [S].
5. **Repair loops with machine-readable codes work.** VegaChat reached a 0.3%
   invalid rate within 5 attempts by fixing deterministic errors without
   calling the LLM [S]. Errors should be actionable and carry an example of
   the fix [S].
6. **Preview self-critique helps, but cap it.** VegaChat's vision score
   correlated with human ratings at r≈0.71 [S]. Run deterministic lint first,
   then at most one preview pass per surface.
7. **Templates and presets** cut tokens and variance [S/M].
8. **Failure modes:** hallucinated props, wrong chart type, and empty charts
   [S]; over-use of charts, too much density, decorative containers, and
   duplicated status [M].

## 5. Gaps

- No published frequency data for poll or chart requests.
- A2UI 1.0 is labelled a release candidate in the repo but stable on the site.
- The Even Hub image limit differs between SDK documents (200×100 vs
  288×144). The repository's own calibration is authoritative.
- Apple glanceable guidance is from memory.

## Sources

- https://a2ui.org/specification/v1.0-a2ui/ · https://a2ui.org/concepts/catalogs/
- https://developers.openai.com/api/docs/guides/chatkit-widgets · https://developers.openai.com/apps-sdk/concepts/ui-guidelines · https://developers.openai.com/api/docs/guides/structured-outputs.md
- https://modelcontextprotocol.io/seps/1865-mcp-apps-interactive-user-interfaces-for-mcp
- https://ai-sdk.dev/docs/ai-sdk-rsc/migrating-to-ui.md · https://docs.copilotkit.ai/ag-ui/introduction · https://www.openui.com/docs
- https://claude.com/blog/claude-builds-visuals · https://research.google/blog/generative-ui-a-rich-custom-visual-interactive-user-experience-for-any-prompt/
- https://learn.microsoft.com/en-us/microsoftteams/platform/task-modules-and-cards/cards/charts-in-adaptive-cards
- https://docs.slack.dev/reference/block-kit/blocks/data-visualization-block/
- https://core.telegram.org/bots/api#sendpoll · https://docs.discord.com/developers/resources/poll
- https://hub.evenrealities.com/docs/build/display · https://wearables.developer.meta.com/docs/develop/dat/display-overview/
- https://platform.claude.com/docs/en/build-with-claude/structured-outputs/schema-rules · https://platform.claude.com/docs/en/agents-and-tools/tool-use/define-tools · https://www.anthropic.com/engineering/writing-tools-for-agents
- https://arxiv.org/html/2601.15385v1 (VegaChat) · https://arxiv.org/abs/2303.02927 (LIDA) · https://arxiv.org/html/2505.10570v1 (LongFuncEval)
- https://homes.cs.washington.edu/~leibatt/static/papers/CHI2018_cr_battle_02_05_2018.pdf (Beagle)
- https://openai.com/index/how-people-are-using-chatgpt/
