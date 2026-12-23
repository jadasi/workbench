# Widgets by voice

Home-screen widgets are the glasses' main everyday surface. This document
states what a wearer should be able to say and what should happen, and the
design that follows from it. The gateway (`docs/GATEWAY.md`) implements it.

## What the scenarios require

| Requirement | Because |
|---|---|
| The gateway owns widget contents and saves them | "Mark milk as checked" tomorrow needs today's list. The phone keeps nothing across restarts, so the gateway republishes on every connection |
| Widgets are data (items, numbers, events), not drawings | "Organize by Costco's layout" is a reorder of data. The model never lays out pixels |
| Edits match items by spoken name | The wearer says "eggs", not an id. An ambiguous name is reported, not guessed |
| An edit shows the changed widget | Seeing the list is the confirmation. No chat reply covers it |
| Feeds refresh without a model | A sales number every five minutes should cost nothing and keep working when the model is down |
| Old data says so | A widget that missed two refreshes shows `stale HH:MM` |

The screen gives a widget seven rows of about 28 characters beside the clock.
Everything longer is behind a tap.

## Shopping list and to-dos (`checklist`)

| Say "Hey [agent], …" | Result |
|---|---|
| create a shopping list widget and add milk, eggs, and ham | New widget with three open items, shown full screen for a few seconds |
| mark milk and eggs as checked on the shopping list | Both show ●, and move below open items |
| organize the shopping list by the order I'd find them in Costco | Items reorder in walking order and carry their section (shown in the full view). This is the model's judgment; the gateway only applies it |
| add the stuff for tacos | The model picks the items |
| take ham off the list | Removed |
| clear the checked items | Also in the hold menu |
| what's left on my list? | Short reply, or the full view |

With the ring or a temple: swipe to the widget, tap to open it, swipe to a
row, tap to check it off. Double-tap goes back.

To-dos are the same kind: "add call the accountant to my to-do list", "what
should I do first?", "move the accountant to the top".

## Store dashboard (`stats`)

| Say | Result |
|---|---|
| make me a sales dashboard for the store | Headline number with a trend line, then up to three figures. With a data source configured, it stays current; without one the agent fills it and it goes stale visibly |
| how are we doing compared to yesterday? | Short reply |
| put unfulfilled orders at the top | The metrics reorder |
| tell me if sales pass five thousand | Needs an agent that runs on its own schedule. The gateway does not; Hermes can, using the gateway's tools |

A data source is a command **you** add to `sources.json`; an agent cannot,
because it runs on your computer. `tool/gateway/examples/shopify_stats.dart`
reads today's sales, orders, unfulfilled orders, and a seven-day trend. The
Admin API does not report storefront visitors, so it shows none.

## Day view (`agenda`, `view: day`)

Today as time blocks with a "now" marker, then the next three things.

| Say | Result |
|---|---|
| show my day as time blocks | Creates the widget from the calendar the agent can read |
| block two to four for the design review | The agent edits the calendar (or its own list), then updates the widget |
| what's free this afternoon? | Short reply |
| move my three o'clock to tomorrow | The agent asks with a decision before changing a calendar |

## Upcoming events (`agenda`, `view: upcoming`)

The next five events with day and time.

| Say | Result |
|---|---|
| what's coming up this week? | The widget, or a short reply |
| only show things with other people | The agent filters what it writes |
| remind me when the dentist is | Short reply |

Neither calendar widget reads a calendar by itself. Give the agent a calendar
tool (Hermes and Claude both have integrations), or add a data source that
prints `{"events": [...]}`.

## Anything else

An agent that needs a different shape renders its own document with
`hud_render` (`space: glance` for a widget). The three kinds above exist only
because voice edits need stored data; they are not a limit on what may be
shown.

## Limits

- Eight widgets per server, twenty-four on the phone.
- A list shows six rows on the home screen, then "+N more"; the full view
  holds 32 items.
- A widget refresh lands at most every eight seconds.
- A widget cannot tick, so there is no live countdown. Timers and reminders
  are alerts instead: "set a timer for ten minutes", "remind me to call the
  dentist at three", "cancel the dentist reminder".
- Pictures in widgets are possible through `hud_render` with an `image`
  component, not through these three kinds.
