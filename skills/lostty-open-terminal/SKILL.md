---
name: lostty-open-terminal
description: Use when work should go to a new, separate Claude or Codex session the owner can see, for example another project, a parallel task, or a handoff to a fresh session. Opens a visible Lostty terminal in a folder and starts the agent there with the directive as its first message. Use it instead of background subagents or detached tmux sessions for work the owner should be able to watch.
---

# Open a Lostty terminal with a directive

The owner wants every new session on their screen, never a hidden subagent or a tmux session with no window.
`lostty +open-terminal` asks the running Lostty for one and hands the agent its first message.

## Steps

1. **Write the directive to a file**, in your scratchpad. Make it self-contained: what to do and why, what's done
   already, where the code is, and what not to touch. The new session has none of your context.
2. **Run the command:**

       "${LOSTTY_BIN:-lostty}" +open-terminal <folder> --prompt-file <directive file>

   Options:
   - `--branch <name>`: the work gets a new branch in a worktree of its own (`<repo>/.claude/worktrees/<name>`),
     started from the repo's main branch, with the repo's `.worktreeinclude` files copied in. Lostty removes it
     once its work is in main. Don't make the worktree yourself.
   - `--agent claude|codex|none`: which agent starts (default `claude`); `none` opens a plain shell.
   - `--model <model>`: the agent's model, as its `--model` flag takes it.
   - `--permission ask|edits|auto|full`: how freely it acts. Leave it out to use the owner's own settings.

   It prints `opened <session id> <name> pane <pane id>` and a `Next:` line once the terminal is on screen and
   the agent has started. Run from a card on Lostty's canvas, the new terminal opens as a card beside yours, in
   your zone.
3. **Tell the owner** a terminal opened, its folder, and what you asked it to do. To check on it later, read it:
   `tmux -L lostty capture-pane -p -t '<session id>'`.

## When it fails

It exits 1 and says why.

- **"This terminal was opened by another one"**: a terminal opened this way can't open more. Do the work in
  your own terminal.
- **"Lostty didn't answer"**: Lostty isn't running, or is stuck. Tell the owner, and give them the directive to
  paste into a terminal they open themselves. Don't fall back to a background agent.
- **Another refusal** (the branch exists, the folder is gone): fix what it names, or tell the owner.

## Don't

- Don't start a detached tmux session or a background subagent for work the owner should see.
- Don't type into a terminal you didn't open with this command.
