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
