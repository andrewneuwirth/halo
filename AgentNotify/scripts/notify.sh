#!/bin/bash
# Shared notifier for terminal agent sessions (Claude Code + Codex).
#
# Draws an on-top banner via agent-banner, which is a plain window and so is
# NOT suppressed by Do Not Disturb or by a fullscreen app. Also appends to
# sessions.log so `notify.sh status` can show what every session is doing.
#
# Modes:
#   notify.sh claude-start    < hook JSON   (UserPromptSubmit: stamp a start time)
#   notify.sh claude-stop     < hook JSON   (Stop: agent finished responding)
#   notify.sh claude-waiting  < hook JSON   (Notification: needs input)
#   notify.sh codex '<json>'                (Codex notify; chains the original)
#   notify.sh status

set -uo pipefail
ROOT="$HOME/.agent-notify"
BANNER="$ROOT/bin/agent-banner"
RUN="$ROOT/run"
LOG="$ROOT/sessions.log"
ERRLOG="$ROOT/error.log"
mkdir -p "$RUN"
# Hooks run detached, so anything on stderr would otherwise vanish.
exec 2>>"$ERRLOG"

# Codex's notify slot was already taken by Codex Computer Use; chain to it so
# that feature keeps working instead of being silently replaced.
CODEX_CHAIN="$HOME/.codex/computer-use/Codex Computer Use.app/Contents/SharedSupport/SkyComputerUseClient.app/Contents/MacOS/SkyComputerUseClient"

human_elapsed() {   # seconds -> "4m 12s"
    local s=${1:-0}
    if [ "$s" -lt 60 ]; then printf '%ds' "$s"
    elif [ "$s" -lt 3600 ]; then printf '%dm %02ds' $((s / 60)) $((s % 60))
    else printf '%dh %02dm' $((s / 3600)) $(((s % 3600) / 60)); fi
}

elapsed_for() {     # session id -> human elapsed, and clear the stamp
    local id="$1" file="$RUN/$id.start" start now
    [ -f "$file" ] || { printf ''; return; }
    start=$(cat "$file" 2>/dev/null || echo 0)
    now=$(date +%s)
    rm -f "$file"
    human_elapsed $((now - start))
}

# Stack concurrent banners instead of letting them overlap.
slot() { pgrep -x agent-banner 2>/dev/null | wc -l | tr -d ' '; }

show() {            # kind state project detail elapsed sound [meta] [onclick]
    "$BANNER" --kind "$1" --state "$2" --project "$3" --detail "$4" \
              --elapsed "$5" --sound "$6" --meta "${7:-}" --on-click "${8:-}" \
              --slot "$(slot)" >/dev/null 2>&1 &
    printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%F %T')" "$1" "$2" "$3" "$4" >> "$LOG"
}

# Clicking a banner should land you in the session that fired it. Activating a
# windowed app also pulls the display out of a fullscreen Space, which is the
# whole point when Netflix is fullscreen.
focus_script() {    # term_program tty -> AppleScript
    local term="$1" tty="$2"
    case "$term" in
      iTerm.app)
        printf 'tell application "iTerm2"\nactivate\nrepeat with w in windows\nrepeat with t in tabs of w\nrepeat with s in sessions of t\nif tty of s is "%s" then\nselect w\nselect t\nselect s\nend if\nend repeat\nend repeat\nend repeat\nend tell' "$tty" ;;
      Apple_Terminal)
        printf 'tell application "Terminal"\nactivate\nrepeat with w in windows\nrepeat with t in tabs of w\nif tty of t is "%s" then\nset selected of t to true\nset index of w to 1\nend if\nend repeat\nend repeat\nend tell' "$tty" ;;
      ghostty)          printf 'tell application "Ghostty" to activate' ;;
      vscode)           printf 'tell application "Visual Studio Code" to activate' ;;
      WarpTerminal)     printf 'tell application "Warp" to activate' ;;
      Hyper)            printf 'tell application "Hyper" to activate' ;;
      Alacritty)        printf 'tell application "Alacritty" to activate' ;;
      kitty)            printf 'tell application "kitty" to activate' ;;
      *)                printf '' ;;
    esac
}

trim() { cut -c1-72 | tr '\n' ' ' | sed 's/ *$//'; }

case "${1:-}" in
  claude-start)
    payload=$(cat)
    id=$(printf '%s' "$payload" | jq -r '.session_id // "unknown"')
    date +%s > "$RUN/$id.start"
    # Remember which terminal (and which tab, by tty) this session lives in.
    { printf '%s\n' "${TERM_PROGRAM:-unknown}"
      ps -o tty= -p $PPID 2>/dev/null | tr -d ' ' | sed 's|^|/dev/|'
    } > "$RUN/$id.term"
    ;;

  claude-stop)
    payload=$(cat)
    id=$(printf '%s' "$payload" | jq -r '.session_id // "unknown"')
    cwd=$(printf '%s' "$payload" | jq -r '.cwd // empty')
    transcript=$(printf '%s' "$payload" | jq -r '.transcript_path // empty')
    project=$(basename "${cwd:-$PWD}")
    detail=""; meta=""
    if [ -n "$transcript" ] && [ -f "$transcript" ]; then
        # What the agent said, plus how much work the turn took.
        summary=$(python3 "$ROOT/summarize.py" "$transcript" 2>/dev/null)
        detail=$(printf '%s' "$summary" | cut -f1)
        meta=$(printf '%s' "$summary" | cut -f2)
    fi
    [ -n "$detail" ] || detail="finished responding"
    term_file="$RUN/$id.term"
    click=""
    if [ -f "$term_file" ]; then
        click=$(focus_script "$(sed -n 1p "$term_file")" "$(sed -n 2p "$term_file")")
        rm -f "$term_file"
    fi
    show claude done "$project" "$detail" "$(elapsed_for "$id")" Glass "$meta" "$click"
    ;;

  claude-waiting)
    payload=$(cat)
    cwd=$(printf '%s' "$payload" | jq -r '.cwd // empty')
    message=$(printf '%s' "$payload" | jq -r '.message // "waiting for you"')
    # The idle reminder (~60 s after the Stop banner already said it's done) is a
    # repeat: skip it. Permission requests and questions still show.
    kind=$(printf '%s' "$payload" | jq -r '.notification_type // empty')
    if [ "$kind" = "idle_prompt" ] || [ "$message" = "Claude is waiting for your input" ]; then exit 0; fi
    id=$(printf '%s' "$payload" | jq -r '.session_id // "unknown"')
    click=""
    [ -f "$RUN/$id.term" ] && click=$(focus_script "$(sed -n 1p "$RUN/$id.term")" "$(sed -n 2p "$RUN/$id.term")")
    show claude waiting "$(basename "${cwd:-$PWD}")" "$message" "" Funk "" "$click"
    ;;

  codex)
    shift
    payload="${*:-}"
    # Keep the last payload so the shape can be inspected if a field is missing.
    printf '%s\n' "$payload" > "$ROOT/last-codex-payload.json"
    [ -x "$CODEX_CHAIN" ] && "$CODEX_CHAIN" turn-ended "$payload" >/dev/null 2>&1 &
    detail=$(printf '%s' "$payload" | jq -r '.["last-assistant-message"] // .["last_assistant_message"] // .type // "turn complete"' 2>/dev/null)
    # Codex heartbeat automations reply with <heartbeat><decision>…</decision><message>…</message>.
    # DONT_NOTIFY means the run chose to stay quiet; otherwise show only the message.
    if printf '%s' "$detail" | grep -q '<heartbeat>'; then
        printf '%s' "$detail" | tr '\n' ' ' | grep -q '<decision>[[:space:]]*DONT_NOTIFY' && exit 0
        detail=$(printf '%s' "$detail" | tr '\n' ' ' | sed -n 's:.*<message>\(.*\)</message>.*:\1:p')
    fi
    detail=$(printf '%s' "$detail" | trim)
    [ -n "$detail" ] || detail="turn complete"
    cwd=$(printf '%s' "$payload" | jq -r '.cwd // .["workdir"] // empty' 2>/dev/null)
    # Keep this project out of AgentNotify's visual banners. The Codex Computer
    # Use client above still receives turn-ended so its own behavior is intact.
    if [ "$(basename "${cwd:-$PWD}")" = "realtime-voice-chat-2" ]; then exit 0; fi
    click=$(focus_script "${TERM_PROGRAM:-unknown}" "$(ps -o tty= -p $PPID 2>/dev/null | tr -d ' ' | sed 's|^|/dev/|')")
    show codex done "$(basename "${cwd:-$PWD}")" "$detail" "" Blow "" "$click"
    ;;

  status)
    printf '%-19s  %-7s  %-8s  %-18s  %s\n' DATE AGENT STATE PROJECT DETAIL
    tail -n "${2:-15}" "$LOG" 2>/dev/null | awk -F'\t' '{printf "%-19s  %-7s  %-8s  %-18s  %s\n", $1, $2, $3, $4, $5}'
    ;;

  test)
    click=$(focus_script "${TERM_PROGRAM:-unknown}" "$(ps -o tty= -p $PPID 2>/dev/null | tr -d ' ' | sed 's|^|/dev/|')")
    show "${2:-claude}" "${3:-done}" "${4:-Halo}" \
         "${5:-Rebuilt the notifier, wired both CLIs, and verified the window sits above Do Not Disturb and fullscreen video.}" \
         "${6:-4m 12s}" Glass "${7:-14 tools · bash|3 files: notify.sh, Banner.swift}" "$click"
    ;;

  *)
    echo "usage: notify.sh {claude-start|claude-stop|claude-waiting|codex|status|test}" >&2
    exit 64
    ;;
esac
exit 0
