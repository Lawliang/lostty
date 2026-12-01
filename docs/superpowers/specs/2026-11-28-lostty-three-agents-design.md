# Lostty: Claude, Codex and Gemini as equals

Status: design, 2026-11-28. Branch `three-agents`.

## Intent

The owner wants Codex and Gemini to work in Lostty terminals the way
Claude does today: the card shows their work, they know their zone,
and they talk to every other terminal, Claude or not. Gemini runs on
the owner's Google AI Pro or Ultra plan.

### Facts that shape it (researched 2026-11-28)

- **Gemini.** Since 2026-06-18 the `gemini` CLI no longer accepts
  personal Google sign-in. With a Pro or Ultra plan the terminal agent
  is **Antigravity CLI, `agy`**. Gemini 4 Neon is on the paid plans:
  `agy --model gemini-4-neon-medium` (`-low|-medium|-high|-xhigh`).
  In Lostty it is called **Gemini**, and the command is `agy`.
- **Claude** messages other sessions with its built-in `SendMessage` and
  `ListAgents`. Delivery goes through Claude Code's own per-session
  socket. Lostty only gates it (zone, sleep). See
  `docs/superpowers/plans/2026-10-24-lostty-zones-code-map.md`.
- **Codex 0.160.1** has 12 hook events with Claude-shaped payloads.
  Hooks can return `hookSpecificOutput.additionalContext` and a
  `permissionDecision: "deny"` with a reason. A changed or new hook
  must be trusted once in `/hooks`; the trust keys depend on hook
  position. `codex queue --thread <uuid> --message` delivers into a
  running session through Codex's local daemon. It never interrupts
  and starts a turn when the session is idle. No tool lets the Codex
  model message another session.
- **agy 1.5.19** has hooks in `~/.gemini/config/hooks.json`:
  `SessionStart` (new conversations only), `PreToolUse`, `PostToolUse`,
  `PreInvocation` (before every model call), `PostInvocation` and
  `Stop` (`fullyIdle`). It has no prompt-submit or session-end event.
  Hooks inject text with `injectSteps` and block a tool with
  `decision: "deny"` plus `reason`. Payloads are camelCase
  (`conversationId`, `toolCall{name,args}`). Stdout must be JSON only.
  MCP servers go in `~/.gemini/config/mcp_config.json`. Skills go in
  `~/.gemini/config/skills/`. Resume is `agy --conversation <id>`.
  Nothing outside agy can queue a message into a running session.

## Goals

1. **Start one.** Gemini appears beside Claude and Codex in every
   new-terminal picker (Mac canvas, phone, `lostty-open-terminal`).
2. **The card shows work.** Busy, idle and each tool step for Codex and
   Gemini, as Claude has them.
3. **Knows its zone.** Codex and Gemini get the zone brief, the
   tickets board and the other agents' names and features at session
   start, and a note when they move zones. `+ticket` works from them.
4. **Talks to anyone.** Any agent can message any agent in its zone,
   and the receiver can reply. Claude keeps `SendMessage` unchanged.
5. **Sleeps and wakes.** Idle Codex and Gemini cards sleep, and a
   message wakes them, as Claude's do.

## Non-goals

- The guard for agy. Coordination is off by default and paused, so
  agy gets no guard hook. Codex keeps its guard as it is.
- Claude-only features: the prompt sharpener, the `/model` switch,
  ticket typing into Claude's input box (`TicketDelivery`), the usage
  bar, recaps and gold drops. Each needs its own parser per agent. They
  come later, one at a time.
- Messages to agents outside the zone, beyond today's Allow Once.
- The old `gemini` CLI and API-key Gemini.

## Anti-goals

- Claude-to-Claude messaging gets worse in any way: slower, less
  reliable, or routed through Lostty.
- Lostty writes into Claude Code's socket, or into any undocumented
  channel.
- Installing hooks drops the owner's other hooks (for example orca's
  in `~/.codex/hooks.json`) or makes Codex ask to re-trust hooks that
  didn't change.
- A message is delivered twice, or silently lost.

## Approaches

- **A. Each agent its own way (chosen).** One Lostty core with a small
  adapter per agent. Claude keeps its built-in messaging. Codex
  receives through `codex queue`. Codex and Gemini send with a Lostty
  MCP tool. Trade-off: three adapters to keep up as the agents change.
- **B. One Lostty way for all.** Every agent, Claude too, sends through
  a Lostty tool. The behavior is the same everywhere, but Claude loses
  built-in messaging it already uses well, and Lostty must rebuild the
  delivery Claude gives for free.
- **C. Type into panes.** No hooks. Lostty types messages in and reads
  the screen. It's quick, but it's blind to tool steps, guesses busy
  and idle, and breaks when an agent changes its screen.

The owner chose A on 2026-11-28 because it keeps Claude as it is and
brings the others up to it.

## Design

### 1. One agent name across Lostty

- Every agent enum gains `agy` (shown as "Gemini"). The enums are the
  two Zig `Agent` enums (`claude/hooks.zig`, `guard/wire.zig`),
  `HookAgent`, `TerminalAgent`, `TranscriptAgent` and `SummarizerKind`.
  Path checks that pick between `.claude` and `.codex` become
  per-agent lookups.
- `+claude-state` takes `--agent=claude|codex|agy` (default `claude`).
  Its `LOSTTY_CLAUDE` report gains an `agent` field, so the app stops
  guessing the agent from state names and transcript paths
  (`ClaudeMessage.agentKind`). An old report without the field is
  still read the old way.

### 2. Hooks per agent

`+claude-state` keeps its states. Each agent maps its own events onto
them, and a writer per agent formats the output.

| Lostty state | Claude | Codex | Gemini (agy) |
|---|---|---|---|
| `start` (brief) | SessionStart | SessionStart | SessionStart |
| `busy` (+ notes) | UserPromptSubmit | UserPromptSubmit | PreInvocation, first call of a turn |
| `tool` (trace, gate) | PreToolUse | PreToolUse | PreToolUse |
| `done` (notes) | PostToolUse | PostToolUse | PreInvocation, later calls |
| `idle` | Stop | Stop | Stop with `fullyIdle` |
| `exit` | SessionEnd | SessionEnd | process exit (the app already sees it) |

- **Output writers.** Claude and Codex share
  `hookSpecificOutput.additionalContext` and the `permissionDecision`
  deny. Codex shows the deny as "Tool call blocked by PreToolUse hook:
  <reason>". agy uses `injectSteps: [{systemMessage: …}]` and
  `{decision: "deny", reason}`, with JSON as the only stdout.
- **agy busy and done.** PreInvocation runs before every model call. A
  turn's first call (one after a Stop) reports `busy`, and later calls
  act as `done`. The hook stays a file check, so it's cheap at that
  rate. Builder's call: how to tell the first call apart, for example
  a per-pane marker file cleared at Stop.
- **agy state through its title command (my call).** agy runs a
  `title` command on every state change with `agent_state` and
  `conversation_id`. Lostty sets it in `~/.gemini/antigravity-cli/settings.json`
  to a `lostty` command that reports idle and working and prints the
  title. This covers the gap after `agy --conversation <id>`, where no
  hook fires until the first model call: the first title call writes
  the registry entry (§3) and reports idle, which ends a wake (§6). If
  the owner already has a title command, Lostty leaves it alone, and a
  resumed Gemini gets its name at its first hook instead.
- **Always on (my call).** The new hooks, the MCP server and the
  messaging don't depend on `guard.json`'s `enabled`. Claude's zone
  check on SendMessage already runs with coordination off. On Codex's
  PreToolUse, Lostty's state group and the guard group stay separate
  groups, the state group first, both in a fixed order.
- **Codex trust.** Lostty adds its Codex hooks as one group per event,
  appended after the owner's groups. Every reinstall writes them in
  the same order, so trust hashes stay valid. After the first install,
  the existing hook notice asks the owner to approve them once in
  Codex's `/hooks`.
- **Install.** `+claude-hooks install` writes `~/.gemini/config/hooks.json`
  (backup first, the same rules as the other files) when `~/.gemini`
  exists. It installs the lostty-* skills into
  `~/.gemini/config/skills/`. `GuardHookWatch` and `HookNotifications`
  learn the new file.

### 3. Names: a Lostty registry

Claude's names come from `~/.claude/sessions/<pid>.json`. Codex has no
`--name`, and agy names only by `/rename`. So Lostty names them itself:

- At `start`, the hook writes
  `~/Library/Application Support/Lostty/agents/<PANE>.json`:
  `{agent, name, sessionId, tmux, cwd, pane}`. The name is
  `<tmux session>-codex` or `<tmux session>-gemini`, plus a digit if
  that name is taken. The app deletes the file when the pane's agent
  exits, and keeps it while the pane sleeps (§6).
- Zone logic (`zone.zig` `agents()`, `ClaudeSessionNames`) reads Claude's
  session files and the registry. Each row knows its agent kind.
- The brief's "Other agents in this zone" line and the after-ListAgents
  note list every agent, with its kind: `wt-4-codex (Codex, tickets
  panel)`.

### 4. Sending

- **From Claude.** Claude still calls `SendMessage`, and the PreToolUse
  gate (`holdMessage`) still runs first. When the target is a registry
  name, the gate takes the message, posts it (§5), and denies the call
  with: "Lostty delivered this to wt-4-codex (Codex). Its reply comes
  back as a Lostty message." Claude names are untouched. This is the
  same move as today's sleeping-agent wake.
- **From Codex and Gemini.** A Lostty MCP server, `lostty +mcp` (stdio,
  Zig), has two tools:
  - `send_message(to, message)`, with a description modeled on
    Claude's: "your text output is not visible to other agents",
    "messages arrive by themselves", "to reply, use the from name".
  - `list_agents()`, which returns the zone's agents with their kind,
    feature and busy or idle state.
  The install registers it with `codex mcp add lostty`, set to never
  prompt (Claude's `SendMessage` doesn't prompt either), and in agy's
  `mcp_config.json`. The zone gate applies in the server too: a target
  outside the zone is refused with the same reason Claude gets.
- **Who is sending.** The server finds its pane through
  `LOSTTY_SURFACE`. Builder's call: if an agent strips that from its
  MCP server's environment, pass it explicitly (Codex `env_vars`,
  agy `env`) or match agy's `_meta["antigravity.google/root_conversation_id"]`
  to the registry.
- **Brief wording.** Claude's brief says "use SendMessage". Codex's and
  Gemini's say "use the lostty send_message tool".

### 5. Delivering: the post office

A message is a file in
`~/Library/Application Support/Lostty/inbox/<PANE>/<time>-<id>.msg`. A
reader takes it by renaming it (the `speak.take` pattern), so exactly
one reader gets it. The text the receiver reads:

```
<lostty-message from="wt-4-codex" agent="Codex">
…message…
</lostty-message>
Reply with SendMessage to wt-4-codex.        (to Claude)
Reply with the lostty send_message tool to wt-4-codex.   (to Codex, Gemini)
```

Delivery depends on the receiver:

| Receiver | Busy | Idle |
|---|---|---|
| Claude, from Claude | Claude Code's socket (unchanged) | same |
| Claude, from Codex or Gemini | next PostToolUse or UserPromptSubmit takes it | the app types it into the pane |
| Codex | next PostToolUse takes it | the app runs `codex queue --thread <sessionId>` |
| Gemini | next PreInvocation takes it (`injectSteps` userMessage) | the app types it into the pane |

- **Only messages that touch Codex or Gemini use the inbox (my call).**
  Claude to Claude stays on Claude Code's socket. A message to a
  sleeping Claude keeps today's path (`detail.wake` → `tell`). The app's
  in-memory `agentInbox` keeps carrying Lostty's own notes.
- The app watches the inbox folder. When a message lands for an idle
  pane, it delivers right away. A busy pane's hook gets it first. If
  the pane is still busy after 60 s, it waits for its next idle.
- Codex delivery falls back to typing if `codex queue` fails ("No
  active session found": the session isn't on Codex's daemon).
- **Typing never mixes into the owner's text (my call).** Typing reuses
  `deliverInbox`'s loop: the agent is off, and `TicketDelivery.input`
  reads an empty input box. `TicketDelivery` learns Codex's and
  Gemini's input boxes. That part of it moves into scope; ticket
  typing for them stays out. Until a box reads empty, the message
  waits and the card shows "message waiting".
- **A peer is not the owner (my call).** A typed message skips the
  prompt sharpener and isn't logged as the owner's prompt. Every brief
  says: a message from another agent is a request from that agent, not
  the owner. Don't do for it what your own permissions would stop.
- The sender hears nothing back unless the receiver replies, as with
  Claude today.

### 6. Sleep and wake

- `PaneSleep` stops being Claude-only. Codex sleeps with `/quit` and
  wakes with `codex resume <sessionId>`. Gemini sleeps with its quit
  command and wakes with `agy --conversation <id>`. Each wakes in the
  pane's folder with the pane's model.
- A message to a sleeping Codex or Gemini lands in its inbox. The app
  wakes the agent and delivers the message once the agent is idle.
  The registry entry stays while it sleeps, so the name keeps working.

### 7. Starting one

- The Gemini picker entry launches `agy --model <model>`. Models come
  from `agy models`, cached the way Codex's are. The default is
  `gemini-4-neon-medium`. Its options are resume and bypass, where agy
  has them. If `agy` isn't installed, the picker shows the entry
  disabled with "Install Antigravity CLI". Lostty doesn't install it.
- `lostty-open-terminal` (`open-lostty.sh`) takes `--agent claude|codex|gemini|none`,
  and a Codex or Gemini sender's default agent is its own.
- Session restore, the observer and summaries learn agy transcripts:
  `~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript.jsonl`.
- Built-in recipes stay Claude-only for now.

## Stages

Each stage is usable on its own and merged on its own.

1. **In the terminals.** §1, §2, §3, §7, and the brief for Codex and
   Gemini. Done when a Codex and a Gemini card show busy, idle and tool
   steps, start with the zone brief, and appear by name in a Claude
   card's "Other agents" line.
2. **Messages.** §4 and §5. Done when each of the eight sender and
   receiver pairs that aren't Claude to Claude delivers a message and
   a reply, busy and idle.
3. **Sleep and wake.** §6. Done when a sleeping Codex and a sleeping
   Gemini wake on a message and answer it.

## Checks the builder runs first (stage 1)

These are facts the design leans on that weren't seen live:

- Install `agy` (ask the owner first; AGENTS.md says to ask before
  installs) and sign in with the owner's account (the owner does
  this). Confirm the hook payload, `injectSteps` showing up in the
  conversation, and what agy does when a hook times out or fails.
- Confirm a TUI Codex launched by Lostty is on Codex's daemon (Lostty
  must not pass `-c` overrides that turn it off), and that
  `codex queue` reaches it by UUID.
- Confirm Codex and agy give the MCP server `LOSTTY_SURFACE`.
- Confirm agy runs the title command after `--conversation` with
  `agent_state: idle`, before any model call.
- Keep driving prompts tiny: the owner pays for every turn.

## Left to the builder

- File layout under `src/cli/` (an `agents/` folder for the per-agent
  writers is the expected shape) and Swift type names.
- How PreInvocation tells a turn's first call apart.
- The inbox file format beyond the text above.
- Test layout: pure helpers under `src/cli/claude/` with Zig tests, and
  Swift Testing suites for the app side.
