# agy and Codex: live facts

Measured on 2026-11-28 with `agy` 1.5.20 (Homebrew cask `antigravity-cli`)
and `codex-cli` 0.160.1. Later tasks follow this file over the plan's samples.

## Where this differs from the design

- **agy PreToolUse must print nothing.** `{}` and `{"decision":""}` both
  deny the tool ("tool call denied by pre-tool hook"). Empty stdout lets the
  tool run under the normal permission rules. `"allow"` skips the permission
  prompt, so Lostty never prints it.
- **Non-JSON stdout from an agy PreToolUse hook fails the tool call.** The
  hook command must print JSON or nothing, on every path.
- **agy also has `PostInvocation`.** Lostty doesn't need it.
- **The agy transcript path in the payload is `transcript_full.jsonl`.**
  `transcript.jsonl` sits beside it with the same line shape.
- **Neon needs Google AI Pro or Ultra.** A free account lists only Hydrogen
  and Flash, and `--model gemini-4-neon-medium` is rejected.
- **Sign-in on this Mac needs `GODEBUG=tlsmlkem=0 agy`.** Without it the
  OAuth step ends in "token exchange failed". Runs after sign-in work without
  it.

## What stage 1 does with these

- Lostty owns one entry, `lostty`, in agy's hooks file, with four events:
  SessionStart (the zone's brief), PreInvocation (busy on the turn's first
  call, the handoff's directive on later ones), PreToolUse (the tool step,
  printing nothing) and Stop (idle, only when `fullyIdle`).
- `+claude-state` turns agy's input into Claude Code's shape
  (`src/cli/claude/agent_out.zig`) and reads it as before.
- Codex and Gemini get one more line after the zone's brief: they have no
  SendMessage or ListAgents, and ask the owner to pass things on.

## agy hooks.json shape

Global file: `~/.gemini/config/hooks.json` (verified: hooks there fire).
Workspace file: `.agents/hooks.json`. The hook's working directory is the
folder holding `hooks.json`. Commands run through `sh -c`.

The top-level keys are hook names. Lostty owns one, `lostty`:

```json
{
  "lostty": {
    "SessionStart": [{ "command": "…" }],
    "PreInvocation": [{ "command": "…" }],
    "Stop": [{ "command": "…" }],
    "PreToolUse": [{ "matcher": "*", "hooks": [{ "command": "…" }] }],
    "PostToolUse": [{ "matcher": "*", "hooks": [{ "command": "…" }] }]
  }
}
```

SessionStart, PreInvocation, PostInvocation and Stop are flat lists of
handlers. PreToolUse and PostToolUse are groups with `matcher` and `hooks`.
A handler takes `command` and an optional `timeout` in seconds (default 30).
Other names in the file belong to other tools and stay untouched.

There is no trust prompt for hooks. The workspace trust prompt is separate.

## agy payloads

Keys are camelCase. Every event carries the common fields:

```json
{
  "conversationId": "6d1ab153-9688-4ff7-96af-498099ec3728",
  "cwd": "<workspace>",
  "workspacePaths": ["<workspace>"],
  "hookEventName": "PreToolUse",
  "lastUserInput": "Run the shell command: echo hi.",
  "modelName": "gemini-4-neon-low",
  "transcriptPath": "~/.gemini/antigravity-cli/brain/<conversationId>/.system_generated/logs/transcript_full.jsonl",
  "artifactDirectoryPath": "~/.gemini/antigravity-cli/brain/<conversationId>"
}
```

Extra fields per event:

| Event | Extra fields |
| --- | --- |
| SessionStart | none |
| PreInvocation | `invocationNum` (0 on a turn's first model call), `initialNumSteps` |
| PostInvocation | same as PreInvocation |
| PreToolUse | `stepIdx`, `toolCall: {id, name, args}` |
| PostToolUse | `stepIdx`, `toolCall`, `error` when the tool failed (from agy's bundled docs; not captured) |
| Stop | `executionNum`, `terminationReason` (`NO_TOOL_CALL` on a normal end), `fullyIdle`, `continuationActive`, `error` |

A shell command is `toolCall.name == "run_command"` with
`args.CommandLine`. `args.toolSummary` is a short label ("Echo hi").

Order in one turn with one tool: SessionStart, PreInvocation (0),
PreToolUse, PostToolUse, PostInvocation, PreInvocation (1), PostInvocation,
Stop. So PreInvocation fires once per model call, not once per turn:
`invocationNum == 0` marks the turn's start. It resets each turn: in an
interactive session a second prompt's first PreInvocation is 0 again. So
Lostty needs no marker file to tell a turn's first model call from later
ones.

## agy output

- SessionStart `{"injectSteps":[{"systemMessage":{"systemMessage":"…"}}]}`
  reaches the model. It repeated the injected word.
- PreInvocation and PostInvocation take the same `injectSteps`.
- PreToolUse `{"decision":"deny","reason":"…"}` blocks the tool. So does any
  JSON object without a known decision. `{"decision":"ask"}` let the tool run
  under `--dangerously-skip-permissions`.
- PostToolUse and the rest: `{}` is fine.

## agy hook failure

| What the hook does | Result |
| --- | --- |
| SessionStart exits 1 | ignored, session continues |
| PreInvocation prints non-JSON | ignored |
| PreToolUse prints non-JSON | the tool call fails with an unmarshal error; PostToolUse doesn't fire |
| Stop prints non-JSON and exits 2 | ignored |
| Timeout | not tested; default is 30 s |

## agy models output

`agy models` prints `Fetching available models...`, then one
`id<TAB>title` line per model. On Google AI Pro:

```
gemini-4-neon-high	Gemini 4 Neon (High)
gemini-4-neon-xhigh	Gemini 4 Neon (XHigh)
gemini-4-neon-medium	Gemini 4 Neon (Medium)
gemini-4-neon-low	Gemini 4 Neon (Low)
gemini-4-carbon-medium	Gemini 4 Carbon (Medium)
gemini-4-carbon-high	Gemini 4 Carbon (High)
gemini-4-carbon-low	Gemini 4 Carbon (Low)
gemini-4-argon-medium	Gemini 4 Argon (Medium)
gemini-4-argon-high	Gemini 4 Argon (High)
gemini-4-argon-low	Gemini 4 Argon (Low)
gemini-4-hydrogen-high	Gemini 4 Hydrogen (High)
gemini-4-hydrogen-xhigh	Gemini 4 Hydrogen (XHigh)
gemini-4-hydrogen-medium	Gemini 4 Hydrogen (Medium)
gemini-4-hydrogen-low	Gemini 4 Hydrogen (Low)
gemini-pro-orchestrator-neon	Orchestrator (Neon)
gemini-pro-orchestrator	Orchestrator (Carbon)
gemini-pro-orchestrator-argon	Orchestrator (Argon)
gemini-3.8-flash-high	Gemini 3.8 Flash (High)
gemini-3.8-flash-medium	Gemini 3.8 Flash (Medium)
```

Signed out, it prints `Error: Please sign in to view available models.`
An unknown `--model` is rejected before the turn starts.

## agy transcript line shapes

One JSON object per line, snake_case:

```json
{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-29T06:15:53Z","content":"<USER_REQUEST>\n…"}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"…","model":"gemini-4-neon-low","input_tokens":10752,"cache_read_tokens":0,"output_tokens":77,"tool_calls":[{…}]}
{"step_index":2,"source":"MODEL","type":"GENERIC","status":"ERROR","error":"…","created_at":"…","content":"…"}
{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"…","model":"…","content":"the reply text"}
```

The model's reply is the `content` of a `PLANNER_RESPONSE` line.

## agy LOSTTY_SURFACE

Hooks see the pane's environment: `LOSTTY_SURFACE` and `LOSTTY_BIN` were
both set in a hook run from a Lostty pane.

## agy settings

`~/.gemini/antigravity-cli/settings.json` holds `colorScheme` and
`trustedWorkspaces` (a list of folders). A folder not in the list gets a
"Do you trust the contents of this project?" prompt on first launch.

## codex payloads

Keys are snake_case and match Claude Code's. Common fields: `session_id`,
`transcript_path`, `cwd`, `hook_event_name`, `model`, `permission_mode`.
Events after SessionStart also carry `turn_id`.

| Event | Extra fields |
| --- | --- |
| SessionStart | `source` (`startup`) |
| UserPromptSubmit | `prompt` |
| PreToolUse | `tool_name` (`Bash`), `tool_input: {command}`, `tool_use_id` |
| PostToolUse | PreToolUse's fields, plus `tool_response` |
| Stop | `stop_hook_active`, `last_assistant_message` |

`hookSpecificOutput.additionalContext` reached the model from SessionStart,
PreToolUse and PostToolUse: it repeated a different word injected at each.

Hooks run only after the owner trusts them. A new or changed hook shows
"Hooks need review" at the next interactive launch, with "Trust all and
continue". Trust is kept per hook in `config.toml` under `[hooks.state]`,
keyed by file, event and position, with a hash. `codex exec` skips untrusted
hooks silently.
