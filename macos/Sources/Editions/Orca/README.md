# Lostty Beta · Orca

This edition is Core Lostty plus the best parts of Orca, an open-source app
that runs coding agents side by side, adapted to Lostty's canvas.

Go back to Core any time: menu bar → Edition → Core. Your terminals keep
running, and Core's canvas, zones and tickets are untouched; this edition
keeps its own data in `~/Library/Application Support/Lostty/editions/orca/`.

## What it adds

### Seeing what needs you

- **Zone counts.** Zone labels count their agents: "1 needs
  permission · 2 need you · 3 working". A project label counts its features.
- **It says why it waits.** When a terminal stops for you, it says "Needs
  your OK" (Claude asks to run something), "Has a question", "Failed" (an
  error ended its turn) or "Ready for response".
- **Jump in order.** Jump goes to permission requests first, then failures,
  then the longest wait, and its button shows how many. The command palette
  shows each card's state and zone.
- **A quiet light dims.** If a terminal's light keeps running with no news
  for 30 minutes, it dims and says "no update in 34m". It is never shown as
  done just because it went quiet.
- **Fewer, clearer pings.** Notices say "needs permission", "finished" or
  "failed". You get none for a stop you caused, and ticket agents ping only
  for review or blocked.
- **Banners when you're away.** When Lostty isn't the front app, a macOS
  banner tells you, and clicking it opens the card. Choose Off, Needs You
  Only (the default) or All in the menu bar menu.
- **Nothing is lost while Lostty is closed.** What Claude does while Lostty
  is quit or restarting is kept with the terminal, and Lostty picks it up
  when it opens again.
- **Only real Claude sessions light a terminal.** Claude background jobs, and
  Cursor, Grok or Devin borrowing Claude's settings, no longer do. Codex
  terminals show what Codex is doing, and stop their light at once when you
  press Esc.

### Tickets and managers

- **Agents hear what happened.** When a ticket goes to review or gets
  blocked, Lostty types a one-line note into the manager's terminal once
  it's free, and the manager reads the details with `lostty +ticket show`.
  If an agent reports a ticket wrong, Lostty tells it why.
- **Tickets go in carefully.** Lostty checks the text before pressing
  Return, makes sure the agent started, and puts the ticket back in line if
  not. Every ticket reminds agents to report honestly, not start other work,
  and ask you in the terminal.
- **Stopped without a word.** If a ticket's agent finishes without saying
  the ticket is ready or blocked, the ticket gets an orange "Stopped" chip
  and the card counts as needing you. Its manager is told and you get a
  notice. Lostty never types into the agent for you.
- **One ticket after another.** A manager can add a ticket that waits for
  another one: `lostty +ticket add Login "Logout button" --after TB-6`. The
  ticket shows "after TB-6" and starts only once TB-6 is done.
- **Repeating tickets.** Give a ticket a Repeat (hourly, daily, weekdays or
  weekly) in its inspector and a fresh copy joins its feature's board on
  schedule. An optional check command can skip a run. If your Mac was
  asleep, only the latest missed run happens, and only within 12 hours.
  Turn this off in the board's settings.
- **See the crew.** Point at a manager's card, or a card working one of its
  tickets, and thin lines link them, colored by the ticket's state.

### Starting and racing agents

- **Race agents.** + → Race… sends one prompt to 2 to 5 agents. Each works
  on its own copy of the latest code, side by side in a new zone. Each card
  shows how many lines it added and removed. Right-click the best one and
  choose Keep This One; Lostty asks before throwing the others away.
- **New worktrees are ready at once.** A new worktree gets the build files
  it needs right away and starts from the latest main. A repo can add a
  `.lostty/setup` script; each new card runs it before the agent starts,
  where you can see it.
- **Pick the agent.** A new card (⌘T, ⌘N) asks which agent starts in it:
  1 Claude, 2 Codex, 3 Gemini. Return is Claude, Esc is just a shell.
- **Agents start fast, behind a splash.** The agent you pick starts before
  your shell's startup files (`.zprofile`, `.zshrc`), which often take over
  a second, using the PATH your last terminal had. Until it's ready, the
  terminal shows the Lostty wordmark with a band of light running through
  it. The splash lifts when the agent says it started, when you press a
  key, or after 5 seconds. Your shell starts as usual once the agent quits.
  Agents that open agents (`lostty +open-terminal`) start the same way.
  The first terminal after an install starts the agent at the prompt, as
  before, while Lostty learns your PATH.
- **Agents can open agents.** An agent can open another agent's card beside
  its own (Claude, Codex or Gemini), with a first message and a title
  (`--title`). The new card shows its branch from the start. Cards opened that way can't open more, so
  it never snowballs.
- **Helpers share their royal's card.** When an agent opens a helper in
  its own worktree, the helper doesn't get a card of its own: it joins the
  royal's card. The card's title bar becomes a stack of rows, one per
  terminal: the royal (crown) on top, then each helper (wool cap) in the
  order it opened. Each row shows the agent's logo, its job (Feature,
  Build, Verify…), its title and its session name. An agent names its job
  with `lostty +job "Build"`: the royal when it starts, each helper as its
  first step, as the open-terminal skill tells it. The job only labels the
  row; it changes nothing the agent may do. Click a row to show that
  terminal; the card shows one at a time. The row under the pointer and
  the row being shown are tinted. A chevron at the header's right end
  folds the rows into one row of tabs (Tab Mode), and unfolds them again
  (Thread Mode); the card remembers its mode across restarts. A card too
  short for its rows shows tabs. Tabs that don't fit scroll sideways.
  Whichever terminal gets the keyboard (a closed helper's neighbour, a
  split key) is the one shown, and when a card stops being a stack every
  terminal shows again. A helper opened with `--branch` (its own worktree)
  still gets its own card.
- **Smoke on a working tab.** While a terminal's Claude works, wisps of
  ASCII smoke drift across its row or title bar. Under the words they stay
  in a low band, so the words stay readable; past the words they rise to
  full height, then fade out a little further on. A thin line along the
  bottom glows with them. The smoke takes the color of the card's zone.
  When the work ends, no new wisps start and the last ones drift out. It
  replaces the light that traced the card's edge, which is switched off
  in code (`TraceStyle.deprecated`).
- **A bottom bar you arrange.** A card's bottom bar is as tall as a tab
  and holds modules in two lanes, one from each edge. It starts with the
  usage ring (upper arc: what's left of the 5-hour limit; lower arc: the
  week; hover either half to read it; each tab shows the plan of the
  agent running in it: Claude's from its status line, Codex's sent by its
  hook at each turn's end, Gemini's asked of `agy usage` every two minutes
  while a Gemini tab shows), the model (click to switch) and
  the prompt wand (click to sharpen prompts). Click the empty middle of
  the bar to edit it: every module shows a red X to remove it, and the
  ones the bar lacks (context window, CPU, RAM) drop down as pills under
  the card. Drag a pill into either lane to add it, drag a module to
  reorder it or move it across, or drag it off the card to remove it.
  Escape or a click elsewhere ends the edit. When the lanes meet, each
  scrolls. Your bar is the same on every card, saved in
  `editions/orca/bar.json`. Design: `design-handoff/quiet-precision/`.
  The card follows the design too: a 1pt #38333E edge outside the tabs
  and bar, 12pt corners, the terminal at 12.5pt on #121212, inset 12pt
  at the sides and 16pt at the top.
- **Royal and peasant cards.** A card you opened (⌘T, ⌘N, a new card)
  wears a jewelled gold crown, tipped so it hangs on its top-right corner:
  it's royal. A card another terminal opened (or a race) wears a
  peasant's brown wool cap the same way: it's a peasant, and can't open
  more. Hover the badge to read which.
  In the Quiet Precision look the corner badge goes: every card's header
  is a row like a stack's (logo, job, crown or cap, name, then title),
  so a lone card looks the same as one with helpers.
  A plain shell (no Claude, Codex or Gemini running) has no bottom bar;
  on its own in a card, its header slims to a strip with its folder, which
  you still drag the card by. The tabs and bar come back when an agent
  starts.
- **Change a card's tier.** Right-click a card's title bar. A peasant
  has Make Royal: its line goes and it can open terminals again (handy
  when its royal was closed). A royal has Make Peasant…: the cards it
  opened are let go and become royal, then you click the royal card it
  will serve (Esc cancels).
- **Who works for whom.** A thin line runs from the side of each royal
  card that faces a card it opened, in the colour of the royal card's
  zone, fading toward the helper. It stays faint until you click into
  the royal card or one of its helpers; then it lights up and a short
  pulse runs along it. It follows a card while you drag it.
- **Active card border.** The card you're in has a thin off-white ring
  just outside it. It and the zones' edges stay one fine line wide at
  every zoom, while you pinch too.
- **Continue keeps settings.** Continue brings agents back with the same
  model and permissions they started with. Codex started by Lostty doesn't
  stall on update or paste prompts.
- **Quit and Keep Terminals.** Quits Lostty but leaves your agents running;
  the next launch puts every card back. A menu setting makes ⌘Q do this too.
- **Discard.** Deletes a worktree you don't want, after asking first.

### Reviewing what agents did

- **Review changes.** Right-click a card's title bar and choose Review
  Changes. A card opens beside it with everything that agent changed. Click
  + on any line to leave a note, then drag the notes chip onto any agent's
  card to send them, or onto empty canvas to start a new Claude with them.
  Notes stay until an agent has them.
- **See what agents make.** An agent can show you a chart or page in a card
  beside it (`lostty +visual <file>`). The page can't reach the internet.
  Each terminal keeps one such card: its next page opens there as a tab,
  and showing a page again reloads its tab, so nothing goes stale.
  Right-click a tab to close it.
- **Past sessions.** Right-click a zone to see its folder's earlier Claude
  conversations and resume one.
- **Resolve conflicts.** When a merge or rebase stops on conflicts, the
  Branches panel says so, and one button asks that worktree's Claude to
  finish it carefully, never throwing work away.

### Behind the scenes

- **Safer background helpers.** Lostty's own little Claude jobs (branch
  summaries, notes, tab titles) ignore every hook, treat what they read as
  data, and a huge file can no longer crowd the rest out of a branch summary.
- **Honest usage split.** The usage line shows what Lostty's own share went
  to: notes, tab titles, branch summaries.
- **Skills update themselves, gently.** If you never changed a Lostty skill,
  it updates quietly. If you did, Lostty leaves it and tells you in Claude
  Integration. Anything it must remove is saved first.
- **Stay awake while agents work.** One menu item keeps the Mac from
  sleeping only while an agent is busy.

### On the phone

- **Needs You or Done.** A terminal waiting on you now says why: "Needs your
  OK", "Has a question", "Failed", or "Done" (it finished and waits for your
  next message). The pills at the top split into Needs You and Done,
  terminals that need you list first, and the 🔔 inbox can show only one
  kind.
- **Quick reply.** Under a waiting terminal there's a reply box. Type and
  send without opening the terminal. Your Mac checks the terminal first, so
  a reply never lands in a permission prompt, a question menu, or a plain
  shell whose Claude has quit. If your Mac can't be reached, the reply isn't
  sent and stays in the box; nothing is sent later behind your back.
- **Yes and No.** When Claude asks permission, the row shows Yes and No once
  the phone has read the prompt on screen. No buttons if it can't find it.
- **Choose how freely a new agent acts.** When you start a terminal from the
  phone, you pick how much the new agent may do on its own, or leave your
  usual settings.
- **Saved prompts.** "continue", "run the tests" and "/compact" to start.
  The speech bubble on the terminal's key row types one (you press Send),
  and the reply box offers them too. Change the list in Settings → Saved
  Prompts.
- **Connection log.** Settings → Connection Log shows the last 50 times the
  phone reached your Mac or couldn't, and why, with a Test Connection
  button.
- **Push (almost).** Your Mac can push a banner to the phone when a terminal
  needs you or finishes, with no server in between. It pushes only when
  you've been away from the Mac for 2 minutes (you can change that), never
  for a terminal you have open on the phone, at most once a minute per
  terminal, and a note you read anywhere takes its banner away. Tapping the
  banner opens that terminal. It needs three things only you can make in
  your Apple developer account: an APNs key, your Team ID, and an App ID for
  the phone app with push turned on. Phone Access → Push to iPhone on the
  Mac lists them, with where to get each.

### Gemini (from Core)

- Gemini terminals (the Antigravity CLI, `agy`) show when Gemini works, its
  steps and when it's done, and get the zone's brief. New Gemini terminals
  start on Neon. Resume keeps Gemini's model and permission flags, and the
  new-terminal permission levels map to Gemini's modes.
- Codex now also gets the zone's brief and the handoff's notes after a tool
  step.

## What it installs

- **Hooks.** Claude's PermissionRequest (it prints nothing, so it never
  answers for you), StopFailure and PostCompact; Codex's SessionStart,
  PreToolUse and Interrupt. Connect again once from the "isn't connected"
  bubble, and Codex asks you to trust its new hooks once.
- **Skills.** The two Lostty skills (open-terminal and close-check) with
  clearer descriptions; open-terminal now uses `lostty +open-terminal`.
- **Commands for agents.** `lostty +ticket show <key>`,
  `lostty +ticket add … --after <key>`, `lostty +open-terminal`,
  `lostty +visual <file>`.

## Not checked on screen yet

Everything here is covered by tests, but the edition was built overnight
without launching the app. The first time you use it, look at: the zone
counts, the Race sheet, the diff card's drag, the crew lines, and
the Repeat row.
