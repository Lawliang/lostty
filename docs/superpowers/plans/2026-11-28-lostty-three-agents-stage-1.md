# Codex and Gemini terminals, stage 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Codex card and a Gemini card (Gemini 4 Neon through `agy`) show busy, idle and tool steps, start with the zone brief, and appear by name in other agents' "Other agents in this zone" line. No messaging yet.

**Architecture:** `agy` joins `claude` and `codex` in every agent enum. `+claude-state` learns `--agent=`, and a per-agent writer formats hook output. Codex gets Claude's full event set; agy gets its own event map. Codex and Gemini names come from a small Lostty registry, one file per pane, that the zone code reads next to Claude's session files.

**Tech Stack:** Zig (`src/cli`), Swift (Mac app `macos/Sources`, shared phone package `macos/LosttyRemote`), bash (`skills/lostty-open-terminal`).

**Spec:** `docs/superpowers/specs/2026-11-28-lostty-three-agents-design.md`, sections 1, 2, 3, 7 and "Checks the builder runs first". Sections 4, 5, 6 (messages, post office, sleep) are out of scope.

## Global Constraints

- Shown name is **Gemini**; the enum case, `--agent` value and command are `agy`.
- Default model `gemini-4-neon-medium`; fallback list `gemini-4-neon-low|medium|high|xhigh`.
- Claude's behavior must not change. An old `LOSTTY_CLAUDE` report with no `kind` field is read the old way.
- The new hooks do not depend on `guard.json` `enabled`. Never turn coordination on.
- Hook commands always `exit 0`; any failure in `+claude-state` exits 0 silently. agy hook stdout is JSON only.
- Codex hook groups: one group per event, appended after the owner's groups, state group before guard group, same order on every install.
- Lostty never installs `agy` and never touches the owner's agy `title` command (the title-command hook in spec §2 is deferred to stage 3, where wake needs it).
- Config files are backed up to `<file>.lostty-backup` before the first write, written through `.lostty-tmp` and rename, mode kept.
- Registry files: `~/Library/Application Support/Lostty/agents/<PANE>.json`.
- Tests: targeted runs only while building (`zig build test -Dtest-filter=…`, `macos/skins-test.sh <Suite>`, `cd macos/LosttyRemote && swift test --filter …`). Full suites once, before the merge.
- Commit titles: `lostty: agents: <what is now true>`, ending with `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.
- Ask the owner before launching a Debug Lostty. Keep every prompt sent to Codex or agy to a few words; the owner pays per turn. Drive a Debug app through tmux, never keystrokes.
- Deviation from the spec: the report's agent kind goes in a new field **`kind`**, because `agent` already carries the subagent (`protocol.zig` `Detail.agent`).

## Review Focus

1. `agy` not installed or `~/.gemini` missing: install skips Gemini without an error; the phone picker row is disabled with "Install Antigravity CLI". (Tasks 5, 8)
2. A Codex or agy hook payload with fields missing or renamed in a newer release: the hook exits 0 and prints nothing rather than breaking the agent's turn. (Task 3)
3. Two Codex terminals in one tmux session name space: the second gets `<session>-codex2`, never the same name. (Task 6)
4. A registry file left by a crashed pane: a reader skips an entry whose pane no longer exists, and the app deletes it at launch. (Tasks 6, 9)
5. The owner already has hooks in `~/.codex/hooks.json` or `~/.gemini/config/hooks.json`: theirs stay first and untouched, and a second install changes nothing. (Tasks 4, 5)

---

### Task 1: Record the live facts (needs the owner signed in to `agy`)

**Files:**
- Create: `docs/superpowers/specs/2026-11-28-agy-codex-live-facts.md`

**Interfaces:**
- Produces: the facts file, with these headed sections that later tasks cite: `agy hooks.json shape`, `agy payloads` (one JSON sample per event: SessionStart, PreInvocation, PreToolUse, PostToolUse, Stop), `agy output` (does `injectSteps` text reach the model; does `decision: "deny"` block), `agy hook failure` (timeout, non-zero exit, non-JSON stdout), `agy models output`, `agy transcript line shapes`, `agy LOSTTY_SURFACE` (is the env var visible to hooks), `codex payloads` (SessionStart, PreToolUse, PostToolUse samples and whether `additionalContext` reaches the model at each).

- [ ] **Step 1:** In a scratch folder, write a throwaway hook script that appends its stdin and `env | grep LOSTTY` to a scratch log and prints `{}`. Point a scratch copy of agy's hooks file at it for all five events, and Codex's for the three events (back up any real file first, restore after).
- [ ] **Step 2:** Run one tiny turn in each (`agy -p "run: echo hi"`, `codex exec "run: echo hi"`), inside a Lostty pane so `LOSTTY_SURFACE` is set. Capture `agy models`. Read one agy transcript at `~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript.jsonl`.
- [ ] **Step 3:** Try the outputs: a SessionStart hook that injects the word `PINEAPPLE` and a prompt "what word were you given?"; a PreToolUse deny. One turn each.
- [ ] **Step 4:** Write the facts file. Where a fact differs from the spec's "Facts that shape it", say so at the top; later tasks follow the facts file over this plan's samples.
- [ ] **Step 5:** Restore the real hook files, delete the scratch ones, commit the facts file.

### Task 2: `agy` is an agent, and `+claude-state` knows which agent called it

**Files:**
- Modify: `src/cli/claude/hooks.zig:25` (`Agent`), `src/cli/guard/wire.zig:11`, `src/cli/guard.zig:46`, `src/cli/claude/protocol.zig` (args, `Detail`, `encodeJson`), `src/cli/claude_state.zig` (`run`)

**Interfaces:**
- Produces:
  - `hooks.Agent = enum { claude, codex, agy }`; `wire.Agent` stays `{ claude, codex }` (no guard for Gemini in this project) and `guard.agentFromArgs` is unchanged.
  - `protocol.agentFromArgs(argv: []const []const u8) hooks.Agent`: reads `--agent=<name>` anywhere after `+claude-state`; missing or unknown gives `.claude`.
  - `protocol.Detail.kind: ?hooks.Agent = null`; `encodeJson` writes `"kind":"codex"` or `"kind":"agy"`, and writes nothing for `.claude` or null.

- [ ] **Step 1: Failing tests** in `protocol.zig`: `"claude protocol: agentFromArgs"` (`+claude-state busy --agent=codex` → `.codex`; `--agent=agy` → `.agy`; none → `.claude`; `--agent=bogus` → `.claude`) and `"claude protocol: encodeSequence carries the agent kind"` (codex → JSON contains `"kind":"codex"`; claude → no `kind` key). Add `.agy` to the loops in the `hooks.zig` tests only where Task 5 says; here just make every `switch (agent)` compile with an `.agy` arm that returns the Codex value.
- [ ] **Step 2:** `zig build test -Dtest-filter="claude protocol"` fails on the two new tests.
- [ ] **Step 3:** Implement. In `claude_state.run`, read the agent once and set `detail.kind` on every report.
- [ ] **Step 4:** Tests pass; `zig build -Demit-macos-app=false` builds.
- [ ] **Step 5:** Commit.

### Task 3: A writer per agent for hook output

**Files:**
- Create: `src/cli/claude/agent_out.zig`
- Modify: `src/cli/claude_state.zig` (every `speak.output`/`speakTexts`/`deny` call goes through the writer), `src/cli/claude/speak.zig` (the Claude JSON stays here, called by the writer)

**Interfaces:**
- Consumes: `hooks.Agent`, `speak.output`, `wire.claudeJson`.
- Produces:
  - `agent_out.context(alloc, agent: hooks.Agent, event: []const u8, text: []const u8) ![]const u8`. Claude and Codex: `{"hookSpecificOutput":{"hookEventName":event,"additionalContext":text}}`. agy: `{"injectSteps":[{"systemMessage":text}]}` (shape per the facts file).
  - `agent_out.deny(alloc, agent, reason: []const u8) ![]const u8`. Claude and Codex: the existing `permissionDecision: "deny"` JSON. agy: `{"decision":"deny","reason":reason}`.
  - `agent_out.empty(agent) []const u8`: `""` for Claude and Codex, `"{}"` for agy (agy needs JSON on stdout even with nothing to say).
  - `agent_out.Input`: `fn sessionId(agent, json) ?[]const u8`, `fn toolName(agent, json) ?[]const u8`, `fn source(agent, json) ?[]const u8` read `session_id`/`tool_name`/`source` for Claude and Codex, and `conversationId`/`toolCall.name`/the facts file's start-source field for agy. Each returns null on a missing or wrongly typed field.

- [ ] **Step 1: Failing tests** `"agent out: …"`: the three `context` shapes byte for byte; the three `deny` shapes; `empty`; `Input` on one real payload per agent copied from the facts file; `Input` on `{}` and on `{"toolCall":7}` returns null (Review Focus 2).
- [ ] **Step 2:** Run `zig build test -Dtest-filter="agent out"`; fails.
- [ ] **Step 3:** Implement and route `claude_state.zig` through it. `run` prints `agent_out.empty(agent)` on every path that printed nothing before.
- [ ] **Step 4:** `agent out`, `claude speak`, `claude state`, `claude zone` filters pass.
- [ ] **Step 5:** Commit.

### Task 4: Codex gets the brief, tool steps and done

**Files:**
- Modify: `src/cli/claude/hooks.zig` (`codex_events`, `command`, group order), `src/cli/claude_hooks.zig` tests, `macos/Sources/Features/Notifications/HookNotifications.swift` (trust message)

**Interfaces:**
- Produces:
  - `codex_events`: SessionStart→start, UserPromptSubmit→busy, PreToolUse→tool, PostToolUse→done, Stop→idle, in that order.
  - `hooks.command(alloc, agent, event)`: the state command ends `+claude-state {state} --agent={agent}` for codex and agy; Claude's string is byte-identical to today's (so existing Claude installs still read as `.installed`).
  - With coordination on, Codex's PreToolUse array ends `[…owner's…, state group, guard group]`.
  - `HookNotifications.codexTrustMessage` used whenever a Codex install changed the file, not only with coordination on; text: "Codex asks you to approve Lostty's hooks once: run /hooks in Codex."

- [ ] **Step 1: Failing tests:** update `"codex hooks: install adds only the busy and idle events"` to the five events and exact command strings; add `"codex hooks: the state group comes before the guard group"`, `"codex hooks: a two-event install is partial and gets replaced"`, `"codex hooks: the owner's groups stay first and a second install changes nothing"` (Review Focus 5), and `"claude hooks: the state command is unchanged"` pinning today's exact Claude string. Swift: `HookNotificationsTests` case for the trust message with coordination off.
- [ ] **Step 2:** Run the `codex hooks` and `claude hooks` filters and `macos/skins-test.sh HookNotificationsTests`; the new ones fail.
- [ ] **Step 3:** Implement. In `claude_state.run`, `.done` for Codex skips the ListAgents note (Codex has no ListAgents) and `.tool` skips `holdMessage`.
- [ ] **Step 4:** Tests pass.
- [ ] **Step 5:** Commit.

### Task 5: agy hooks and skills install

**Files:**
- Modify: `src/cli/claude/hooks.zig` (`agy_events`, `eventsFor`, layout), `src/cli/claude_hooks.zig` (`run` targets, `parseArgs` test), `src/cli/claude_state.zig` (agy states)
- Create: `src/cli/claude/agy_turn.zig`

**Interfaces:**
- Consumes: facts file `agy hooks.json shape`; `agent_out`.
- Produces:
  - `agy_events`: SessionStart→start, PreInvocation→busy, PreToolUse→tool, Stop→idle. There is no separate `done` hook: `+claude-state busy --agent=agy` decides.
  - Target: `~/.gemini/config/hooks.json`, skills `~/.gemini/config/skills`, included when `--agent=agy` or when no `--agent` and `~/.gemini` exists. Output prefix `agy:`.
  - `agy_turn.firstCall(dir: std.fs.Dir, pane: []const u8) bool`: true when `<PANE>.agy-turn` did not exist, and creates it. `agy_turn.end(dir, pane) void` deletes it. The marker lives in the handoff panes folder beside the other pane files.
  - In `run` for agy: `.busy` with `firstCall` true reports `busy`; false behaves as `.done` (takes `.say`, no report). `.idle` runs only when the Stop payload's `fullyIdle` is true, and calls `agy_turn.end`. `.start` writes the brief through `agent_out.context`.

- [ ] **Step 1: Failing tests:** `"agy hooks: install writes its four events"` (exact commands, in the facts file's layout), `"agy hooks: the owner's hooks stay first and a second install changes nothing"`, `"claude hooks file: agy is skipped when ~/.gemini is missing"` (Review Focus 1), `"claude hooks file: parseArgs reads --agent=agy"` (and `--agent=gemini` still null), `"agy turn: the first call after a stop is busy, later calls are not"`, `"agy turn: a stop that is not fully idle keeps the turn open"`.
- [ ] **Step 2:** Run `-Dtest-filter="agy"` and `"claude hooks file"`; fail.
- [ ] **Step 3:** Implement. If the facts file shows agy's layout differs from Claude's `{"hooks":{Event:[groups]}}`, add a layout switch in `install`/`strip`/`status` rather than a second code path per function.
- [ ] **Step 4:** Tests pass. By hand: `zig-out/bin/lostty +claude-hooks preview --agent=agy` prints the four events.
- [ ] **Step 5:** Commit.

### Task 6: Codex and Gemini have names

**Files:**
- Create: `src/cli/claude/registry.zig`
- Modify: `src/cli/claude/zone.zig` (`Agent`, `Peer`, `othersLine`, `listAgentsNote`), `src/cli/claude_state.zig` (`agents`, `.start`)

**Interfaces:**
- Produces:
  - `registry.Entry = struct { agent: hooks.Agent, name: []const u8, sessionId: ?[]const u8, tmux: ?[]const u8, cwd: ?[]const u8, pane: []const u8 }`, stored as JSON with those keys.
  - `registry.dir(alloc, home) ![]const u8` → `<home>/Library/Application Support/Lostty/agents`.
  - `registry.pickName(session: []const u8, agent: hooks.Agent, taken: []const []const u8) ![]const u8`: `<session>-codex` or `<session>-gemini`; if taken, `…-codex2`, `…-codex3`, … With no tmux session the base is the cwd's last path part.
  - `registry.write(alloc, dir, entry) !void` (tmp then rename; rewriting the same pane keeps its name), `registry.readAll(alloc, dir) []const Entry` (skips unreadable files).
  - `zone.Agent` gains `kind: hooks.Agent = .claude`; `zone.Peer` gains `kind`. `othersLine` prints a non-Claude peer as `wt-4-codex (Codex)` or `wt-4-codex (Codex, tickets panel)`, and `wt-6-gemini (Gemini…)`; Claude peers print as today.
  - `claude_state.agents()` returns Claude's session rows plus registry entries.
  - On `.start` for codex and agy, `run` writes the pane's entry before building the brief.
  - The brief for codex and agy replaces the sentence "To tell another agent something, use SendMessage." with "Messaging other agents from here comes later; for now ask the owner to pass things on." This is done in the hook from the agent kind, not in the app's zone file.

- [ ] **Step 1: Failing tests** `"agent registry: …"`: pickName (free, taken once, taken twice, no tmux session; Review Focus 3); write then readAll round trip; rewrite keeps the name; readAll skips a non-JSON file. `"claude zone: the brief names another agent's kind"`; `"claude zone: Claude peers print as before"`; `"claude zone: a Codex brief does not offer SendMessage"`.
- [ ] **Step 2:** Run `-Dtest-filter="agent registry"` and `"claude zone"`; fail.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Tests pass.
- [ ] **Step 5:** Commit.

### Task 7: The Mac app knows three agents

**Files:**
- Modify: `macos/Sources/Features/Notifications/LosttyNotifications.swift` (`HookAgent`), `macos/Sources/Features/Guard/GuardHookWatch.swift` (`hooksFile`), `macos/Sources/Features/Claude/ClaudeMessage.swift` (`agentKind`), `macos/Sources/Features/Canvas/CanvasCloseCheck.swift`, `macos/Sources/Features/Guard/GuardWire.swift` (`agentName`), `macos/Sources/Features/Notifications/HookNotifications.swift`, plus every `switch` the compiler flags
- Test: `macos/Tests/Claude/ClaudeRuntimeTests.swift`, `macos/Tests/Notifications/LosttyNotificationsTests.swift`, `macos/Tests/Guard/GuardHookWatchTests.swift`

**Interfaces:**
- Produces:
  - `HookAgent` gains `case agy`; `title` "Gemini"; `configDirectory` ".gemini"; new `hooksPath` = `.claude/settings.json`, `.codex/hooks.json`, `.gemini/config/hooks.json` (replaces `configDirectory + hooksFile` at the watcher and trust-check sites); new `skillsFolder` = `.claude/skills`, `.codex/skills`, `.gemini/config/skills`.
  - `ClaudeMessage.agentKind(_:)`: a `kind` of "codex" or "agy" wins; otherwise today's rules.
  - `CanvasCloseCheck.prompt(for: .agy)` = "Use the lostty-close-check skill."; the skill check uses `skillsFolder`.
  - `HookNotifications.missing` text for `.agy`: "the card's busy, idle and tool steps".
  - Sleep stays Claude-only (`PaneSleep.swift:83` unchanged).

- [ ] **Step 1: Failing tests:** `theAgentKindFromAMessage` gains `{"v":1,"state":"busy","kind":"agy"}` → `.agy`, `{"v":1,"state":"tool","kind":"codex"}` → `.codex`, and a no-`kind` tool report → `.claude`; `HookAgent.agy.hooksPath` and `skillsFolder`; the watcher watches `~/.gemini/config/hooks.json` only when `~/.gemini` exists.
- [ ] **Step 2:** `macos/skins-test.sh ClaudeRuntimeTests` (and the other two) fail.
- [ ] **Step 3:** Implement; fix each flagged `switch` with the Codex behavior unless listed above.
- [ ] **Step 4:** The three suites pass; `macos/build.nu` builds.
- [ ] **Step 5:** Commit.

### Task 8: Gemini in the phone's new-terminal picker

**Files:**
- Modify: `macos/LosttyRemote/Sources/LosttyRemote/NewTerminal.swift` (`TerminalAgent`, `agentModelsCommand`, `parseAgentModels`), `macos/Sources/App/iOS/NewTerminalSheet.swift` (symbol, disabled row)
- Test: `macos/LosttyRemote/Tests/LosttyRemoteTests/NewTerminalTests.swift`

**Interfaces:**
- Produces:
  - `TerminalAgent` gains `case agy`: `command` "agy", `name` "Gemini", `modelFlag` "--model", `fallbackModels` the four Neon ids with names "Neon Low/Medium/High/XHigh", options `resume: ["--continue"]` and `skipApprovals: ["--dangerously-skip-permissions"]`.
  - `agentModelsCommand(.agy)`: prints the single line `missing` when `command -v agy` fails, else the output of `agy models`.
  - `parseAgentModels(_:for: .agy) -> (models: [AgentModel], defaultID: String?)`: parses the facts file's `agy models output`; default is `gemini-4-neon-medium` when listed, else the first; `missing` gives an empty list and a new `TerminalAgent.Availability.notInstalled`.
  - Sheet: symbol "sparkle"; when not installed the Gemini row is disabled with the caption "Install Antigravity CLI".
  - The stored raw value is "agy", so `AgentChoice` and `NewTerminalRequest` coding need no migration.

- [ ] **Step 1: Failing tests:** `eachAgentRoundTripsWithItsCommand` loops `[.claude, .codex, .agy, nil]`; `geminiStartsOnNeonWithItsOptions` (`agy --continue --dangerously-skip-permissions --model gemini-4-neon-medium`); `geminiModelsParse` on the facts file's sample; `geminiNotInstalled` on `missing` (Review Focus 1).
- [ ] **Step 2:** `cd macos/LosttyRemote && swift test --filter NewTerminalTests` fails.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Passes; the iOS target builds.
- [ ] **Step 5:** Commit.

### Task 9: Names, transcripts and restore in the Mac app

**Files:**
- Create: `macos/Sources/Features/Claude/AgentRegistry.swift`
- Modify: `macos/Sources/Features/Canvas/CanvasController.swift` (`readAgentNames`), `macos/Sources/Features/Observer/TranscriptLocation.swift`, `macos/Sources/Features/Observer/ConversationReader.swift`, `macos/Sources/Features/SessionRestore/LastSession.swift`
- Test: `macos/Tests/Canvas/AgentRegistryTests.swift`, `macos/Tests/Observer/TranscriptLocationTests.swift`, `macos/Tests/Observer/ConversationReaderTests.swift`, `macos/Tests/SessionRestore/LastSessionTests.swift`

**Interfaces:**
- Consumes: the registry file format from Task 6.
- Produces:
  - `AgentRegistry.folder: URL`; `AgentRegistry.names(_ files: [Data]) -> [String: String]` (tmux session → name); `AgentRegistry.remove(pane: UUID)`; `AgentRegistry.sweep(livePanes: Set<UUID>)` deleting entries for panes that no longer exist (Review Focus 4).
  - `readAgentNames()` merges `ClaudeSessionNames.read()` with `AgentRegistry` names; Claude wins a clash.
  - The app calls `remove(pane:)` when a pane's agent reports `exit` or the pane closes, and `sweep` once at launch.
  - `TranscriptAgent` gains `case agy` with root `~/.gemini/antigravity-cli/brain`; `allowed` accepts `…/brain/<id>/.system_generated/logs/transcript.jsonl`.
  - `ConversationReader.agyEntry(_:)` per the facts file's line shapes.
  - `PaneConversation.from(transcript:)`: under `/.gemini/antigravity-cli/brain/` the id is the folder name after `brain/`; `resumeCommand` for "agy" is `agy --conversation <id>` plus ` --model <m>` when known.
  - Claude-only features stay Claude-only (`GoldDrop`, `UsageLedger`, `RecapTitles`, `TerminalNotices`).

- [ ] **Step 1: Failing tests:** names from two registry files; sweep deletes only dead panes; the agy transcript path is allowed and a sibling path outside `logs/` is not; `agyEntry` on two lines from the facts file; `PaneConversation` from an agy path and its resume command.
- [ ] **Step 2:** Run the four suites; fail.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Pass.
- [ ] **Step 5:** Commit.

### Task 10: Starting Codex or Gemini from the Mac

**Files:**
- Modify: `macos/Sources/Features/Canvas/AgentRecipe.swift` (`commandLine`, front-matter `agent:`), `skills/lostty-open-terminal/open-lostty.sh`, `skills/lostty-open-terminal/SKILL.md`
- Test: `macos/Tests/Canvas/AgentRecipeTests.swift`

**Interfaces:**
- Produces:
  - A recipe's `agent:` accepts `gemini` as well as `agy`. Gemini command line: `agy --model <model or gemini-4-neon-medium> -i "$(cat '<file>')"`. Built-in recipes stay Claude-only.
  - `open-lostty.sh --agent claude|codex|gemini|none`: `codex "$(cat '<file>')"`, `agy --model gemini-4-neon-medium -i "$(cat '<file>')"`. The default agent is the sender's own: `codex` when `$CODEX_HOME` or a Codex parent is detected per the facts file, `gemini` likewise, else `claude`.
  - SKILL.md names the three skill folders and the `--agent` values.

- [ ] **Step 1: Failing tests:** `AgentRecipeTests`: a recipe with `agent: gemini` and no model gives the Neon command line; with `model: gemini-4-neon-high` uses it. Shell: `bash -n open-lostty.sh`, and a dry run (`LOSTTY_DRY_RUN=1`, added in this task, prints the start command instead of sending the request) for each `--agent` value.
- [ ] **Step 2:** Run; fail.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Pass.
- [ ] **Step 5:** Commit.

### Task 11: Prove it on a real build

**Files:**
- Modify: `docs/superpowers/specs/2026-11-28-lostty-three-agents-design.md` (mark stage 1 done, record the `kind` field and the deferred title command)

- [ ] **Step 1:** Ask the owner before launching. Build Debug with its own bundle ID; run its `lostty +claude-hooks install` (this rewrites the real `~/.codex/hooks.json` and `~/.gemini/config/hooks.json`; say so when asking). Approve Codex's hooks once in `/hooks` (the owner does this).
- [ ] **Step 2:** In one zone, through tmux: a Claude card, a Codex card (`codex`), a Gemini card (`agy --model gemini-4-neon-medium`). Send each of the two a prompt of a few words that runs one shell command.
- [ ] **Step 3:** Check and screenshot: each card goes busy, shows the tool step, goes idle; each agent's first reply shows it read the zone brief (ask "which zone are you in?"); `~/Library/Application Support/Lostty/agents/` has two entries; a new Claude card's brief lists `…-codex (Codex)` and `…-gemini (Gemini)`.
- [ ] **Step 4:** Close the two cards; their registry files are gone. Quit the Debug app by pid.
- [ ] **Step 5:** Run the full suites once (`zig build test`, `macos/build.nu --action test`, `cd macos/LosttyRemote && swift test`). Re-run `BranchesModelTests` or `NotesFolderTests` once if they fail. Update the spec, commit. Merging to `main` waits for the owner's word and `lostty +peers`.
