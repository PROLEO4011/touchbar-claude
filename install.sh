#!/bin/sh
# Builds Touchbar Claude, installs the Claude Code hooks, and (optionally) starts it at login.
#   ./install.sh            build + hooks + launch
#   ./install.sh --login    also start Touchbar Claude automatically when you log in
#   ./install.sh --uninstall
set -e
cd "$(dirname "$0")"
HOOK_DIR="$HOME/.claude/claudebar"
SETTINGS="$HOME/.claude/settings.json"
AGENT="$HOME/Library/LaunchAgents/com.touchbarclaude.app.plist"

if [ "$1" = "--uninstall" ]; then
  python3 - "$SETTINGS" remove <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
hooks = s.get("hooks", {})
for ev in list(hooks):
    hooks[ev] = [g for g in hooks[ev] if not any("/.claude/claudebar/" in h.get("command", "") for h in g.get("hooks", []))]
    if not hooks[ev]: del hooks[ev]
if not hooks: s.pop("hooks", None)
if "claudebar" in s.get("statusLine", {}).get("command", ""): s.pop("statusLine")
json.dump(s, open(p, "w"), indent=2)
PY
  launchctl unload "$AGENT" 2>/dev/null || true
  rm -f "$AGENT"; pkill -x TouchbarClaude || true
  rm -rf "$HOOK_DIR"
  echo "Touchbar Claude removed."
  exit 0
fi

./build.sh
mkdir -p "$HOOK_DIR"
cp hooks/claudebar-hook.sh "$HOOK_DIR/claudebar-hook.sh"
chmod +x "$HOOK_DIR/claudebar-hook.sh"
cp hooks/claudebar-statusline.sh "$HOOK_DIR/claudebar-statusline.sh"
chmod +x "$HOOK_DIR/claudebar-statusline.sh"
cp hooks/claudebar-permission.sh "$HOOK_DIR/claudebar-permission.sh"
chmod +x "$HOOK_DIR/claudebar-permission.sh"

# Back up settings.json once: re-running the installer keeps the backup of your original.
[ -f "$SETTINGS" ] && [ ! -f "$SETTINGS.claudebar-backup" ] && cp "$SETTINGS" "$SETTINGS.claudebar-backup"
python3 - "$SETTINGS" <<'PY'
import json, os, sys
p = sys.argv[1]
s = json.load(open(p)) if os.path.exists(p) else {}
H = '"$HOME/.claude/claudebar/claudebar-hook.sh" '
P = '"$HOME/.claude/claudebar/claudebar-permission.sh"'
wanted = [
    ("SessionStart", None, H + "idle", 5),
    ("UserPromptSubmit", None, H + "prompt", 5),
    ("PreToolUse", "*", H + "working", 5),
    ("PostToolUse", "*", H + "tool", 5),
    ("PostToolUseFailure", "*", H + "fail", 5),
    ("PermissionRequest", "*", P, 130),          # waits up to 120 s for Allow / Deny on the bar
    ("Notification", "permission_prompt", H + "waiting", 5),
    ("SubagentStart", None, H + "sub-start", 5),
    ("SubagentStop", None, H + "sub-stop", 5),
    ("PreCompact", None, H + "compact", 5),
    ("PostCompact", None, H + "compacted", 5),
    ("Stop", None, H + "done", 5),
    ("SessionEnd", None, H + "end", 5),
]
ours = lambda g: any("/.claude/claudebar/" in h.get("command", "") for h in g.get("hooks", []))
hooks = s.setdefault("hooks", {})
for ev in list(hooks):                            # drop old Touchbar Claude entries everywhere
    hooks[ev] = [g for g in hooks[ev] if not ours(g)]
    if not hooks[ev]: del hooks[ev]
for ev, matcher, command, timeout in wanted:
    g = {"hooks": [{"type": "command", "command": command, "timeout": timeout}]}
    if matcher: g = {"matcher": matcher, **g}
    hooks.setdefault(ev, []).append(g)
# Status line: only claim it if you don't already have one (it prints nothing).
if "statusLine" not in s:
    s["statusLine"] = {"type": "command", "command": '"$HOME/.claude/claudebar/claudebar-statusline.sh"'}
elif "claudebar" not in s["statusLine"].get("command", ""):
    print("You already have a statusLine, so plan usage % won't be shown on the Touch Bar.")
json.dump(s, open(p, "w"), indent=2)
print("Hooks installed in", p)
PY

if [ "$1" = "--login" ]; then
  mkdir -p "$HOME/Library/LaunchAgents"
  cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.touchbarclaude.app</string>
  <key>ProgramArguments</key><array><string>$(pwd)/build/Touchbar Claude.app/Contents/MacOS/TouchbarClaude</string></array>
  <key>RunAtLoad</key><true/>
</dict></plist>
PLIST
  launchctl unload "$AGENT" 2>/dev/null || true
  launchctl load "$AGENT"
  echo "Touchbar Claude will start at login."
fi

pkill -x TouchbarClaude 2>/dev/null || true
sleep 0.5
open "build/Touchbar Claude.app"
echo "Touchbar Claude is running. Look at your Touch Bar."
