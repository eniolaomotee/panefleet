#!/bin/bash
# Desktop alerts for the moments an agent needs a person. Sourced by
# bin/fleet-monitor.

# Decide whether a state change is worth an alert. Prints:
#   needs   the agent just started waiting on a question or permission prompt
#   done    the agent just finished a turn
# and nothing for every other change, including the first time it is seen.
fleet_transition() {
  local prev="$1" now="$2"
  [ -n "$prev" ] || return 0
  [ "$prev" != "$now" ] || return 0
  case "$now" in
    waiting) echo needs ;;
    idle) [ "$prev" = "working" ] && echo "done" ;;
  esac
  return 0
}

# Show a desktop notification. Never blocks and never fails the caller.
#
# FLEET_NOTIFY_CMD, when set, is run instead with the title and body as its
# two arguments, so alerts can be sent anywhere (a phone, a chat, a log).
fleet_notify() {
  local title="$1" body="$2"
  if [ -n "${FLEET_NOTIFY_CMD:-}" ]; then
    "$FLEET_NOTIFY_CMD" "$title" "$body" >/dev/null 2>&1 &
  elif command -v osascript >/dev/null 2>&1; then
    # Title and body go in as arguments, never spliced into the script text.
    osascript \
      -e 'on run argv' \
      -e 'display notification (item 2 of argv) with title (item 1 of argv) sound name "Glass"' \
      -e 'end run' -- "$title" "$body" >/dev/null 2>&1 &
  elif command -v notify-send >/dev/null 2>&1; then
    notify-send -- "$title" "$body" >/dev/null 2>&1 &
  fi
  return 0
}
