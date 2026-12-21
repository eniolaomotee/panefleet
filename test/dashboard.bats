#!/usr/bin/env bats
# Tests for the live dashboard: the text helpers in lib/dashboard.sh, and one
# frame of fleet-monitor rendered against a real tmux server.

setup() {
  ROOT="$BATS_TEST_DIRNAME/.."
  BIN="$ROOT/bin"
  WORK="$(mktemp -d)"
  export XDG_STATE_HOME="$WORK/state"
  # shellcheck source=../lib/dashboard.sh
  . "$ROOT/lib/dashboard.sh"
  # shellcheck source=../lib/claude.sh
  . "$ROOT/lib/claude.sh"
}

teardown() {
  if [ -n "${E2E_TMPDIR:-}" ]; then
    TMUX_TMPDIR="$E2E_TMPDIR" tmux kill-server 2>/dev/null || true
    rm -rf "$E2E_TMPDIR"
  fi
  rm -rf "$WORK"
}

# Start a private tmux server with a monitor pane and two fake agents working
# in a small git repo. The agents print what Claude Code would show.
start_fleet() {
  # The socket path has a length limit, so keep the directory name short.
  E2E_TMPDIR="$(mktemp -d /tmp/pf.XXXXXX)"
  export TMUX_TMPDIR="$E2E_TMPDIR"
  unset TMUX
  SESSION="fleet-4242"
  REPO="$WORK/demo-repo"
  mkdir -p "$REPO"
  git -C "$REPO" init -q -b main
  git -C "$REPO" -c user.name=t -c user.email=t@example.com \
    commit -q --allow-empty -m "feat: first commit"
  echo draft > "$REPO/notes.txt"

  tmux new-session -d -s "$SESSION" -x 120 -y 40 -c "$REPO"
  tmux split-window -t "$SESSION:0" -c "$REPO" \
    "printf '⏺ Reading files\n\n✳ Pondering… (12s · esc to interrupt)\n'; sleep 60"
  tmux split-window -t "$SESSION:0" -c "$REPO" \
    "printf ' Do you want to proceed?\n ❯ 1. Yes\n Esc to cancel\n'; sleep 60"
  wait_for_pane "$SESSION:0.1" "esc to interrupt"
  wait_for_pane "$SESSION:0.2" "Esc to cancel"
}

# Wait until a pane shows some text. A fixed sleep is not enough on a slow
# machine: the pane's command may not have printed yet.
wait_for_pane() {
  local target="$1" text="$2"
  for _ in $(seq 1 100); do
    tmux capture-pane -p -t "$target" 2>/dev/null | grep -qF "$text" && return 0
    sleep 0.1
  done
  echo "pane $target never showed: $text"
  tmux capture-pane -p -t "$target"
  return 1
}

@test "pane state: a running turn is working" {
  run fleet_pane_state "⏺ Reading files
✳ Pondering… (12s · esc to interrupt)"
  [ "$output" = "working" ]
}

@test "pane state: a permission prompt is waiting" {
  run fleet_pane_state " Do you want to make this edit?
 ❯ 1. Yes
 Esc to cancel"
  [ "$output" = "waiting" ]
}

@test "pane state: a finished turn, a shell and an empty pane are idle" {
  run fleet_pane_state "✻ Churned for 12s · done 10:12 PM
❯ "
  [ "$output" = "idle" ]
  run fleet_pane_state "user@host repo % ls"
  [ "$output" = "idle" ]
  run fleet_pane_state ""
  [ "$output" = "idle" ]
}

@test "pane activity: the latest step while working, else the spinner line" {
  run fleet_pane_activity "⏺ Reading files
✻ Crunching… (10s · thought for 1s)
  ⏵⏵ auto mode on · esc to interrupt" working
  [ "$output" = "⏺ Reading files" ]
  run fleet_pane_activity "   ✳ Pondering…   (12s · esc to interrupt)  " working
  [ "$output" = "✳ Pondering… (12s · esc to interrupt)" ]
}

@test "pane activity: the last message when idle, then the finished line" {
  run fleet_pane_activity "⏺ First message
⏺ Second message
✻ Baked for 3s" idle
  [ "$output" = "⏺ Second message" ]
  run fleet_pane_activity "some output
✻ Baked for 3s" idle
  [ "$output" = "✻ Baked for 3s" ]
  run fleet_pane_activity "plain shell output" idle
  [ -z "$output" ]
}

@test "pane task: the hostname is not a task, an agent's title is" {
  run fleet_pane_task "box.local" "box.local"
  [ -z "$output" ]
  run fleet_pane_task "box" "box.local"
  [ -z "$output" ]
  run fleet_pane_task "✳ Fix the login redirect" "box.local"
  [ "$output" = "Fix the login redirect" ]
}

@test "age is formatted in the largest whole unit" {
  [ "$(fleet_age 42)" = "42s" ]
  [ "$(fleet_age 300)" = "5m" ]
  [ "$(fleet_age 7200)" = "2h" ]
  [ "$(fleet_age 172800)" = "2d" ]
  [ -z "$(fleet_age nope)" ]
}

@test "git summary counts staged, modified and new files" {
  REPO="$WORK/repo"
  mkdir -p "$REPO"
  git -C "$REPO" init -q -b main
  echo one > "$REPO/a.txt"
  echo one > "$REPO/b.txt"
  git -C "$REPO" add a.txt b.txt
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q -m init
  echo two > "$REPO/a.txt"
  echo two > "$REPO/b.txt"
  git -C "$REPO" add b.txt
  echo new > "$REPO/c.txt"

  run fleet_git_summary "$REPO"
  [ "$status" -eq 0 ]
  [ "$output" = "main 1 1 1 0 0" ]
}

@test "git summary fails outside a repo" {
  run fleet_git_summary "$WORK"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "git graph prints at most the requested number of lines" {
  REPO="$WORK/repo"
  mkdir -p "$REPO"
  git -C "$REPO" init -q -b main
  for n in 1 2 3; do
    git -C "$REPO" -c user.name=t -c user.email=t@example.com \
      commit -q --allow-empty -m "commit $n"
  done
  run fleet_git_graph "$REPO" 2
  [ "${#lines[@]}" -eq 2 ]
  [[ "${lines[0]}" == *"commit 3"* ]]
}

@test "monitor --once shows each agent's state, the repo and its graph" {
  start_fleet
  # Pane labels come from the state dir, as the launcher writes them.
  (umask 077 && mkdir -p "$XDG_STATE_HOME/panefleet/$SESSION/names")
  echo "api-agent" > "$XDG_STATE_HOME/panefleet/$SESSION/names/1"

  run "$BIN/fleet-monitor" "$SESSION" --once
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"2 agents · 1 working · 1 need you"* ]]
  [[ "$output" == *"[1] ● working"*"api-agent"* ]]
  [[ "$output" == *"⏺ Reading files"* ]]
  [[ "$output" == *"[2] ◆ needs you"* ]]
  [[ "$output" == *"Do you want to proceed?"* ]]
  [[ "$output" == *"demo-repo  main"*"1 new"* ]]
  [[ "$output" == *"?? notes.txt"* ]]
  [[ "$output" == *"(HEAD -> main) feat: first commit"* ]]
  # Not a terminal, so no escape sequences.
  [[ "$output" != *$'\033'* ]]
}

@test "monitor --once does not touch tmux key bindings" {
  start_fleet
  before=$(tmux list-keys)
  run "$BIN/fleet-monitor" "$SESSION" --once
  [ "$status" -eq 0 ]
  [ "$(tmux list-keys)" = "$before" ]
  [ -z "$(tmux show-options -t "$SESSION" -v @panefleet 2>/dev/null)" ]
}

@test "monitor --once fails for a session that does not exist" {
  start_fleet
  run "$BIN/fleet-monitor" "fleet-1" --once
  [ "$status" -eq 1 ]
  [[ "$output" == *"no such session"* ]]
}

# A Claude config dir with one session running in pane %7 of fleet-4242.
fake_claude_dir() {
  export CLAUDE_CONFIG_DIR="$WORK/claude"
  mkdir -p "$CLAUDE_CONFIG_DIR/sessions" "$CLAUDE_CONFIG_DIR/projects/-demo"
  echo '{"sessionId":"old-1","tmux":"fleet-4242:@1.%7","updatedAt":100}' \
    > "$CLAUDE_CONFIG_DIR/sessions/10.json"
  echo '{"sessionId":"new-2","tmux":"fleet-4242:@1.%7","updatedAt":200}' \
    > "$CLAUDE_CONFIG_DIR/sessions/11.json"
  echo '{"sessionId":"other-3","tmux":"fleet-9:@1.%7","updatedAt":300}' \
    > "$CLAUDE_CONFIG_DIR/sessions/12.json"
  cat > "$CLAUDE_CONFIG_DIR/projects/-demo/new-2.jsonl" <<'JSONL'
{"type":"user","timestamp":"2026-12-09T21:40:00.000Z","message":{"role":"user","content":"fix the login bug"}}
{"type":"user","isMeta":true,"message":{"role":"user","content":"hidden meta text"}}
{"type":"user","message":{"role":"user","content":"<system-reminder>hidden reminder</system-reminder>"}}
{"type":"assistant","message":{"role":"assistant","content":[{"type":"thinking","thinking":"hidden thought"},{"type":"tool_use","name":"Bash","input":{"command":"pytest -q","description":"Run the tests"}}]}}
{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"hidden tool output"}]}}
{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"All tests pass."}]}}
{"type":"mode","value":"hidden"}
JSONL
}

@test "transcript lookup picks the newest session in that pane of that fleet" {
  fake_claude_dir
  run fleet_claude_transcript fleet-4242 %7
  [ "$status" -eq 0 ]
  [ "$output" = "$CLAUDE_CONFIG_DIR/projects/-demo/new-2.jsonl" ]
}

@test "transcript lookup fails for a pane with no Claude session" {
  fake_claude_dir
  run fleet_claude_transcript fleet-4242 %8
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  CLAUDE_CONFIG_DIR="$WORK/nowhere" run fleet_claude_transcript fleet-4242 %7
  [ "$status" -ne 0 ]
}

@test "transcript renders prompts, replies and tool calls, and nothing else" {
  fake_claude_dir
  run fleet_render_transcript "$CLAUDE_CONFIG_DIR/projects/-demo/new-2.jsonl"
  [ "$status" -eq 0 ]
  [[ "$output" == *" ❯ fix the login bug"* ]]
  [[ "$output" == *"  ⎿ Bash: Run the tests"* ]]
  [[ "$output" == *"⏺ All tests pass."* ]]
  [[ "$output" != *"hidden"* ]]
  [[ "$output" != *$'\033'* ]]
}
