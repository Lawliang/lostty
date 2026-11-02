# Lostty Beta · Orca

This edition is Core Lostty plus the best parts of Orca, an open-source app
that runs coding agents side by side, adapted to Lostty's canvas.

Go back to Core any time: menu bar → Edition → Core. Your terminals keep
running, and Core's canvas, zones and tickets are untouched; this edition
keeps its own data in `~/Library/Application Support/Lostty/editions/orca/`.

## What it adds

**Agents hear what happened.** When a ticket goes to review or gets blocked,
Lostty types a one-line note into the manager's terminal once it's free, and
the manager reads the details with `lostty +ticket show`. If an agent reports
a ticket wrong, Lostty tells it why. Tickets go in more carefully: Lostty
checks the text before pressing Return, makes sure the agent started, and puts
the ticket back in line if not. Every ticket reminds agents to report
honestly, not start other work, and ask you in the terminal.

**Safer background helpers.** Lostty's own little Claude jobs (branch
summaries, notes, tab titles) ignore every hook, treat what they read as data,
and a huge file can no longer crowd the rest out of a branch summary.

**Honest usage split.** The usage line shows what Lostty's own share went to:
notes, tab titles, branch summaries.

**Skills update themselves, gently.** If you never changed a Lostty skill, it
updates quietly. If you did, Lostty leaves it and tells you in Claude
Integration. Anything it must remove is saved first.

**Resolve conflicts.** When a merge or rebase stops on conflicts, the Branches
panel says so, and one button asks that worktree's Claude to finish it
carefully, never throwing work away.

**Stay awake while agents work.** One menu item keeps the Mac from sleeping
only while an agent is busy.
