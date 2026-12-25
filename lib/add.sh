#!/bin/bash
# `fleet add`: put more agents into a fleet that is already running.
# Sourced by bin/fleet, after lib/state.sh.
#
# A new agent gets what the launcher gives the first ones: a pane on the
# right, a name file, a log, and a briefing prompt. In a fleet launched with
# --isolate it also gets its own git worktree and branch.

fleet_add_usage() {
  cat <<'USAGE'
Usage: fleet add [options]    add agents to a running fleet

Options:
  -s, --session NAME   Fleet to add to. Default: the fleet this terminal is
                       in, or the only fleet running.
  -n, --agents N       Number of agents to add (default 1)
      --name NAME      Name for the new agent (default Agent-<pane number>).
                       Only with one agent.
  -r, --repo PATH      Directory the new agents work in (default: the
                       directory the fleet was launched on)
      --feature TEXT   Brief the new agents on this feature
      --isolate        Give each new agent its own git worktree and branch.
                       This is already the default in a fleet launched with
                       --isolate.
  -h, --help           Show this help

Examples:
  fleet add
  fleet add --name Reviewer
  fleet add --agents 2 --session fleet-12345
USAGE
}

fleet_add_die() {
  echo "fleet add: $1" >&2
  echo "Try 'fleet add --help'." >&2
  exit 2
}

# Print the names of the running fleets, one per line. A fleet is a tmux
# session that has a state directory with a label for its monitor pane.
fleet_running_sessions() {
  local base name
  base=$(fleet_state_base 2>/dev/null) || return 0
  tmux list-sessions -F '#{session_name}' 2>/dev/null | while IFS= read -r name; do
    fleet_valid_session "$name" || continue
    [ -f "$base/$name/names/0" ] && printf '%s\n' "$name"
  done
  return 0
}

# Print the fleet to add to when --session was not given.
fleet_add_default_session() {
  local here="" all count
  all=$(fleet_running_sessions)
  if [ -n "${TMUX:-}" ]; then
    here=$(tmux display-message -p '#{session_name}' 2>/dev/null)
    if [ -n "$here" ] && grep -qxF -- "$here" <<< "$all"; then
      printf '%s\n' "$here"
      return 0
    fi
  fi
  if [ -z "$all" ]; then
    fleet_add_die "no fleet is running"
  fi
  count=$(wc -l <<< "$all" | tr -d ' ')
  if [ "$count" -gt 1 ]; then
    fleet_add_die "more than one fleet is running, pick one with --session: $(tr '\n' ' ' <<< "$all")"
  fi
  printf '%s\n' "$all"
}

# Create the pane for one new agent and start it.
#   $1 session  $2 name ("" for the default)  $3 working directory  $4 prompt
# Prints the new pane's index.
fleet_add_agent() {
  local session="$1" name="$2" workdir="$3" prompt="$4"
  local state last mon_w zoomed pane idx log prompt_file
  state=$(fleet_state_dir "$session") || return 1

  # Splitting a zoomed window unzooms it. Unzoom first so the monitor's width
  # can be measured, and zoom the same pane again at the end.
  zoomed=$(tmux display-message -p -t "$session:0" '#{window_zoomed_flag}' 2>/dev/null)
  if [ "$zoomed" = "1" ]; then
    tmux resize-pane -Z -t "$session:0"
  fi
  mon_w=$(tmux display-message -p -t "$session:0.0" '#{pane_width}' 2>/dev/null)
  last=$(tmux list-panes -t "$session:0" -F '#{pane_index}' 2>/dev/null | tail -n 1)
  if [ -z "$last" ]; then
    echo "fleet add: cannot read the panes of $session" >&2
    return 1
  fi

  # Give every agent pane an equal share first, so the split has room even
  # when the last pane is short.
  tmux select-layout -t "$session:0" main-vertical >/dev/null 2>&1
  if ! pane=$(tmux split-window -d -t "$session:0.$last" -c "$workdir" -P -F '#{pane_id}' 2>/dev/null); then
    tmux resize-pane -t "$session:0.0" -x "$mon_w" 2>/dev/null
    [ "$zoomed" = "1" ] && tmux resize-pane -Z -t "$session:0"
    echo "fleet add: no room for another pane in $session, make the terminal taller" >&2
    return 1
  fi
  tmux select-layout -t "$session:0" main-vertical >/dev/null 2>&1
  tmux resize-pane -t "$session:0.0" -x "$mon_w" 2>/dev/null
  idx=$(tmux display-message -p -t "$pane" '#{pane_index}')

  [ -n "$name" ] || name="Agent-$idx"
  printf '%s\n' "$name" > "$state/names/$idx"

  log="$state/agent-$idx.log"
  : > "$log"
  tmux pipe-pane -o -t "$pane" "cat >> '$log'"

  prompt_file="$state/prompt-$idx.txt"
  printf '%s' "$prompt" > "$prompt_file"
  tmux send-keys -t "$pane" "cd '$workdir' && claude < '$prompt_file'; rm -f '$prompt_file'" Enter

  if [ "$zoomed" = "1" ]; then
    tmux resize-pane -Z -t "$session:0"
  fi
  printf '%s\n' "$idx"
}

# Create a worktree and branch for a new agent. Prints the worktree path.
#   $1 session  $2 a directory inside the repo
# The number in the names is the first one, from the next pane number up,
# that no earlier agent of this fleet has used.
fleet_add_worktree() {
  local session="$1" dir="$2" top id n tree branch
  # The main checkout, even when $dir is itself one of the fleet's worktrees.
  top=$(git -C "$dir" worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')
  if [ -z "$top" ]; then
    echo "fleet add: --isolate needs a git repo: $dir" >&2
    return 1
  fi
  if ! git -C "$top" rev-parse --verify -q HEAD >/dev/null 2>&1; then
    echo "fleet add: --isolate needs a repo with at least one commit: $top" >&2
    return 1
  fi
  id="${session#fleet-}"
  n=$(tmux list-panes -t "$session:0" -F '#{pane_index}' 2>/dev/null | tail -n 1)
  n=$((${n:-0} + 1))
  while :; do
    tree="$(dirname "$top")/wt-$(basename "$top")-$id-$n"
    branch="fleet-$id-$n"
    if [ ! -e "$tree" ] && ! git -C "$top" rev-parse --verify -q "refs/heads/$branch" >/dev/null 2>&1; then
      break
    fi
    n=$((n + 1))
  done
  if ! git -C "$top" worktree add -q "$tree" -b "$branch" >/dev/null 2>&1; then
    echo "fleet add: could not create worktree $tree" >&2
    return 1
  fi
  echo "worktree $tree on branch $branch" >&2
  printf '%s\n' "$tree"
}

fleet_add_main() {
  local session="" count=1 name="" repo="" feature="" isolate=0
  local state i idx workdir prompt brief tree

  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h | --help)
        fleet_add_usage
        exit 0
        ;;
      --isolate)
        isolate=1
        shift
        continue
        ;;
      -s | --session | -n | --agents | --name | -r | --repo | --feature)
        [ "$#" -ge 2 ] || fleet_add_die "option $1 needs a value"
        ;;
      *)
        fleet_add_die "unknown option: $1"
        ;;
    esac
    case "$1" in
      -s | --session) session="$2" ;;
      -n | --agents) count="$2" ;;
      --name) name="$2" ;;
      -r | --repo) repo="$2" ;;
      --feature) feature="$2" ;;
    esac
    shift 2
  done

  command -v tmux >/dev/null 2>&1 || fleet_add_die "tmux is not installed"
  [[ "$count" =~ ^[1-9][0-9]*$ ]] || fleet_add_die "--agents must be a positive number, got: $count"
  if [ -n "$name" ]; then
    [ "$count" = 1 ] || fleet_add_die "--name only works when adding one agent"
    # The name is one line of a file that tmux prints in the pane border.
    case "$name" in
      *$'\n'* | *"#"*) fleet_add_die "--name cannot contain a line break or #" ;;
    esac
    [ "${#name}" -le 40 ] || fleet_add_die "--name is longer than 40 characters"
  fi

  if [ -z "$session" ]; then
    session=$(fleet_add_default_session) || exit 2
  fi
  fleet_valid_session "$session" || fleet_add_die "not a fleet session name: $session"
  tmux has-session -t "=$session" 2>/dev/null || fleet_add_die "no such tmux session: $session"
  state=$(fleet_state_dir "$session") || exit 2
  [ -f "$state/names/0" ] || fleet_add_die "$session is not a fleet"

  # Where the new agents work: --repo, else where the fleet was launched,
  # else (fleets started by an older launcher) where its first agent is.
  if [ -z "$repo" ]; then
    repo=$(cat "$state/repo" 2>/dev/null)
  fi
  if [ -z "$repo" ] || [ ! -d "$repo" ]; then
    repo=$(tmux display-message -p -t "$session:0.1" '#{pane_current_path}' 2>/dev/null)
  fi
  if [ -z "$repo" ] || [ ! -d "$repo" ]; then
    fleet_add_die "cannot tell where the fleet works, pass --repo"
  fi
  repo=$(cd "$repo" && pwd)
  case "$repo" in
    *"'"*) fleet_add_die "the directory cannot contain a single quote: $repo" ;;
  esac

  if [ -f "$state/isolate" ]; then
    isolate=1
  fi

  if [ -n "$feature" ]; then
    brief="Feature:
$feature"
  else
    brief="General development session."
  fi

  for ((i = 0; i < count; i++)); do
    workdir="$repo"
    if [ "$isolate" = 1 ]; then
      tree=$(fleet_add_worktree "$session" "$repo") || exit 1
      workdir="$tree"
    fi
    prompt="You are an autonomous coding agent.

Workspace:
$workdir

$brief

You joined a fleet of agents that is already running.

Awaiting user instruction."
    idx=$(fleet_add_agent "$session" "$name" "$workdir" "$prompt") || exit 1
    echo "Added $(cat "$state/names/$idx") as agent $idx in $session"
  done
}
