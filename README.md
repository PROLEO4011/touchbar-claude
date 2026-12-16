# Touchbar Claude

A little Claude guy on your MacBook Touch Bar that shows what Claude Code is doing!

## What it shows

#### Ready
<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 11 59 PM" src="https://github.com/user-attachments/assets/058f16f5-76c1-4f45-9292-b77e7c42cda8" />

#### Building
<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 12 16 PM" src="https://github.com/user-attachments/assets/f3cc5c26-6fd3-4e77-859f-e0691de239e5" />

#### Needs you
<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 14 10 PM" src="https://github.com/user-attachments/assets/0b59dc49-53f1-4e6f-96f6-c5e7075de15d" />

#### Done
<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 12 22 PM" src="https://github.com/user-attachments/assets/a2861c89-4eed-4410-bb4d-6cda91e292b5" /><img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 12 19 PM" src="https://github.com/user-attachments/assets/7c75d239-2dea-45ea-bd3e-bbdf167442d4" />

## Tap

- **Tap** the mascot to jump back to your Claude session.
- **Tap ⓘ** (right end, next to the Control Strip) for the info strip: model, context, limits, cost, project, branch, then today's stats. **Swipe** it to scroll; tap ✕ to close.
- **Double-tap** the mascot for its tricks.

<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 14 20 PM" src="https://github.com/user-attachments/assets/3831dce5-7ea0-47c0-8e76-859f89dd1ff4" />

## Extras

- **Mirrors your split view:** when the Claude app's window is split, the bar shows one lane per pane, in the same order and with the same session names as the app (up to three, then `+N`). A session that isn't on screen only gets a lane while it needs you. Without a split view, every running session gets a lane. A lane glows when its session needs you. Tap a lane to jump to that session; tap its ⓘ key for that session's details. Sessions on your Windows PC (Remote Control) get lanes too once it's connected, marked with a small computer icon; see below. (The split view is read from the Claude app's own settings, so a future app update could change how this works.)
- **Allow / Deny on the bar:** when Claude asks permission, the bar shows the command with **Deny** (tap) and **Allow** (hold for a second until it fills, so a stray touch can't approve). Claude Code's own dialog still works, so you can answer in either place. Turn it off in the menu: *Allow / Deny on Touch Bar*.
- **A look per tool:** hammering for edits, a laptop and terminal for commands, a page for reading, a magnifier for searching, a globe for the web, conducting for subagents, a wrench for MCP tools, thought bubbles while thinking. Shell commands get the look of what they run (`cat` reads, `grep` and `ls` search, `curl` goes to the web, `cp` and `make` hammer), and a tool that finishes in a split second stays up for a moment so you can see it.
- **Subagent buddies:** mini Claudes hammer alongside while subagents run.
- **Waiting on background work:** when Claude's turn ends while subagents, background commands or Monitors it started are still running (on the Mac or the PC), the session shows "Waiting on 2 subagents · 3m" ("Waiting · 2 agents" on a lane) instead of done, with its buddies still busy. The finish, chime and confetti wait until Claude comes back to the results and wraps up for real. A background command still going after an hour (like a dev server) no longer counts.
- **Compacting:** the mascot gets squeezed by a press.
- **Ouch:** a flinch, a red `!` and "Ouch! … failed" when a tool fails.
- **Tired:** sweat drops from 60% of the context, droopy eyes and a "context 86%" note from 80%. Context counts toward the point where Claude Code compacts: 400k on 1M-window models (all current ones), the whole window on older 200k ones. The info strip shows the same percentage.
- **Naps:** after 10 minutes with nothing happening it dozes off (`Zzz`).
- **Finishes vary:** confetti and flag, fireworks, or a dance. Tasks over 5 minutes get the big one.
- **Sounds:** a ping when a session needs you (again after 2 minutes), a chime when a task of 20 s or more finishes. Toggle in the menu.
- **Not checked yet:** a session that finishes while you're in another app keeps an orange dot and "Not checked · 5m" until you look at it in the Claude app. The Control Strip mascot gets a dot too.
- **Questions and next steps on the bar:** when a session asks you something, or ends its turn with a question and buttons, its lane glows with the question. Tap the lane: its info strip starts with the question, a key per answer (Claude's suggestion in orange) and Claude's summary. With Touchbar Claude Assist switched on (see below), tapping a key presses that same button in the Claude app; otherwise the app comes forward on that session. Questions say whether to pick one or several, and a long question glides along so all of it can be read.
- **Task progress:** when Claude works through a task list (the Claude app's task list, or Claude Code's to-dos and tasks), its lane shows the step it's on, like `3/7 · Run the tests · 4m`, with a thin progress line underneath that fills as steps are done. With a single session the whole bar shows *Step 3 of 7: …*. The info strip starts with the current step and the next one. A long step gets the room before the time does. PC sessions show it too, from the tool updates the PC already sends (no new setup needed).
- **Hold to stop:** a working session's info strip starts with a *Hold to stop* key (needs Touchbar Claude Assist).
- **Offline and quiet:** PC lanes say when Tailscale is off or the PC is offline instead of showing a stale state, and a session that's been "working" with no activity for 10 minutes says *Quiet 12m*.
- **Info strip:** one swipeable page with the session (model, context, 5-hour and week limits, cost, project, branch, time) and today (prompts, time Claude worked, tasks done and the longest, tool calls, failures, sessions). It scrolls with momentum and bounces at the ends, and shows a scroll indicator and faded edges where there's more.

- **Accessibility:** VoiceOver reads what the bar shows, and slides and fades switch off with Reduce Motion.
- **Tricks:** double-tap the mascot to play the next animation (its name shows in the subtitle). The same list is in the menu under *Preview animation*.
- **Touch feedback:** keys look and press like Touch Bar keys, the Allow key fills while you hold it (a quick tap nudges it and says to hold), and a ✓ Allowed / ✕ Denied confirmation pops up. The info strip slides in and nudges once to show it scrolls; it closes itself after 20 s untouched.

## Sessions on your Windows PC (Remote Control)

If your sessions run on a Windows PC and you watch them from this Mac with Remote Control, the PC's hooks can send their status here over [Tailscale](https://tailscale.com) (free, private and encrypted, and it works from any network). The PC needs nothing else installed: its hooks run `curl.exe`, which comes with Windows.

1. Install Tailscale on this Mac and on the PC, and sign both into the same account.
2. Menu bar icon → **Connect a Windows PC…**. It copies a one-line PowerShell command.
3. Run that command in PowerShell on the PC (once, within 15 minutes). It adds the hooks to `%USERPROFILE%\.claude\settings.json` and keeps a backup next to it.
4. Restart the Claude Code sessions on the PC.

A small helper on the PC also reports each session's title and Remote Control id (from the Claude app on the PC), so its lanes line up with your split view. PC sessions then get everything local ones do: lanes, tool animations, info strip, stats, sounds and Allow / Deny. Details:

- **Only your devices can connect.** The Touch Bar app only accepts connections from your tailnet with a secret key, and Tailscale encrypts the link.
- **Your PC sessions never slow down.** Tool updates are sent in the background. The rest wait at most 2 s when the Mac can't be reached.
- **It catches up after a dropout.** If a turn ends while the Mac can't be reached (asleep, or Tailscale or a VPN dropping the link), the PC sends it again once it can, for up to 6 hours. The lane then shows the finish and the turn's question and buttons instead of staying stuck.
- **Allow / Deny only waits when you're here.** A permission prompt waits for the Touch Bar only while you're using this Mac (any input in the last 2 minutes). Otherwise it passes straight through, so answering on your phone or the PC is never delayed.
- **Only prompts that need you.** The Claude app on the PC is asked at the same time and often approves a command by itself. So a PC session's Allow / Deny shows once the PC says the prompt is still waiting for you, about 6 s in. Commands the app approves never show up on the bar. Questions show at once.
- **To undo:** use the menu's **Disconnect Windows PC**, and restore `settings.json.claudebar-backup` on the PC.

## Answering from the bar (Touchbar Claude Assist)

Pressing the Claude app's buttons from the bar is done by **Touchbar Claude Assist**, a small helper app built next to the main one. It uses macOS's accessibility features, the way a screen reader does, and only ever acts on the Claude app: it presses the answer you tapped, or Stop.

- **Switch it on once:** System Settings → Privacy & Security → Accessibility → *Touchbar Claude Assist*. The menu bar icon says whether it's on, and opens that page if not.
- **It's separate so the permission sticks:** macOS ties the permission to the exact build. `build.sh` only rebuilds the helper when its own code changes; if that happens, remove it from the Accessibility list with **−** and switch it on again when it asks.
- **It starts at login** with `~/Library/LaunchAgents/com.touchbarclaude.assist.plist`.
- **PC sessions' next steps:** tapping an answer presses that button in the Claude app, which sends it just like a click. If the app isn't in front, it comes forward for a moment and then you're put back.
  - **When the box isn't on screen in the app** (its session isn't in one of your panes, or Assist is off), the answer goes straight to the PC instead. When a PC session's turn ends with a question and buttons (or the session restarts with one still open), a small hook on the PC waits in the background (Claude Code's `asyncRewake`) for your answer from the bar, then wakes the session with it.
  - **Only the box's own answers get through.** The hook only passes on one of that box's own button labels, so nothing else can reach the session as your reply.
  - **The PC knows these are your replies.** The setup adds a short note to the PC's `%USERPROFILE%\.claude\CLAUDE.md` saying these "Touch Bar answer:" messages are your replies.
  - **It steps aside when you answer elsewhere.** The hook quits as soon as you answer in the app or on your phone.

## Install

Open Terminal and go to the project folder:
```bash
cd path/to/touchbar-claude
```

Run the installer. It builds the app, sets up the Claude Code hooks and starts it:
```bash
./install.sh
```

To have it start on its own every time you log in, run this once instead:
```bash
./install.sh --login
```

## Everyday use

You only need to install once. After that:

- **Start it** (for example after restarting your Mac): `open "build/Touchbar Claude.app"`
- **After changing the code:** `./build.sh`, then quit Touchbar Claude from its menu bar icon and open it again
- **Preview an animation:** menu bar icon → Preview animation
- **Stop it:** menu bar icon → Quit Touchbar Claude

<img width="307" height="233" alt="image" src="https://github.com/user-attachments/assets/55aa0922-937b-41c1-bb30-450b2f58749b" />

## Uninstall
```bash
./install.sh --uninstall
```
