# Lostty Beta · Orca

This edition is Core Lostty plus the best parts of Orca, an open-source app
that runs coding agents side by side, adapted to Lostty's canvas.

Go back to Core any time: menu bar → Edition → Core. Your terminals keep
running, and Core's canvas, zones and tickets are untouched; this edition
keeps its own data in `~/Library/Application Support/Lostty/editions/orca/`.

## What it adds

### Knowing what agents are doing

- **It says why it waits.** When a terminal stops for you, the overlay
  now says "Needs your OK" (Claude asks to run something), "Has a
  question", "Failed" (an error ended its turn) or "Ready for response".
  The pop-up notice says "Failed" or "Ready" the same way.
- **A light never goes stale silently.** If a terminal's light keeps
  running with no news from Claude for 30 minutes, the light dims and the
  corner says "no update in 34m". It is never shown as done just because
  it went quiet.
- **Nothing is lost while Lostty is closed.** What Claude does while
  Lostty is quit or restarting is kept with the terminal, and Lostty picks
  it up when it opens again.
- **Only real Claude sessions light a terminal.** Claude background jobs,
  and Cursor, Grok or Devin borrowing Claude's settings, no longer do.
- **Codex says more.** Codex terminals now show what Codex is doing, and
  stop their light at once when you press Esc.

Hooks this adds (Connect again from the "isn't connected" bubble once):
Claude's PermissionRequest (prints nothing, so it never answers for you),
StopFailure and PostCompact; Codex's SessionStart, PreToolUse and
Interrupt. Codex asks you to trust its new hooks once.
