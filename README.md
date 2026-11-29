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
- **Compacting:** the mascot gets squeezed by a press.
- **Ouch:** a flinch, a red `!` and "Ouch! … failed" when a tool fails.
- **Tired:** sweat drops from 60% of the context window, droopy eyes and a "context 86%" note from 80%.
- **Naps:** after 10 minutes with nothing happening it dozes off (`Zzz`).
- **Finishes vary:** confetti and flag, fireworks, or a dance. Tasks over 5 minutes get the big one.
- **Sounds:** a ping when a session needs you (again after 2 minutes), a chime when a task of 20 s or more finishes. Toggle in the menu.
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
- **Allow / Deny only waits when you're here.** A permission prompt waits for the Touch Bar only while you're using this Mac (any input in the last 2 minutes). Otherwise it passes straight through, so answering on your phone or the PC is never delayed.
- **To undo:** use the menu's **Disconnect Windows PC**, and restore `settings.json.claudebar-backup` on the PC.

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
