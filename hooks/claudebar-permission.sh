#!/bin/sh
# Touchbar Claude PermissionRequest hook: shows Allow / Deny on the Touch Bar.
# Prints nothing unless you answer on the bar, so Claude Code's own permission dialog works
# exactly as before; answer in either place. Waits at most $WAIT seconds.
# Files: perm/<id>.req (lines: session, tool, created, summary) written here,
#        perm/<id>.res ("allow" or "deny") written by the app.

WAIT=120
root="$HOME/.claude/claudebar"
input=$(cat)

# The bar shows "Needs you" straight away (the Notification hook only fires after ~6 s).
printf '%s' "$input" | "$root/claudebar-hook.sh" waiting

[ -f "$root/approve-enabled" ] || exit 0          # turned off in the menu
pgrep -xq TouchbarClaude || exit 0                # app not running: nothing to wait for

field() {
  v=$(printf '%s' "$input" | plutil -extract "$1" raw -o - - 2>/dev/null) || v=""
  case "$v" in *"Could not extract"*) v="" ;; esac
  printf '%s' "$v"
}
sid=$(field session_id | tr -cd 'A-Za-z0-9_-')
[ -z "$sid" ] && sid=default
tool=$(field tool_name | tr -cd 'A-Za-z0-9_.-')
summary=""
for k in command file_path notebook_path url query pattern description prompt; do
  summary=$(field "tool_input.$k")
  [ -n "$summary" ] && break
done
summary=$(printf '%s' "$summary" | tr '\n\r\t' '   ' | cut -c1-300)
# Questions (AskUserQuestion) need the whole input so the bar can show the choices.
details=""
[ "$tool" = "AskUserQuestion" ] && details=$(printf '%s' "$input" | plutil -extract tool_input json -o - - 2>/dev/null | tr -d '\n\r')

dir="$root/perm"
mkdir -p "$dir" 2>/dev/null
id="$(date +%s)-$$"
req="$dir/$id.req"; res="$dir/$id.res"
trap 'rm -f "$req" "$req.tmp" "$res"; exit 0' HUP INT TERM
printf '%s\n%s\n%s\n%s\n%s\n' "$sid" "$tool" "$(date +%s)" "$summary" "$details" > "$req.tmp" && mv -f "$req.tmp" "$req"

answer() {
  rm -f "$req" "$res"
  printf '%s' "$input" | "$root/claudebar-hook.sh" working   # Claude carries on either way
  printf '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":%s}}\n' "$1"
  exit 0
}

state="$root/sessions/$sid"
i=0
while [ $i -lt $((WAIT * 4)) ]; do
  if [ -f "$res" ]; then
    reply=$(cat "$res")
    case "$reply" in
      allow) answer '{"behavior":"allow"}' ;;
      deny)  answer '{"behavior":"deny","message":"Denied from the Touch Bar."}' ;;
      "answer "*) answer "{\"behavior\":\"allow\",\"updatedInput\":${reply#answer }}" ;;   # chosen on the bar
    esac
  fi
  # Answered in Claude Code's own dialog (or the session moved on): step aside quietly.
  [ "$(cut -d' ' -f1 "$state" 2>/dev/null)" = "waiting" ] || break
  sleep 0.25
  i=$((i + 1))
done
rm -f "$req" "$res"
exit 0
