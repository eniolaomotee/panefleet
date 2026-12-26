#!/usr/bin/env bats
# Tests for the launcher's flags (issue #18).
#
# The end-to-end tests run the real launcher, monitor and relay against a real
# tmux server on a private socket. Agent panes run a stand-in for `claude`
# that records the prompt and working directory it was given. HOME points at
# an empty directory and SHELL is /bin/sh, so no shell or tmux config from the
# developer's machine is read, and PATH cannot reach a real `claude`.

setup() {
  ROOT="$BATS_TEST_DIRNAME/.."
  BIN="$ROOT/bin"
  WORK="$(mktemp -d)"
  STUB="$WORK/stub"
  OUT="$WORK/out"
  mkdir -p "$STUB" "$OUT" "$WORK/home" "$WORK/project"
  export HOME="$WORK/home"
  export SHELL=/bin/sh
  export TMUX_TMPDIR="$WORK"
  export XDG_STATE_HOME="$WORK/state"
  unset TMUX ENV
  BASE="$XDG_STATE_HOME/panefleet"

  cat > "$STUB/claude" <<STUBEOF
#!/bin/sh
cat > "$OUT/prompt-\$\$.txt"
pwd > "$OUT/cwd-\$\$.txt"
STUBEOF
  chmod +x "$STUB/claude"
  cd "$WORK/project" || return 1
}

teardown() {
  if command -v tmux >/dev/null; then
    tmux kill-server 2>/dev/null || true
  fi
  rm -rf "$WORK"
}

need_tmux() {
  command -v tmux >/dev/null || skip "tmux not installed"
  TMUX_DIR="$(dirname "$(command -v tmux)")"
  GIT_DIR_ON_PATH="$(dirname "$(command -v git)")"
  SAFE_PATH="$STUB:$BIN:$TMUX_DIR:$GIT_DIR_ON_PATH:/usr/bin:/bin"
}

# Launch with flags and wait until every agent's stand-in has run.
launch() {
  local expected="$1"
  shift
  PATH="$SAFE_PATH" run "$BIN/fleet" --no-attach "$@"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  SESSION="${lines[${#lines[@]} - 1]}"
  for _ in $(seq 1 100); do
    [ "$(find "$OUT" -name 'prompt-*.txt' | wc -l | tr -d ' ')" -ge "$expected" ] && return 0
    sleep 0.1
  done
  echo "only $(find "$OUT" -name 'prompt-*.txt' | wc -l) of $expected agents started"
  return 1
}

refute() {
  if "$@"; then
    echo "expected to fail: $*"
    return 1
  fi
}

write_plan() {
  cat > "$WORK/project/plan.md" <<'PLANEOF'
# Plan

### Phase 1: Schema
Create the tables.

### Phase 2: API
Expose the endpoints.

### Phase 3: API docs
Write them up.
PLANEOF
}

# ── help and validation: nothing here may touch tmux ──

@test "--help prints usage and exits 0" {
  run "$BIN/fleet" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: fleet"* ]]
  [[ "$output" == *"--agents"* ]]
}

@test "invalid options fail with exit 2 before any session is created" {
  # A tmux that records being called: validation must never reach it.
  printf '#!/bin/sh\necho called >> "%s/tmux-called"\n' "$WORK" > "$STUB/tmux"
  chmod +x "$STUB/tmux"
  write_plan
  while IFS='|' read -r args expected; do
    # shellcheck disable=SC2086  # split the argument string into words
    PATH="$STUB:$PATH" run "$BIN/fleet" $args
    [ "$status" -eq 2 ] || { echo "'$args' exited $status: $output"; return 1; }
    [[ "$output" == *"$expected"* ]] || { echo "'$args' printed: $output"; return 1; }
  done <<'CASES'
--bogus|unknown option: --bogus
--agents|option --agents needs a value
--agents 0|--agents must be a positive number
--agents two|--agents must be a positive number
--repo /no/such/dir|--repo is not a directory
--phase x|--phase needs --plan
--plan missing.md|--plan is not a file
--plan plan.md --feature x|cannot be combined
--plan plan.md --phase Nope|matches no heading
--plan plan.md --phase API|matches more than one heading
--worktree -x|not a usable branch name
--worktree wt --feature x|cannot be combined
CASES
  [ ! -e "$WORK/tmux-called" ]
}

@test "a plan without phase headings is rejected" {
  echo "# Just notes" > "$WORK/project/notes.md"
  run "$BIN/fleet" --plan notes.md
  [ "$status" -eq 2 ]
  [[ "$output" == *"no '### Phase' headings"* ]]
}

@test "flag mode does not need fzf or bat" {
  need_tmux
  refute test -e "$STUB/fzf"
  # SAFE_PATH has no fzf or bat unless the system dirs happen to hold them.
  launch 1 --agents 1
  [ -n "$SESSION" ]
}

# ── end to end ──

@test "--agents launches that many agents in the current directory" {
  need_tmux
  launch 2 --agents 2
  [[ "$SESSION" =~ ^fleet-[0-9]+$ ]]

  # Monitor pane plus two agent panes.
  [ "$(tmux list-panes -t "$SESSION:0" | wc -l | tr -d ' ')" = "3" ]
  [ "$(cat "$BASE/$SESSION/names/1")" = "Agent-1" ]
  [ "$(cat "$BASE/$SESSION/names/2")" = "Agent-2" ]
  [ "$(cat "$BASE/$SESSION/name")" = "project" ]

  # Each agent got the general prompt, in the project directory.
  for f in "$OUT"/prompt-*.txt; do
    grep -q 'General development session' "$f"
  done
  for f in "$OUT"/cwd-*.txt; do
    [ "$(cd "$(cat "$f")" && pwd -P)" = "$(pwd -P)" ]
  done

  # The monitor came up in pane 0: it is what writes the mouse preference,
  # and its dashboard is on screen with the key hints on the last row.
  for _ in $(seq 1 50); do
    [ -f "$BASE/$SESSION/mouse-pref" ] && break
    sleep 0.1
  done
  [ -f "$BASE/$SESSION/mouse-pref" ]
  for _ in $(seq 1 30); do
    tmux capture-pane -p -t "$SESSION:0.0" > "$WORK/monitor.txt"
    grep -q '1-9 zoom' "$WORK/monitor.txt" && break
    sleep 0.1
  done
  grep -q 'Fleet Control Center' "$WORK/monitor.txt"
  grep -q '1-9 zoom' "$WORK/monitor.txt"
}

@test "--repo and --name set the working directory and the fleet name" {
  need_tmux
  mkdir "$WORK/other repo"
  launch 1 --repo "$WORK/other repo" --name billing
  [ "$(cat "$BASE/$SESSION/name")" = "billing" ]
  [ "$(cd "$(cat "$OUT"/cwd-*.txt)" && pwd -P)" = "$(cd "$WORK/other repo" && pwd -P)" ]
}

@test "--feature briefs every agent on the feature" {
  need_tmux
  launch 2 --feature "CSV export" --agents 2
  for f in "$OUT"/prompt-*.txt; do
    grep -q '^CSV export$' "$f"
  done
}

@test "--plan with --phase briefs agents on that phase only" {
  need_tmux
  write_plan
  launch 2 --plan plan.md --phase "Phase 2" --agents 2
  [ "$(cat "$BASE/$SESSION/names/1")" = "Phase 2: API-A1" ]
  [ "$(cat "$BASE/$SESSION/names/2")" = "Phase 2: API-A2" ]
  for f in "$OUT"/prompt-*.txt; do
    grep -q 'Expose the endpoints.' "$f"
    refute grep -q 'Create the tables.' "$f"
    refute grep -q 'Write them up.' "$f"
  done
}

@test "--plan without --phase launches one group per phase" {
  need_tmux
  write_plan
  launch 3 --plan plan.md
  [ "$(tmux list-panes -t "$SESSION:0" | wc -l | tr -d ' ')" = "4" ]
  [ "$(cat "$BASE/$SESSION/names/1")" = "Phase 1: Schema-A1" ]
  [ "$(cat "$BASE/$SESSION/names/3")" = "Phase 3: API docs-A1" ]
}

@test "--worktree creates the worktree and runs the agent inside it" {
  need_tmux
  git init -q -b main .
  git -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  launch 1 --worktree feature/login
  [ -d "$WORK/wt-feature-login" ]
  [ "$(git -C "$WORK/wt-feature-login" branch --show-current)" = "feature/login" ]
  [ "$(cd "$(cat "$OUT"/cwd-*.txt)" && pwd -P)" = "$(cd "$WORK/wt-feature-login" && pwd -P)" ]
}

@test "a failed worktree leaves no session and no state behind" {
  need_tmux
  # Not a git repository, so `git worktree add` fails.
  PATH="$SAFE_PATH" run "$BIN/fleet" --no-attach --worktree nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not create worktree"* ]]
  refute tmux has-session 2>/dev/null
  [ -z "$(find "$BASE" -mindepth 1 -maxdepth 1 -name 'fleet-*' 2>/dev/null)" ]
}

@test "killing the session removes its state" {
  need_tmux
  launch 1 --agents 1
  [ -d "$BASE/$SESSION" ]
  # Give the relay a moment to start in the monitor pane.
  sleep 1.5
  tmux kill-session -t "$SESSION"
  for _ in $(seq 1 50); do
    [ ! -e "$BASE/$SESSION" ] && break
    sleep 0.1
  done
  [ ! -e "$BASE/$SESSION" ]
}

@test "--isolate gives every agent its own worktree and branch" {
  need_tmux
  git init -q -b main
  git -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  launch 2 --agents 2 --isolate
  ID="${SESSION#fleet-}"
  for n in 1 2; do
    TREE="$WORK/wt-project-$ID-$n"
    [ -d "$TREE" ]
    [ "$(git -C "$TREE" branch --show-current)" = "fleet-$ID-$n" ]
  done
  # Each agent started in a different worktree, none in the main checkout.
  [ "$(cat "$OUT"/cwd-*.txt | sort -u | wc -l | tr -d ' ')" = "2" ]
  refute grep -qx "$(pwd -P)" "$OUT"/cwd-*.txt
}

@test "--isolate is refused outside a git repo, with --worktree, or without a commit" {
  run "$BIN/fleet" --agents 2 --isolate --no-attach
  [ "$status" -eq 2 ]
  [[ "$output" == *"inside a git repo"* ]]

  git init -q -b main
  run "$BIN/fleet" --agents 2 --isolate --no-attach
  [ "$status" -eq 2 ]
  [[ "$output" == *"at least one commit"* ]]

  run "$BIN/fleet" --agents 2 --isolate --worktree x --no-attach
  [ "$status" -eq 2 ]
  [[ "$output" == *"cannot be combined"* ]]
  [ ! -d "$BASE" ]
}

# Wait until this many agent stand-ins have run.
wait_agents() {
  for _ in $(seq 1 100); do
    [ "$(find "$OUT" -name 'prompt-*.txt' | wc -l | tr -d ' ')" -ge "$1" ] && return 0
    sleep 0.1
  done
  echo "only $(find "$OUT" -name 'prompt-*.txt' | wc -l) of $1 agents started"
  return 1
}

@test "add: a new agent joins the running fleet with a name, a log and a prompt" {
  need_tmux
  launch 2 --agents 2
  WIDTH=$(tmux display-message -p -t "$SESSION:0.0" '#{pane_width}')

  PATH="$SAFE_PATH" run "$BIN/fleet" add
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Added Agent-3 as agent 3 in $SESSION"* ]]
  wait_agents 3

  [ "$(tmux list-panes -t "$SESSION:0" | wc -l | tr -d ' ')" = "4" ]
  [ "$(cat "$BASE/$SESSION/names/3")" = "Agent-3" ]
  [ -f "$BASE/$SESSION/agent-3.log" ]
  # The monitor pane keeps its width.
  [ "$(tmux display-message -p -t "$SESSION:0.0" '#{pane_width}')" = "$WIDTH" ]
  # The new agent was briefed and started in the fleet's directory.
  grep -lq 'joined a fleet' "$OUT"/prompt-*.txt
  [ "$(cat "$OUT"/cwd-*.txt | sort -u | wc -l | tr -d ' ')" = "1" ]
}

@test "add: --name, --agents and --feature" {
  need_tmux
  launch 1 --agents 1
  PATH="$SAFE_PATH" run "$BIN/fleet" add --session "$SESSION" --name Reviewer --feature "CSV export"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$BASE/$SESSION/names/2")" = "Reviewer" ]
  PATH="$SAFE_PATH" run "$BIN/fleet" add --agents 2
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  wait_agents 4
  [ "$(tmux list-panes -t "$SESSION:0" | wc -l | tr -d ' ')" = "5" ]
  [ "$(cat "$BASE/$SESSION/names/4")" = "Agent-4" ]
  grep -lq 'CSV export' "$OUT"/prompt-*.txt
}

@test "add: in an isolated fleet the new agent gets its own worktree and branch" {
  need_tmux
  git init -q -b main
  git -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  launch 2 --agents 2 --isolate
  ID="${SESSION#fleet-}"
  PATH="$SAFE_PATH" run "$BIN/fleet" add
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  wait_agents 3
  TREE="$WORK/wt-project-$ID-3"
  [ -d "$TREE" ]
  [ "$(git -C "$TREE" branch --show-current)" = "fleet-$ID-3" ]
  [ "$(cat "$OUT"/cwd-*.txt | sort -u | wc -l | tr -d ' ')" = "3" ]
}

@test "add: refused with no fleet, a bad session, or a bad option" {
  need_tmux
  PATH="$SAFE_PATH" run "$BIN/fleet" add
  [ "$status" -eq 2 ]
  [[ "$output" == *"no fleet is running"* ]]
  PATH="$SAFE_PATH" run "$BIN/fleet" add --session nope
  [ "$status" -eq 2 ]
  PATH="$SAFE_PATH" run "$BIN/fleet" add --agents 2 --name Two
  [ "$status" -eq 2 ]
  PATH="$SAFE_PATH" run "$BIN/fleet" add --bogus
  [ "$status" -eq 2 ]
  PATH="$SAFE_PATH" run "$BIN/fleet" add --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: fleet add"* ]]
}

@test "add: with two fleets running, --session is required" {
  need_tmux
  launch 1 --agents 1
  FIRST="$SESSION"
  launch 2 --agents 1
  PATH="$SAFE_PATH" run "$BIN/fleet" add
  [ "$status" -eq 2 ]
  [[ "$output" == *"--session"* ]]
  PATH="$SAFE_PATH" run "$BIN/fleet" add --session "$FIRST"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(tmux list-panes -t "$FIRST:0" | wc -l | tr -d ' ')" = "3" ]
}

@test "remove: the agent's pane closes and later agents keep their names and logs" {
  need_tmux
  launch 3 --agents 3
  PATH="$SAFE_PATH" run "$BIN/fleet" add --name Reviewer
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  wait_agents 4
  WIDTH=$(tmux display-message -p -t "$SESSION:0.0" '#{pane_width}')
  LAST_PANE=$(tmux display-message -p -t "$SESSION:0.4" '#{pane_id}')
  echo "from agent three" >> "$BASE/$SESSION/agent-3.log"

  PATH="$SAFE_PATH" run "$BIN/fleet" remove 2
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Removed Agent-2 from $SESSION"* ]]

  # Monitor plus three agents, and the monitor keeps its width.
  [ "$(tmux list-panes -t "$SESSION:0" | wc -l | tr -d ' ')" = "4" ]
  [ "$(tmux display-message -p -t "$SESSION:0.0" '#{pane_width}')" = "$WIDTH" ]
  # Names and logs moved down with their panes.
  [ "$(cat "$BASE/$SESSION/names/1")" = "Agent-1" ]
  [ "$(cat "$BASE/$SESSION/names/2")" = "Agent-3" ]
  [ "$(cat "$BASE/$SESSION/names/3")" = "Reviewer" ]
  [ ! -e "$BASE/$SESSION/names/4" ]
  grep -q 'from agent three' "$BASE/$SESSION/agent-2.log"
  [ ! -e "$BASE/$SESSION/agent-4.log" ]
  [ "$(tmux display-message -p -t "$SESSION:0.3" '#{pane_id}')" = "$LAST_PANE" ]

  # By name.
  PATH="$SAFE_PATH" run "$BIN/fleet" remove Reviewer --session "$SESSION"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(tmux list-panes -t "$SESSION:0" | wc -l | tr -d ' ')" = "3" ]
  [ ! -e "$BASE/$SESSION/names/3" ]
}

@test "remove: an isolated agent's worktree and branch are kept" {
  need_tmux
  git init -q -b main
  git -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  launch 2 --agents 2 --isolate
  ID="${SESSION#fleet-}"
  PATH="$SAFE_PATH" run "$BIN/fleet" remove 2
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Its worktree is kept"* ]]
  [[ "$output" == *"fleet-$ID-2"* ]]
  [ -d "$WORK/wt-project-$ID-2" ]
  git rev-parse --verify -q "refs/heads/fleet-$ID-2"

  # An agent added afterwards does not reuse the kept worktree's number.
  PATH="$SAFE_PATH" run "$BIN/fleet" add
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -d "$WORK/wt-project-$ID-3" ]
}

@test "remove: refused for the last agent, an unknown agent, or the monitor pane" {
  need_tmux
  PATH="$SAFE_PATH" run "$BIN/fleet" remove 1
  [ "$status" -eq 2 ]
  launch 2 --agents 2
  PATH="$SAFE_PATH" run "$BIN/fleet" remove
  [ "$status" -eq 2 ]
  PATH="$SAFE_PATH" run "$BIN/fleet" remove 0
  [ "$status" -eq 2 ]
  PATH="$SAFE_PATH" run "$BIN/fleet" remove 7
  [ "$status" -eq 2 ]
  PATH="$SAFE_PATH" run "$BIN/fleet" remove Nobody
  [ "$status" -eq 2 ]
  PATH="$SAFE_PATH" run "$BIN/fleet" remove --help
  [ "$status" -eq 0 ]
  [ "$(tmux list-panes -t "$SESSION:0" | wc -l | tr -d ' ')" = "3" ]
  PATH="$SAFE_PATH" run "$BIN/fleet" remove 1
  [ "$status" -eq 0 ]
  PATH="$SAFE_PATH" run "$BIN/fleet" remove 1
  [ "$status" -eq 2 ]
  [[ "$output" == *"last agent"* ]]
  [ "$(tmux list-panes -t "$SESSION:0" | wc -l | tr -d ' ')" = "2" ]
}
