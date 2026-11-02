# Lostty Beta · Orca

This edition is Core Lostty plus the best parts of Orca, an open-source app
that runs coding agents side by side, adapted to Lostty's canvas.

Go back to Core any time: menu bar → Edition → Core. Your terminals keep
running, and Core's canvas, zones and tickets are untouched; this edition
keeps its own data in `~/Library/Application Support/Lostty/editions/orca/`.

## What it adds

(Filled in as each feature lands.)

### On the phone

- **Needs You or Done.** A terminal waiting on you now says why: "Needs your
  OK" (Claude asks permission), "Has a question", "Failed", or "Done" (it
  finished and waits for your next message). The pills at the top split into
  Needs You and Done, terminals that need you list first, and the 🔔 inbox
  can show only one kind.
- **Quick reply.** Under a waiting terminal there's a reply box. Type and
  send without opening the terminal. Your Mac checks the terminal first, so
  a reply never lands in a permission prompt, a question menu, or a plain
  shell whose Claude has quit. If your Mac can't be reached, the reply isn't
  sent and stays in the box; nothing is sent later behind your back.
- **Yes and No.** When Claude asks permission, the row shows Yes and No once
  the phone has read the prompt on screen. No buttons if it can't find it.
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
  Mac lists them, with where to get each, and shows the pushes it held back
  until then.
