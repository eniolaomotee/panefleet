#!/bin/bash
# A task queue: a plain text file with one task per line. The monitor hands
# the top task to an agent, on request or when one goes idle. Sourced by
# bin/fleet-monitor.

# Print the number of tasks waiting.
fleet_queue_count() {
  local file="$1"
  if [ -f "$file" ]; then
    grep -c '[^[:space:]]' "$file" 2>/dev/null
  else
    echo 0
  fi
  return 0
}

# Print the tasks, numbered from 1.
fleet_queue_list() {
  local file="$1"
  [ -f "$file" ] || return 0
  grep '[^[:space:]]' "$file" 2>/dev/null | awk '{ printf "%d\t%s\n", NR, $0 }'
}

# Append a task. A task is one line, so newlines become spaces.
fleet_queue_add() {
  local file="$1" text="$2"
  text=$(tr '\n' ' ' <<< "$text" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
  [ -n "$text" ] || return 1
  printf '%s\n' "$text" >> "$file"
}

# Remove task N (1-based) and print it. Fails if there is no such task.
# The file is replaced in one step so a reader never sees it half written.
fleet_queue_take() {
  local file="$1" n="$2" tmp task
  [[ "$n" =~ ^[1-9][0-9]*$ ]] || return 1
  [ -f "$file" ] || return 1
  task=$(grep '[^[:space:]]' "$file" | sed -n "${n}p")
  [ -n "$task" ] || return 1
  tmp="$file.tmp.$$"
  grep '[^[:space:]]' "$file" | sed "${n}d" > "$tmp" || {
    rm -f "$tmp"
    return 1
  }
  mv "$tmp" "$file" || return 1
  printf '%s\n' "$task"
}

# Remove the first task and print it.
fleet_queue_pop() {
  fleet_queue_take "$1" 1
}
