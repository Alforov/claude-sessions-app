#!/bin/sh
# claude-sessions-hook.sh: status hook for the "Claude Sessions" menu-bar app.
#
# Claude Code runs this on SessionStart, UserPromptSubmit, PreToolUse,
# Notification, Stop and SessionEnd. It reads the hook JSON from stdin and
# records the session's state in ~/.claude/session-status/<session_id>.json:
#
#   {"session_id":"…","state":"working","event":"PreToolUse","pid":123,"updated_at":1700000000}
#
# POSIX sh with no dependencies (no jq, no python). Prints nothing and always
# exits 0, so it can never block or alter a Claude Code session.

exec 1>/dev/null 2>&1

# grep reads (and so drains) all of stdin and prints only the matches. Keys
# that appear inside JSON string values are escaped (\"session_id\") and so
# cannot match; the first match of each key is the top-level one.
pairs=$(grep -o -E '"(session_id|hook_event_name|notification_type)"[[:space:]]*:[[:space:]]*"[A-Za-z0-9_.-]*"')

sid=
evt=
ntype=
nl='
'
IFS=$nl
set -f
for line in $pairs; do
  key=${line#\"}
  key=${key%%\"*}
  val=${line%\"}
  val=${val##*\"}
  case $key in
    session_id)        [ -z "$sid" ] && sid=$val ;;
    hook_event_name)   [ -z "$evt" ] && evt=$val ;;
    notification_type) [ -z "$ntype" ] && ntype=$val ;;
  esac
done
unset IFS
set +f

# The session id becomes a file name: allow only safe characters.
case $sid in
  '' | *[!A-Za-z0-9_-]*) exit 0 ;;
esac

dir="$HOME/.claude/session-status"
file="$dir/$sid.json"

case $evt in
  SessionStart)               state=idle ;;
  UserPromptSubmit|PreToolUse) state=working ;;
  Notification)
    # A successful login is not a request for the user's attention.
    [ "$ntype" = "auth_success" ] && exit 0
    state=needs_attention ;;
  Stop)                       state=your_turn ;;
  SessionEnd)                 rm -f "$file"; exit 0 ;;
  *)                          exit 0 ;;
esac

# The Claude Code process that owns this session. Claude Code runs hooks as
# direct children and exports CLAUDE_PID, so normally $PPID == $CLAUDE_PID and
# no extra process is needed. Otherwise (an intermediate shell, or an older
# Claude Code without CLAUDE_PID) walk up to the nearest claude/node process.
pid=
if [ -n "$CLAUDE_PID" ] && [ "$CLAUDE_PID" = "$PPID" ]; then
  pid=$PPID
else
  p=$PPID
  i=0
  while [ "$i" -lt 8 ] && [ "${p:-0}" -gt 1 ]; do
    comm=$(ps -o comm= -p "$p")
    case ${comm##*/} in
      claude | node | bun | [0-9]*.[0-9]*.[0-9]*) pid=$p; break ;;
    esac
    p=$(ps -o ppid= -p "$p")
    p=$((p + 0))
    i=$((i + 1))
  done
  if [ -z "$pid" ]; then
    case $CLAUDE_PID in
      '' | *[!0-9]*) pid=$PPID ;;
      *)             pid=$CLAUDE_PID ;;
    esac
  fi
fi

now=$(date +%s)

[ -d "$dir" ] || mkdir -p "$dir" || exit 0
tmp="$dir/.$sid.$$.tmp"
printf '{"session_id":"%s","state":"%s","event":"%s","pid":%s,"updated_at":%s}\n' \
  "$sid" "$state" "$evt" "$pid" "$now" >"$tmp" && mv -f "$tmp" "$file"
rm -f "$tmp"
exit 0
