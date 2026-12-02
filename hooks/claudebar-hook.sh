#!/bin/sh
# Touchbar Claude hook: records what each Claude Code session is doing.
# Usage (from Claude Code hooks): claudebar-hook.sh <event>, one of
#   idle | prompt | working | tool | fail | waiting | done | compact | compacted | sub-start | sub-stop | end
# Writes ~/.claude/claudebar/sessions/<session_id> as: state since workStart updated tool
# and appends a line per prompt / tool / finished task to stats/<YYYY-MM-DD>.tsv.
# Must stay silent on stdout (UserPromptSubmit output would be added to the prompt).

event="$1"
root="$HOME/.claude/claudebar"
dir="$root/sessions"
mkdir -p "$dir" 2>/dev/null

input=$(cat)
field() {
  v=$(printf '%s' "$input" | plutil -extract "$1" raw -o - - 2>/dev/null) || v=""
  case "$v" in *"Could not extract"*) v="" ;; esac
  printf '%s' "$v"
}
sid=$(field session_id | tr -cd 'A-Za-z0-9_-')
[ -z "$sid" ] && [ -n "${CLAUDEBAR_REMOTE:-}" ] && exit 0      # relayed event without a session: ignore
[ -z "$sid" ] && sid=default
tool=$(field tool_name | tr -cd 'A-Za-z0-9_.-')
# Shell tools: note which program the command runs ("Bash:grep"), so the bar can show reading,
# searching or fetching instead of a generic command. Only the program's name is kept: the
# first one that does real work, past `cd dir &&`, `FOO=1`, `sudo`, comments and the like.
case "$tool" in
  Bash|PowerShell)
    prog=$(field tool_input.command | head -c 4000 | tr ';|&(){}`\r' '\n\n\n\n\n\n\n\n' | awk '
      BEGIN { skip = "|sudo|time|timeout|env|command|builtin|exec|nohup|nice|xcrun|then|do|else|elif|!|=|"
              ctl  = "|for|while|until|if|case|select|function|fi|done|esac|[|[[|test|"
              weak = "|cd|pushd|popd|export|set|unset|source|.|echo|printf|sleep|true|false|:|local|declare|trap|exit|return|wait|clear|set-location|sl|write-host|write-output|" }
      { gsub("[\"\047]", "")
        for (i = 1; i <= NF; i++) {
          w = tolower($i)
          if (w ~ /^#/) { i = NF + 1; break }
          if (w ~ /^[a-z_][a-z0-9_]*=/ || w ~ /^\$/ || w ~ /^[0-9.]+[smh]?$/ || index(skip, "|" w "|")) continue
          break
        }
        if (i > NF || index(ctl, "|" w "|")) next
        sub(/.*[\/\\]/, "", w); sub(/\.exe$/, "", w)
        if (w == "cat" && $0 ~ /(^|[^0-9&])>/) w = "tee"          # cat > file: writing, not reading
        if (index(weak, "|" w "|")) { if (first == "") first = w; next }
        print w; found = 1; exit
      }
      END { if (!found && first != "") print first }' | tr -cd 'a-z0-9_.+-' | cut -c1-24)
    [ -n "$prog" ] && tool="$tool:$prog"
    ;;
esac
f="$dir/$sid"
now=$(date +%s)
logstat() {
  mkdir -p "$root/stats" 2>/dev/null
  printf '%s\t%s\t%s\t%s\n' "$now" "$1" "$sid" "$2" >> "$root/stats/$(date +%F).tsv"
}

# Subagents: one marker file each while they run (the app counts them).
case "$event" in
  sub-start|sub-stop)
    aid=$(field agent_id | tr -cd 'A-Za-z0-9_-')
    [ -z "$aid" ] && exit 0
    if [ "$event" = "sub-start" ]; then
      mkdir -p "$root/subagents/$sid" 2>/dev/null && : > "$root/subagents/$sid/$aid"
    else
      rm -f "$root/subagents/$sid/$aid"
    fi
    exit 0
    ;;
esac

# A subagent's own tool calls arrive under the parent session (with an agent_id). Count them in
# the stats, but don't let them change what the main session shows: it's busy running the subagent.
case "$event" in
  working|tool|fail)
    if [ -n "$(field agent_id)" ]; then
      [ "$event" = "working" ] || logstat "$event" "$tool"
      exit 0
    fi
    ;;
esac

# Remember where this session's transcript lives (the app reads model + token usage from it).
meta="$root/meta"
transcript=$(field transcript_path)
cwd=$(field cwd)
if [ -n "${CLAUDEBAR_REMOTE:-}" ] && [ "$event" != "end" ]; then
  # A session on another computer, relayed by the Touch Bar app (see Remote.swift): no local
  # transcript or process. Tapping its lane brings up the Claude app, where Remote Control shows it.
  mkdir -p "$meta" 2>/dev/null
  [ -z "$cwd" ] && [ -f "$meta/$sid" ] && cwd=$(sed -n 2p "$meta/$sid")   # keep the folder we already know
  printf 'remote\n%s\ncom.anthropic.claudefordesktop\n\n' "$cwd" > "$meta/$sid"
elif [ -n "$transcript" ] && [ "$event" != "end" ]; then
  mkdir -p "$meta" 2>/dev/null
  # Lines 3-4: the app hosting this session (so tapping the bar can bring it forward).
  # Worked out once per session: bundle id the app passed down, and our ancestor pids.
  app=""; chain=""
  if [ -f "$meta/$sid" ]; then
    app=$(sed -n 3p "$meta/$sid"); chain=$(sed -n 4p "$meta/$sid")
  fi
  if [ -z "$chain" ]; then
    app=$(printf '%s' "${__CFBundleIdentifier:-}" | tr -cd 'A-Za-z0-9._-')
    p=$PPID; i=0
    while [ -n "$p" ] && [ "$p" -gt 1 ] 2>/dev/null && [ $i -lt 15 ]; do
      chain="$chain $p"
      p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
      i=$((i + 1))
    done
    chain=${chain# }
  fi
  printf '%s\n%s\n%s\n%s\n' "$transcript" "$cwd" "$app" "$chain" > "$meta/$sid"
fi

if [ "$event" = "end" ]; then
  rm -rf "$f" "$meta/$sid" "$root/subagents/$sid" "$root/fails/$sid"
  exit 0
fi

# Session file: state since workStart updated tool recent streak ("-" stands for "no tool").
# recent/streak: the last finished tool and how many times in a row it ran, so a run of edits
# keeps showing as editing while Claude writes the next one (that writing happens before the
# tool's hooks fire, and an edit itself only takes a moment).
pstate=""; psince=$now; pwork=$now; ptool=""; precent="-"; pstreak=0
if [ -f "$f" ]; then
  read -r pstate psince pwork _up ptool precent pstreak < "$f"
fi
[ "$ptool" = "-" ] && ptool=""
recent=${precent:--}; streak=${pstreak:-0}
case "$event" in
  tool|fail)
    if [ "$tool" = "$recent" ]; then streak=$((streak + 1)); else recent=${tool:--}; streak=1; fi ;;
  prompt|done|idle|compact|compacted)
    recent="-"; streak=0 ;;
esac
busy=0
case "$pstate" in working|waiting|compacting) busy=1 ;; esac

state=$event
case "$event" in
  idle)
    [ "$(field source)" = "startup" ] && logstat session ""
    ;;
  prompt)
    state=working; tool=""
    logstat prompt ""
    ;;
  tool)
    state=working
    logstat tool "$tool"
    tool=""                                 # the tool is done: Claude is thinking until the next one
    ;;
  fail)
    state=working
    mkdir -p "$root/fails" 2>/dev/null
    printf '%s %s\n' "$now" "$tool" > "$root/fails/$sid"
    logstat fail "$tool"
    tool=""
    ;;
  waiting)
    [ -z "$tool" ] && tool=$ptool          # the Notification hook doesn't say which tool
    ;;
  compact)
    # A compaction nobody asked for, starting while the session is idle (finished, or nothing
    # for 5 minutes), is housekeeping rather than something you're waiting on: don't show it.
    if [ "$(field trigger)" != "manual" ] && { [ $busy = 0 ] || [ $((now - ${_up:-$now})) -gt 300 ]; }; then
      exit 0
    fi
    state=compacting; tool=""
    ;;
  compacted)
    if [ "$(field trigger)" = "auto" ]; then state=working; else state=idle; fi
    tool=""
    ;;
  done)
    # A finish the Touch Bar app noticed late (Remote.swift) says when the session was last heard.
    ended=$(printf '%s' "${CLAUDEBAR_ENDED:-}" | tr -cd 0-9); [ -z "$ended" ] && ended=$now
    [ $busy = 1 ] && logstat done "$((ended - pwork))"
    ;;
esac

since=$now; work=$now
case "$state" in
  working|compacting|waiting|done)
    [ $busy = 1 ] && work=$pwork
    [ "$pstate" = "$state" ] && since=$psince
    ;;
esac
# A finish heard late dates from when it happened, so the lane says how long it's been idle.
[ "$state" = done ] && [ -n "${CLAUDEBAR_ENDED:-}" ] && since=$ended

printf '%s %s %s %s %s %s %s\n' "$state" "$since" "$work" "$now" "${tool:--}" "$recent" "$streak" > "$f.tmp" && mv -f "$f.tmp" "$f"
exit 0
