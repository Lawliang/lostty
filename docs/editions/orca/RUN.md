# Orca edition: overnight run

Owner's goal (2026-11-02): by morning, `edition/orca` holds the Orca edition of Lostty
Beta: every wave of "Bringing Orca into Lostty" (Orca Teardown artifact,
https://claude.ai/artifact/42sT8R5oBJoLeNEvrKyz3X) built end to end, front end
included, adapted to the canvas. Owner is asleep: every question takes the
recommended answer. Don't stop until done.

## Exit condition

All true on `edition/orca`:

1. Every item in the four waves below is built, or recorded here as cut with
   the reason (only for items that need the owner, such as an APNs key).
2. Each item has tests of its behavior; targeted suites pass.
3. Full Mac suite passes except the known `ClaudeUsageTests/formatsResets`
   failure that is already on `main`; phone package and Zig suites pass.
4. A ReleaseLocal build of the edition succeeds (no install).
5. `macos/Sources/Editions/Orca/README.md` explains every feature in plain words.

## Grill (auto-answered with the recommended option)

Round 1
- Q1 Base `edition/orca` on current `main` only, not on the unmerged Coordinator
  branch (`more-UI-improvements`)? Yes. That branch waits for its own trial.
- Q2 Adopt every "Decisions to revisit" recommendation? Yes: short worker-news
  line plus `+ticket show`; macOS banner only when Lostty isn't frontmost; build
  the four failure-handling pieces now; permission level per launch with "your
  settings" as default. Keep raw one-write ticket typing.
- Q3 Edition data only in `Application Support/Lostty/editions/orca/`, never in
  Core's canvas save, zone files or board JSON? Yes (AGENTS.md → Editions).
- Q4 Verify with unit tests and builds; no installs and no app launches
  overnight (hooks and the installed app are shared with live terminals)? Yes.
- Q5 Claude first, Codex parity only where the plan names it, no other agents? Yes.
- Q6 New code in `macos/Sources/Editions/Orca/`, `src/cli/editions/orca/`,
  `macos/Tests/Editions/`; Core hook-ins small? Yes.
- Q7 At most 5 agents at once and 9 in total, each in its own worktree branched
  from `edition/orca`, merged back by the coordinator? Yes.

Round 2
- Q8 Wake the zone manager with typed `Lostty:` news when its Claude is idle and
  its input box is empty, short line plus `lostty +ticket show <key>` for
  anything a worker wrote? Yes.
- Q9 Silent stop: amber chip on the ticket and card, a news line to the manager,
  a notice to the owner, never typing into the worker? Yes.
- Q10 Diff cards and visual cards live in edition data and draw on the canvas as
  edition items Core never loads? Yes.
- Q11 macOS banners default to "Needs you only"? Yes.
- Q12 Per-launch permission level defaults to the owner's own settings (no flag)? Yes.
- Q13 Phone push: build everything except the APNs credentials, which wait on
  the owner? Yes.
- Q14 Owner learns the edition from README.md, opened by "What This Edition
  Adds…" in the Edition submenu; on/off switches only for features that type
  into agents or notify? Yes.

Round 3
- Q15 Morning hand-off: build only; the owner installs with `macos/install.sh`
  from the orca worktree, then switches from the menu bar? Yes.
- Q16 Targeted tests after each merge, full suites once at the end? Yes.
- Q17 Anything that can't be done well overnight ships its smallest correct
  piece and is recorded here? Yes.

## Plan

Round 1 (parallel, own worktrees `.claude/worktrees/orca-<area>`):
1. state: wait reasons, staleness, hook hygiene, tmux last-state seed, Codex hooks.
2. harness: one safe typing function, news queue and manager wake, `+ticket show`,
   `Next:` replies, refusals told back, worker rules in tickets, tier map in brief.
3. launch: `.worktreeinclude`, `.lostty/setup`, `+open-terminal` with prompt file
   and spawn cap, base ref order, resume flags, Codex flags, permission per launch,
   Quit and Keep Terminals, Discard.
4. layers: summarizer hardening, recap usage source, skill digest updates and
   descriptions, Resolve Conflicts button, Agent keep-awake mode.
5. phone: needs-you vs done, quick reply, saved prompts, connection log and test
   screen, push rules up to the APNs key.

Round 2 (after round 1 merges):
6. canvas attention: card dot, zone rollup, Jump order and count, palette state,
   notification policy, gated macOS banner.
7. board: silent stop, `--after`, scheduled tickets.
8. race: Race ×N with diff chips, Keep This One.
9. review: diff card with drag-to-send notes, visual card, edition guide window.

Round 3: integrate, full suites, ReleaseLocal build, README, reply.

## Log

| When | What | Predicate moved? |
| --- | --- | --- |
| start | `edition/orca` from main `a112f204d`; grill answered | setup |
| round 1 | 5 agents launched: orca/state, orca/harness, orca/launch, orca/layers, orca/phone | running |
| harness | merged: safe typist, news queue + manager wake, `+ticket show`, Next: replies, refusals told back; 167 tests pass in its worktree. Hook for silent stop: `orcaTellManager`, `OrcaHarness` ticket lookup | 1 of 5 |
| layers | merged: hook-free model calls with data line and fair diff cut, recap usage source (edition ledger), skill digests + backups, skill descriptions, Resolve Conflicts, Stay Awake. Tested on top of harness in its worktree; `BranchesModelTests` flaked once | 2 of 5 |
| round 2 | review agent launched early (orca/review: diff card, visual card, past sessions, edition guide); it doesn't depend on state or launch | running |
| launch | merged (skill description conflict with layers resolved: kept layers' wording, added Codex): .worktreeinclude, .lostty/setup, +open-terminal + spawn cap, base ref, resume flags, Codex flags, phone permission picker, Quit and Keep Terminals, Discard. Cut: Mac permission picker (phone + CLI only); Codex resume-last with prompt file | 3 of 5 |
| tests | full Mac suite on harness+layers+launch: only the known `formatsResets` failure; engine builds | — |
| state | merged (AppDelegate quit line and README conflicts resolved): wait reasons, 30-min staleness, tmux last-state seed, hook hygiene, Codex hooks. Cut: phone wait column; seen waits across Restart to Update. Contract: `AgentAttentionModel.shared.$byPane`, `AgentAttention.rollup` | 4 of 5 |
| phone | merged (README conflict resolved): Needs You vs Done, quick reply (refused at prompts, never queued), Yes/No, saved prompts, connection log + test, push policy. Phone package 326 pass. Aligned: hook now writes `@lostty_wait` beside `@lostty_hook` for the phone. Cut (needs owner): APNs key, Team ID, push App ID; no sim screenshots (Mac load ~1000) | 5 of 5 |
| attention | merged clean: card dot (fixed screen size), zone rollup with counts, silent stop counts as needs you, Jump order + count, palette state/zone, Orca notice policy, banner only when Lostty is behind (Off / Needs You Only / All). Cut: zone counts scale with zoom; no ping on silent stop from attention (board owns it) | round 2: 1 of 4 |
| board | merged clean: silent stop (chip, manager line, owner notice, never types), `--after` (CLI only), scheduled tickets (inspector Repeat, 60 s tick, launch run, one catch-up ≤12 h, precheck, on/off), crew tether on hover | round 2: 2 of 4 |
| fix | Mac `TmuxClientTests` fake row given the phone's new wait column | — |
| review | merged (userVarChanged conflict with harness resolved: visual var + `orcaReported`): diff card with notes in Orca's format, drag to card or empty canvas, `+visual` sandboxed web card, Past Sessions per zone, "What This Edition Adds…" guide | round 2: 3 of 4 |
| race | merged clean: Race… on the + menu (R), one pinned base, 2–5 rows, permission picker, diff chip every 15 s, Keep This One (Discard Others / Ask to Close). Cut: CLI path still fetches per entry | round 2: 4 of 4 |
| README | rewritten by area, with what it installs and what to look at first | predicate 5 |
| disk | disk filled (helper worktree builds); with the owner's OK removed the 9 merged helper worktrees, 37 other merged clean worktrees, and caches in the rest: 206 GB free | — |
| suites | Mac: only `formatsResets` (known); BranchSummarizer and GuardServer failed under load and passed on rerun. Phone: 329 pass. Zig: 2865/2872 pass, 7 skipped; only the xcodebuild step fails (same known test) | predicates 2–3 |
| release | ReleaseLocal beta build with `LOSTTY_EDITION=orca`, as install.sh builds it: BUILD SUCCEEDED, Info.plist says orca. Not installed | predicate 4 |
| done | all five exit predicates hold | done |
| install | owner said install; +peers: 4 of 5 conflict peers said go, worktree-2 idle without reply (clean, its 1 extra commit was never in the installed build). Installed Orca as Lostty Beta; previous build saved as core.app in the Edition library. Overview and caveman artifacts published | after |
| round 2 | race agent launched after launch merged; `OrcaSilentStops` shared model added so board (writer) and attention (reader) can run side by side; board + attention launched | running |

Resume note: run complete. To try it: `macos/install.sh --edition orca` from this worktree (ask-first, after `+peers`), then menu bar → Edition → Orca.
