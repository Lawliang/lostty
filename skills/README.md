# Lostty skills

Skills that let Claude Code and Codex work with Lostty. Lostty installs them with its agent hooks
(Claude Integration…) into `~/.claude/skills/` and `~/.codex/skills/`, and updates or removes them with the hooks.
It only touches folders named `lostty-*`.

| Skill | What it does |
| --- | --- |
| [lostty-close-check](lostty-close-check/SKILL.md) | Lostty asks it when you close terminals from the canvas, or you ask a terminal whether its work is done: the agent checks for unfinished work and answers `lostty +close-check done`, so Lostty closes the terminal, or replies with what's left. |
| [lostty-open-terminal](lostty-open-terminal/SKILL.md) | Opens a visible Lostty terminal in a folder (`lostty +open-terminal`) and starts Claude or Codex there with a directive, instead of a hidden subagent. |

Each skill is a folder named `lostty-<name>` with a `SKILL.md` and any scripts it runs.
