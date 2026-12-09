---
name: lostty-open-terminal
description: Opens a visible Lostty window, or a card beside yours on the canvas, in a folder and starts Claude or Codex there with a directive as its first message. Use when work should go to a new, separate session the owner can see, such as "open a new terminal for this", "start a session in that project", "run this in parallel", "hand this off to a fresh session" or "give this to another agent". Use it instead of background subagents or detached tmux sessions for work the owner should be able to watch. Done when it prints its `opened` line; don't wait for the new session to finish. When Lostty asks whether this terminal can close, use lostty-close-check instead.
---

# Open a Lostty terminal with a directive

The owner wants every new session on their screen, never a hidden subagent or a tmux session with no window.
`lostty +open-terminal` asks the running Lostty for one and hands the agent its first message.

## Steps

1. **Write the directive to a file**, in your scratchpad. Make it self-contained: what to do and why, what's done
   already, where the code is, and what not to touch. The new session has none of your context.
   End the directive with its job: `First run: lostty +job "<Build|Verify|Review|Fix|Test|Research|Docs>"`.
2. **Run the command:**

       "${LOSTTY_BIN:-lostty}" +open-terminal "$PWD" --title <what it's for> --prompt-file <directive file>

   Work in your own worktree: pass your own folder (`$PWD`), and it opens as a new tab in your card.
   Pass another folder only for work in another repo or worktree.

   Options:
   - `--branch <name>`: the work gets a new branch in a worktree of its own (`<repo>/.claude/worktrees/<name>`),
     started from the repo's main branch, with the repo's `.worktreeinclude` files copied in. Lostty removes it
     once its work is in main. Don't make the worktree yourself.
   - `--agent claude|codex|agy|none`: which agent starts (default `claude`); `agy` is Gemini, on Neon unless
     `--model` says otherwise; `none` opens a plain shell.
   - `--title <text>`: the new tab's or card's title, such as `Review: photo upload`, so the owner sees what it's for.
     Give one every time.
   - `--model <model>`: the agent's model, as its `--model` flag takes it.
   - `--permission ask|edits|auto|full`: how freely it acts. Leave it out to use the owner's own settings.

   It prints `opened <session id> <name> pane <pane id>` and a `Next:` line once the terminal is on screen and
   the agent has started. Run from a card on Lostty's canvas: in your own worktree (no `--branch`), it opens as a
   new tab in your card. With `--branch`, or in another folder, it opens as its own card beside yours, in your zone.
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
