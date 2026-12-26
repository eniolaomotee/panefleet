#!/usr/bin/env bats
# Tests for the parts of the control center that act on agents. The helpers
# are tested as plain functions; single frames of the monitor are rendered
# against a real tmux server on a private socket.

setup() {
  ROOT="$BATS_TEST_DIRNAME/.."
  BIN="$ROOT/bin"
  WORK="$(mktemp -d)"
  export XDG_STATE_HOME="$WORK/state"
  export CLAUDE_CONFIG_DIR="$WORK/claude"
  # Never raise a real desktop notification from a test.
  export FLEET_NOTIFY=0
  mkdir -p "$CLAUDE_CONFIG_DIR/sessions" "$CLAUDE_CONFIG_DIR/projects/-demo"
  # shellcheck source=../lib/state.sh
  . "$ROOT/lib/state.sh"
  # shellcheck source=../lib/dashboard.sh
  . "$ROOT/lib/dashboard.sh"
  # shellcheck source=../lib/claude.sh
  . "$ROOT/lib/claude.sh"
  # shellcheck source=../lib/notify.sh
  . "$ROOT/lib/notify.sh"
  # shellcheck source=../lib/queue.sh
  . "$ROOT/lib/queue.sh"
  # shellcheck source=../lib/pr.sh
  . "$ROOT/lib/pr.sh"
}

teardown() {
  if [ -n "${E2E_TMPDIR:-}" ]; then
    TMUX_TMPDIR="$E2E_TMPDIR" tmux kill-server 2>/dev/null || true
    rm -rf "$E2E_TMPDIR"
  fi
  rm -rf "$WORK"
}

write_transcript() {
  cat > "$CLAUDE_CONFIG_DIR/projects/-demo/$1.jsonl" <<'JSONL'
{"type":"user","timestamp":"2026-12-09T21:40:00.000Z","message":{"role":"user","content":"fix the login bug"}}
{"type":"assistant","message":{"id":"m1","role":"assistant","usage":{"input_tokens":10,"output_tokens":100,"cache_read_input_tokens":1000,"cache_creation_input_tokens":0},"content":[{"type":"thinking","thinking":"x"}]}}
{"type":"assistant","message":{"id":"m1","role":"assistant","usage":{"input_tokens":10,"output_tokens":100,"cache_read_input_tokens":1000,"cache_creation_input_tokens":0},"content":[{"type":"tool_use","name":"Bash","input":{"command":"pytest"}}]}}
{"type":"assistant","isSidechain":true,"message":{"id":"side","role":"assistant","usage":{"input_tokens":9,"output_tokens":999,"cache_read_input_tokens":9},"content":[{"type":"text","text":"subagent"}]}}
{"type":"pr-link","prUrl":"https://github.com/o/r/pull/7"}
{"type":"assistant","message":{"id":"m2","role":"assistant","usage":{"input_tokens":5,"output_tokens":50,"cache_read_input_tokens":2000,"cache_creation_input_tokens":500},"content":[{"type":"text","text":"All tests pass."}]}}
JSONL
}

@test "sessions: one line per pane of this fleet, newest session wins" {
  echo '{"sessionId":"old-1","tmux":"fleet-7:@1.%3","updatedAt":100,"status":"busy"}' > "$CLAUDE_CONFIG_DIR/sessions/1.json"
  echo '{"sessionId":"new-2","tmux":"fleet-7:@1.%3","updatedAt":200,"status":"idle"}' > "$CLAUDE_CONFIG_DIR/sessions/2.json"
  echo '{"sessionId":"s-3","tmux":"fleet-7:@1.%4","updatedAt":150,"status":"busy"}' > "$CLAUDE_CONFIG_DIR/sessions/3.json"
  echo '{"sessionId":"s-4","tmux":"fleet-77:@1.%3","updatedAt":999,"status":"busy"}' > "$CLAUDE_CONFIG_DIR/sessions/4.json"
  echo '{"sessionId":"s-5","updatedAt":999,"status":"busy"}' > "$CLAUDE_CONFIG_DIR/sessions/5.json"
  run fleet_claude_sessions fleet-7
  [ "$status" -eq 0 ]
  [ "$(sort <<< "$output")" = "%3 idle new-2
%4 busy s-3" ]
}

@test "sessions: a session id that is not a plain id is ignored" {
  echo '{"sessionId":"../../etc","tmux":"fleet-7:@1.%3","updatedAt":1,"status":"idle"}' > "$CLAUDE_CONFIG_DIR/sessions/1.json"
  run fleet_claude_sessions fleet-7
  [ -z "$output" ]
  run fleet_claude_transcript_by_id "../../etc"
  [ "$status" -ne 0 ]
}

@test "usage: context is the last request, output counts each reply once" {
  write_transcript s-1
  run fleet_usage "$CLAUDE_CONFIG_DIR/projects/-demo/s-1.jsonl"
  [ "$output" = "2505 150" ]
}

@test "tokens are shortened to k and M" {
  [ "$(fleet_tokens 850)" = "850" ]
  [ "$(fleet_tokens 12999)" = "12k" ]
  [ "$(fleet_tokens 1250000)" = "1.2M" ]
  [ -z "$(fleet_tokens x)" ]
}

@test "digest lists asks, tool calls, pull requests and the last message" {
  write_transcript s-1
  run fleet_digest_agent "$CLAUDE_CONFIG_DIR/projects/-demo/s-1.jsonl"
  [ "$status" -eq 0 ]
  [[ "$output" == *"**Asked (1):**"* ]]
  [[ "$output" == *"fix the login bug"* ]]
  [[ "$output" == *"**Tool calls:** 1"* ]]
  [[ "$output" == *"- https://github.com/o/r/pull/7"* ]]
  [[ "$output" == *"All tests pass."* ]]
  [[ "$output" != *"subagent"* ]]
}

@test "transition: alert when an agent starts waiting or finishes, not otherwise" {
  [ "$(fleet_transition working waiting)" = "needs" ]
  [ "$(fleet_transition idle waiting)" = "needs" ]
  [ "$(fleet_transition working idle)" = "done" ]
  [ -z "$(fleet_transition waiting idle)" ]
  [ -z "$(fleet_transition idle working)" ]
  [ -z "$(fleet_transition working working)" ]
  # First sighting is not a change.
  [ -z "$(fleet_transition "" waiting)" ]
}

# shellcheck disable=SC2016  # the literal $ signs are the point of the test
@test "notify runs FLEET_NOTIFY_CMD with the title and body as arguments" {
  printf '#!/bin/sh\nprintf "%%s|%%s\\n" "$1" "$2" > "%s/note.txt"\n' "$WORK" > "$WORK/hook"
  chmod +x "$WORK/hook"
  FLEET_NOTIFY_CMD="$WORK/hook" fleet_notify "api: Agent-1 needs you" 'say "hi"; rm -rf $HOME'
  for _ in $(seq 1 30); do
    [ -f "$WORK/note.txt" ] && break
    sleep 0.1
  done
  [ "$(cat "$WORK/note.txt")" = 'api: Agent-1 needs you|say "hi"; rm -rf $HOME' ]
}

@test "queue: add, list, pop in order, take by number" {
  Q="$WORK/tasks"
  [ "$(fleet_queue_count "$Q")" = "0" ]
  run fleet_queue_pop "$Q"
  [ "$status" -ne 0 ]

  fleet_queue_add "$Q" "first task"
  fleet_queue_add "$Q" "  second
task  "
  fleet_queue_add "$Q" "third task"
  run fleet_queue_add "$Q" "   "
  [ "$status" -ne 0 ]
  [ "$(fleet_queue_count "$Q")" = "3" ]
  [ "$(fleet_queue_list "$Q" | sed -n 2p)" = "2	second task" ]

  [ "$(fleet_queue_take "$Q" 2)" = "second task" ]
  [ "$(fleet_queue_pop "$Q")" = "first task" ]
  [ "$(fleet_queue_count "$Q")" = "1" ]
  run fleet_queue_take "$Q" 5
  [ "$status" -ne 0 ]
  run fleet_queue_take "$Q" "1;x"
  [ "$status" -ne 0 ]
  [ "$(cat "$Q")" = "third task" ]
}

@test "pr parse: passing, failing, running, none and draft" {
  pr() {
    printf '{"number":7,"state":"OPEN","isDraft":%s,"reviewDecision":"%s","url":"https://github.com/o/r/pull/7","statusCheckRollup":%s}' "$1" "$2" "$3" | fleet_pr_parse
  }
  [ "$(pr false APPROVED '[{"status":"COMPLETED","conclusion":"SUCCESS"}]')" = "7 OPEN pass APPROVED https://github.com/o/r/pull/7" ]
  [ "$(pr false "" '[{"status":"COMPLETED","conclusion":"SUCCESS"},{"status":"COMPLETED","conclusion":"FAILURE"}]')" = "7 OPEN fail - https://github.com/o/r/pull/7" ]
  [ "$(pr false "" '[{"status":"IN_PROGRESS","conclusion":""}]')" = "7 OPEN running - https://github.com/o/r/pull/7" ]
  [ "$(pr false "" '[{"state":"PENDING"}]')" = "7 OPEN running - https://github.com/o/r/pull/7" ]
  [ "$(pr true "" '[]')" = "7 DRAFT none - https://github.com/o/r/pull/7" ]
}

@test "pr parse: prints nothing for input that is not a pull request" {
  [ -z "$(echo 'no pull requests found' | fleet_pr_parse)" ]
  [ -z "$(echo '{"number":"7; rm","url":"https://x"}' | fleet_pr_parse)" ]
  [ -z "$(echo '{"number":7,"url":"javascript:alert(1)"}' | fleet_pr_parse)" ]
}

# Point tmux at a private server that teardown kills.
e2e_server() {
  E2E_TMPDIR="$(mktemp -d /tmp/pf.XXXXXX)"
  export TMUX_TMPDIR="$E2E_TMPDIR"
  unset TMUX
}

# A private tmux server with a monitor pane and one agent pane in a git repo.
# The agent's screen looks idle. Sets SESSION, REPO, PANE (the agent's id).
start_agent_fleet() {
  e2e_server
  SESSION="fleet-4343"
  REPO="$WORK/demo-repo"
  mkdir -p "$REPO"
  git -C "$REPO" init -q -b main
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  tmux new-session -d -s "$SESSION" -x 140 -y 40 -c "$REPO"
  tmux split-window -t "$SESSION:0" -c "$REPO" "printf '⏺ Refactoring the parser\n'; sleep 60"
  sleep 1
  PANE=$(tmux list-panes -t "$SESSION:0" -F '#{pane_index} #{pane_id}' | awk '$1 == 1 { print $2 }')
}

@test "monitor --once: Claude's session record sets the state, tokens are shown" {
  start_agent_fleet
  # The screen looks idle; only Claude's record says the agent is busy.
  echo "{\"sessionId\":\"s-1\",\"tmux\":\"$SESSION:@0.$PANE\",\"updatedAt\":1,\"status\":\"busy\"}" \
    > "$CLAUDE_CONFIG_DIR/sessions/1.json"
  write_transcript s-1

  run "$BIN/fleet-monitor" "$SESSION" --once
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 agent · 1 working"* ]]
  [[ "$output" == *"[1] ● working"* ]]
  [[ "$output" == *"ctx 2k · out 150"* ]]
  [[ "$output" == *"⏺ Refactoring the parser"* ]]
}

@test "monitor --once: without a session record the screen decides" {
  start_agent_fleet
  run "$BIN/fleet-monitor" "$SESSION" --once
  [ "$status" -eq 0 ]
  [[ "$output" == *"[1] ○ idle"* ]]
  [[ "$output" != *"ctx "* ]]
}

@test "monitor --once: the queue is counted and never handed out by a single frame" {
  start_agent_fleet
  export FLEET_TASKS="$WORK/tasks"
  fleet_queue_add "$FLEET_TASKS" "write the docs"
  run "$BIN/fleet-monitor" "$SESSION" --once
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 queued"* ]]
  [ "$(fleet_queue_count "$FLEET_TASKS")" = "1" ]
}

@test "monitor --once: a cached pull request status is shown on the repo line" {
  start_agent_fleet
  STATE=$(fleet_state_init "$SESSION")
  TOP=$(git -C "$REPO" rev-parse --show-toplevel)
  mkdir -p "$STATE/pr"
  echo "7 OPEN fail CHANGES_REQUESTED https://github.com/o/r/pull/7" \
    > "$STATE/pr/$(cksum <<< "$TOP" | cut -d' ' -f1)"
  run "$BIN/fleet-monitor" "$SESSION" --once
  [ "$status" -eq 0 ]
  [[ "$output" == *"PR #7 ✗ checks changes requested"* ]]
}

@test "y answers a waiting agent and p types a prompt into its pane" {
  e2e_server
  tmux new-session -d -s fleet-4444 -x 140 -y 40 "'$BIN/fleet-monitor' fleet-4444"
  tmux split-window -t fleet-4444:0 \
    "printf ' Do you want to proceed?\n Esc to cancel\n'; cat > '$WORK/typed.txt'"
  for _ in $(seq 1 100); do
    tmux capture-pane -p -t fleet-4444:0.0 | grep -q 'needs you' && break
    sleep 0.1
  done
  tmux capture-pane -p -t fleet-4444:0.0 | grep -q 'needs you'

  # y shows the question, the second y sends Enter to the agent.
  tmux send-keys -t fleet-4444:0.0 y
  for _ in $(seq 1 50); do
    tmux capture-pane -p -t fleet-4444:0.0 | grep -q 'accept the highlighted choice' && break
    sleep 0.1
  done
  [ ! -s "$WORK/typed.txt" ]
  tmux send-keys -t fleet-4444:0.0 y
  for _ in $(seq 1 50); do
    [ "$(wc -l < "$WORK/typed.txt" | tr -d ' ')" = "1" ] && break
    sleep 0.1
  done
  [ "$(wc -l < "$WORK/typed.txt" | tr -d ' ')" = "1" ]

  # With one agent, p goes straight to the text.
  sleep 1
  tmux send-keys -t fleet-4444:0.0 p
  for _ in $(seq 1 50); do
    tmux capture-pane -p -t fleet-4444:0.0 | grep -q 'Type the prompt' && break
    sleep 0.1
  done
  tmux send-keys -t fleet-4444:0.0 "run the tests" Enter
  for _ in $(seq 1 50); do
    grep -q '^run the tests$' "$WORK/typed.txt" && break
    sleep 0.1
  done
  grep -q '^run the tests$' "$WORK/typed.txt"
}

@test "a adds an agent to the running fleet from the monitor" {
  e2e_server
  mkdir -p "$WORK/stub"
  printf '#!/bin/sh\ncat > "%s/joined.txt"\n' "$WORK" > "$WORK/stub/claude"
  chmod +x "$WORK/stub/claude"
  PATH="$WORK/stub:$PATH" tmux new-session -d -s fleet-4445 -x 140 -y 40 -c "$WORK" \
    "'$BIN/fleet-monitor' fleet-4445"
  tmux split-window -t fleet-4445:0 -c "$WORK" "sleep 60"
  for _ in $(seq 1 100); do
    tmux capture-pane -p -t fleet-4445:0.0 | grep -q 'a add' && break
    sleep 0.1
  done
  # The launcher labels the monitor pane; `fleet add` looks for that label.
  echo "Control Center" > "$XDG_STATE_HOME/panefleet/fleet-4445/names/0"

  tmux send-keys -t fleet-4445:0.0 a
  for _ in $(seq 1 50); do
    tmux capture-pane -p -t fleet-4445:0.0 | grep -q 'Add an agent' && break
    sleep 0.1
  done
  tmux send-keys -t fleet-4445:0.0 "Reviewer" Enter
  for _ in $(seq 1 100); do
    [ -s "$WORK/joined.txt" ] && break
    sleep 0.1
  done
  grep -q 'joined a fleet' "$WORK/joined.txt"
  [ "$(tmux list-panes -t fleet-4445:0 | wc -l | tr -d ' ')" = "3" ]
  [ "$(cat "$XDG_STATE_HOME/panefleet/fleet-4445/names/2")" = "Reviewer" ]
  # The monitor lists the new agent on its next frame.
  for _ in $(seq 1 50); do
    tmux capture-pane -p -t fleet-4445:0.0 | grep -q 'Reviewer' && break
    sleep 0.1
  done
  tmux capture-pane -p -t fleet-4445:0.0 | grep -q 'Reviewer'
}

# Press x in the monitor, pick agent 1 and wait for the confirmation question.
ask_to_remove_first() {
  tmux send-keys -t fleet-4446:0.0 x
  for _ in $(seq 1 50); do
    tmux capture-pane -p -t fleet-4446:0.0 | grep -q 'Agent number' && break
    sleep 0.1
  done
  tmux send-keys -t fleet-4446:0.0 1
  for _ in $(seq 1 50); do
    tmux capture-pane -p -t fleet-4446:0.0 | grep -q 'Remove it?' && break
    sleep 0.1
  done
  tmux capture-pane -p -t fleet-4446:0.0 | grep -q 'Remove it?'
}

@test "x removes an agent from the monitor only after a yes" {
  e2e_server
  tmux new-session -d -s fleet-4446 -x 140 -y 40 -c "$WORK" "'$BIN/fleet-monitor' fleet-4446"
  tmux split-window -t fleet-4446:0 -c "$WORK" "sleep 60"
  tmux split-window -t fleet-4446:0 -c "$WORK" "sleep 61"
  for _ in $(seq 1 100); do
    tmux capture-pane -p -t fleet-4446:0.0 | grep -q 'x remove' && break
    sleep 0.1
  done
  NAMES="$XDG_STATE_HOME/panefleet/fleet-4446/names"
  echo "Control Center" > "$NAMES/0"
  echo "First" > "$NAMES/1"
  echo "Second" > "$NAMES/2"

  # Any key but y keeps the agent.
  ask_to_remove_first
  tmux send-keys -t fleet-4446:0.0 n
  sleep 1
  [ "$(tmux list-panes -t fleet-4446:0 | wc -l | tr -d ' ')" = "3" ]

  ask_to_remove_first
  tmux send-keys -t fleet-4446:0.0 y
  for _ in $(seq 1 50); do
    [ "$(tmux list-panes -t fleet-4446:0 | wc -l | tr -d ' ')" = "2" ] && break
    sleep 0.1
  done
  [ "$(tmux list-panes -t fleet-4446:0 | wc -l | tr -d ' ')" = "2" ]
  [ "$(cat "$NAMES/1")" = "Second" ]
  # The agent that is left is the one that was second.
  tmux list-panes -t fleet-4446:0 -F '#{pane_start_command}' | grep -q 'sleep 61'
}
