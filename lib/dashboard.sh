#!/bin/bash
# Helpers for the live dashboard in fleet-monitor. Sourced by bin/fleet-monitor.
#
# Everything here is a small text-in, text-out function so it can be tested
# without a tmux server. The monitor does the tmux calls and the drawing.
#
# Agent state is read from what is on the agent's screen. The patterns match
# Claude Code's interface; any other program in a pane is reported as idle.

# Print the last N non-blank lines of stdin (default 15).
fleet_pane_tail() {
  grep -v '^[[:space:]]*$' | tail -n "${1:-15}"
}

# Classify a pane from the tail of its screen. Prints one of:
#   working   the agent is running a turn
#   waiting   the agent is blocked on a question or permission prompt
#   idle      anything else
fleet_pane_state() {
  local text="$1"
  case "$text" in
    *"esc to interrupt"*)
      echo working
      return
      ;;
  esac
  case "$text" in
    *"Do you want to"* | *"Esc to cancel"* | *"Enter to select"* | *"Enter to confirm"*)
      echo waiting
      return
      ;;
  esac
  echo idle
}

# Print the one line of a pane tail that best says what the agent is doing:
# the question while it waits, otherwise its most recent step or message.
# Prints nothing when no such line is on screen.
fleet_pane_activity() {
  local text="$1" state="$2" line=""
  case "$state" in
    waiting)
      line=$(grep -F 'Do you want to' <<< "$text" | tail -n 1)
      ;;
  esac
  # The agent's latest step or message says the most about what it is doing.
  if [ -z "$line" ]; then
    line=$(grep -E '^[[:space:]]*⏺' <<< "$text" | tail -n 1)
  fi
  if [ -z "$line" ] && [ "$state" = working ]; then
    # No step on screen yet: fall back to the spinner line ("Pondering… (12s").
    line=$(grep -E '…[[:space:]]+\(' <<< "$text" | tail -n 1)
  fi
  if [ -z "$line" ]; then
    # The "finished after 12s" line Claude prints at the end of a turn.
    line=$(grep -E '^[[:space:]]*✻' <<< "$text" | tail -n 1)
  fi
  # Trim leading whitespace and box-drawing borders, collapse runs of spaces.
  sed -E 's/^[[:space:]│|]+//; s/[[:space:]│|]+$//; s/[[:space:]]+/ /g' <<< "$line"
}

# A pane title is only worth showing when the agent set it. Before that it is
# the hostname. Prints the title without Claude's leading marker, or nothing.
fleet_pane_task() {
  local title="$1" host="$2"
  case "$title" in
    "" | "$host" | "${host%%.*}") return 0 ;;
  esac
  sed -E 's/^[^[:alnum:]]+//' <<< "$title"
}

# Format a number of seconds as a short age: 42s, 5m, 3h, 2d.
fleet_age() {
  local s="$1"
  [[ "$s" =~ ^[0-9]+$ ]] || return 0
  if [ "$s" -lt 60 ]; then
    echo "${s}s"
  elif [ "$s" -lt 3600 ]; then
    echo "$((s / 60))m"
  elif [ "$s" -lt 86400 ]; then
    echo "$((s / 3600))h"
  else
    echo "$((s / 86400))d"
  fi
}

# Print a file's modification time in epoch seconds, or nothing.
fleet_mtime() {
  # GNU stat first: on Linux `stat -f` means something else and would succeed.
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null
}

# Summarise a work tree in one line, fields separated by spaces:
#   <branch> <staged> <modified> <untracked> <ahead> <behind>
# Fails if the directory is not inside a git work tree.
fleet_git_summary() {
  local dir="$1"
  git -C "$dir" status --porcelain=v2 --branch 2>/dev/null | awk '
    BEGIN { found = 0; branch = "?"; s = 0; m = 0; u = 0; a = 0; b = 0 }
    { found = 1 }
    $1 == "#" && $2 == "branch.head" { branch = $3 }
    $1 == "#" && $2 == "branch.ab" { a = substr($3, 2); b = substr($4, 2) }
    $1 == "1" || $1 == "2" {
      if (substr($2, 1, 1) != ".") s++
      if (substr($2, 2, 1) != ".") m++
    }
    $1 == "u" { m++ }
    $1 == "?" { u++ }
    END {
      if (!found) exit 1
      print branch, s, m, u, a, b
    }'
}

# Print up to N commits of the whole repo as a graph, one per line, plain text.
fleet_git_graph() {
  local dir="$1" count="$2"
  git -C "$dir" log --graph --all --date-order --color=never \
    -n "$count" --format='%h%d %s' 2>/dev/null | head -n "$count"
}

# ── Agent transcripts ──
# An agent's pane is a full-screen interface, so the raw pane log is a stream
# of redraws that cannot be read back. Claude Code keeps its own record of the
# conversation, and these helpers find and print that instead. Both files are
# Claude Code internals, so every step fails soft: callers fall back to the
# raw log when nothing is found.

fleet_claude_dir() {
  printf '%s\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
}

# Print the transcript file of the Claude session running in a tmux pane.
# Arguments: tmux session name, pane id (like %8). Fails if there is none.
fleet_claude_transcript() {
  local session="$1" pane_id="$2" dir sid file
  command -v jq >/dev/null 2>&1 || return 1
  dir=$(fleet_claude_dir)
  [ -d "$dir/sessions" ] || return 1
  # Session files record where the session runs as "<tmux session>:@win.%pane".
  # Take the most recently updated match: pane ids are reused over time.
  sid=$(jq -r --arg s "$session" --arg p "$pane_id" '
      select((.tmux // "") | (startswith($s + ":") and endswith("." + $p)))
      | "\(.updatedAt // .startedAt // 0) \(.sessionId // "")"' \
    "$dir"/sessions/*.json 2>/dev/null | sort -n | tail -n 1 | cut -d' ' -f2)
  [[ "$sid" =~ ^[A-Za-z0-9-]+$ ]] || return 1
  for file in "$dir"/projects/*/"$sid".jsonl; do
    if [ -f "$file" ]; then
      printf '%s\n' "$file"
      return 0
    fi
  done
  return 1
}

# Print a transcript as a readable log: what the user asked, what the agent
# said, and one line per tool call. Pass "color" as the second argument for
# ANSI colours.
fleet_render_transcript() {
  local file="$1" user="" dim="" nc=""
  if [ "$2" = "color" ]; then
    user=$'\033[1;36m'
    dim=$'\033[2m'
    nc=$'\033[0m'
  fi
  jq -r --arg user "$user" --arg dim "$dim" --arg nc "$nc" '
    def clip(n): if length > n then .[0:n] + "…" else . end;
    def hhmm:
      (.timestamp // "") as $t
      | if $t == "" then "--:--"
        else ($t | sub("\\.[0-9]+Z$"; "Z") | fromdate | strflocaltime("%H:%M")) end;
    select(.type == "user" or .type == "assistant")
    | select(.isMeta != true and .isSidechain != true)
    | . as $e
    | if .type == "user" then
        (.message.content
          | if type == "string" then .
            else (map(select(.type == "text") | .text) | join("\n")) end) as $t
        | select($t != "")
        | select($t | test("^<(system-reminder|local-command|command-)") | not)
        | "\n" + $user + ($e | hhmm) + " ❯ " + $t + $nc
      else
        .message.content[]?
        | if .type == "text" then "\n⏺ " + .text
          elif .type == "tool_use" then
            $dim + "  ⎿ " + .name + ": "
            + ((.input.description // .input.command // .input.file_path
                // .input.pattern // .input.prompt // "")
               | tostring | gsub("\n"; " ") | clip(140))
            + $nc
          else empty end
      end' "$file" 2>/dev/null
}
