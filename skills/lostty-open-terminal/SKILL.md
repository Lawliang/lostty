---
name: lostty-open-terminal
description: Opens a visible Lostty window, or a card beside yours on the canvas, in a folder and starts Claude there with a directive as its first message. Use when work should go to a new, separate session the owner can see, such as "open a new terminal for this", "start a session in that project", "run this in parallel", "hand this off to a fresh session" or "give this to another agent". Use it instead of background subagents or detached tmux sessions for work the owner should be able to watch. Done when the script prints its window line; don't wait for the new session to finish. When Lostty asks whether this terminal can close, use lostty-close-check instead.
---

# Open a Lostty terminal with a directive

The owner wants every new session in a window on their screen, never a hidden subagent or a tmux session with no
window. This skill opens one and hands it its first message.

## Steps

1. **Pick the folder.** Use the project's folder or worktree. If the work needs its own branch, make the worktree
   first (`git worktree add <repo>/.claude/worktrees/<name> -b <name>`), and never switch the branch of a folder
   another session uses.
2. **Write the directive to a file**, in your scratchpad. Make it self-contained: what to do and why, what's done
   already, where the code is, and what not to touch. The new session has none of your context.
3. **Run the script** in this skill's folder (`~/.claude/skills/lostty-open-terminal/`, or
   `~/.codex/skills/lostty-open-terminal/` under Codex):

       ~/.claude/skills/lostty-open-terminal/open-lostty.sh <folder> <directive file>

   It prints `window: <session id> <name>` once a window shows the session and Claude has started with the
   directive. Run from a card on Lostty's canvas, the new terminal opens as a card beside yours, in your zone
   (which grows to hold it), instead of in a window of its own. `--agent none` opens the window and prints
   the directive instead of starting Claude.
4. **Tell the owner** a window opened, its folder, and what you asked it to do. To check on it later, read it:
   `tmux -L lostty capture-pane -p -t '<session id>'`.

## When it fails

- **Exit 3, more than one Lostty running** (often a Debug build from a Lostty worktree): both copies would open
  windows. Ask the owner, or the session that owns the extra copy, to quit it, then retry.
- **Exit 4, no window appeared:** the script has already killed any hidden session it made. Tell the owner, and
  give them the directive to paste into a terminal they open themselves. Don't fall back to a background agent.
- **"Lostty didn't answer the request":** that's fine; the script opens the folder with Lostty instead. It happens
  when Lostty's new-window requests are stuck; a Lostty restart clears it.

## Don't

- Don't start a detached tmux session or a background subagent for work the owner should see.
- Don't type into a window you didn't open with this script.
