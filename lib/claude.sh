#!/bin/bash
# What Claude Code records about its own sessions: which session runs in which
# tmux pane, whether it is busy, and how many tokens it has used. Sourced by
# bin/fleet-monitor.
#
# These read Claude Code's internal files, which are not a documented
# interface. Every function fails soft (prints nothing) so callers can fall
# back to reading the screen.

# Requires fleet_claude_dir from dashboard.sh.

# Print one line per agent pane of a tmux session that runs a Claude session:
#   <pane id> <status> <session id>
# Status is what Claude Code reports (busy, idle, ...). The newest session
# wins when a pane id has been reused.
fleet_claude_sessions() {
  local session="$1" dir
  command -v jq >/dev/null 2>&1 || return 0
  dir=$(fleet_claude_dir)
  [ -d "$dir/sessions" ] || return 0
  jq -r --arg s "$session" '
      select((.tmux // "") | startswith($s + ":"))
      | select((.sessionId // "") | test("^[A-Za-z0-9-]+$"))
      | "\(.tmux | sub("^.*\\."; "")) \(.updatedAt // .startedAt // 0) \(.status // "-" | gsub("[^a-z_-]"; "")) \(.sessionId)"' \
    "$dir"/sessions/*.json 2>/dev/null \
    | sort -k1,1 -k2,2n \
    | awk '{ last[$1] = $1 " " ($3 == "" ? "-" : $3) " " $4 } END { for (p in last) print last[p] }'
}

# Print the transcript file for a session id. Fails if there is none.
fleet_claude_transcript_by_id() {
  local sid="$1" dir file
  [[ "$sid" =~ ^[A-Za-z0-9-]+$ ]] || return 1
  dir=$(fleet_claude_dir)
  for file in "$dir"/projects/*/"$sid".jsonl; do
    if [ -f "$file" ]; then
      printf '%s\n' "$file"
      return 0
    fi
  done
  return 1
}

# Print "<context tokens> <output tokens>" for a transcript.
# Context is the size of the latest request (what the agent is carrying now).
# Output is the total the agent has written, counting each reply once.
fleet_usage() {
  local file="$1"
  command -v jq >/dev/null 2>&1 || return 1
  jq -n -r '
    reduce (inputs
            | select(.type == "assistant" and .isSidechain != true)
            | .message | select(.usage != null)) as $m
      ({seen: {}, out: 0, ctx: 0};
       ($m.id // "") as $id
       | .ctx = (($m.usage.input_tokens // 0)
                 + ($m.usage.cache_read_input_tokens // 0)
                 + ($m.usage.cache_creation_input_tokens // 0))
       | if .seen[$id] then .
         else .seen[$id] = true | .out += ($m.usage.output_tokens // 0) end)
    | "\(.ctx) \(.out)"' "$file" 2>/dev/null
}

# Format a token count: 850, 12k, 193k, 1.2M.
fleet_tokens() {
  local n="$1"
  [[ "$n" =~ ^[0-9]+$ ]] || return 0
  if [ "$n" -lt 1000 ]; then
    echo "$n"
  elif [ "$n" -lt 1000000 ]; then
    echo "$((n / 1000))k"
  else
    echo "$((n / 1000000)).$(((n % 1000000) / 100000))M"
  fi
}

# Print a markdown summary of one transcript: what was asked, how much work
# was done, pull requests opened, and the agent's last message.
fleet_digest_agent() {
  local file="$1"
  command -v jq >/dev/null 2>&1 || return 1
  jq -n -r '
    def hhmm:
      (.timestamp // "") as $t
      | if $t == "" then "--:--"
        else ($t | sub("\\.[0-9]+Z$"; "Z") | fromdate | strflocaltime("%H:%M")) end;
    def usertext:
      (.message.content
        | if type == "string" then .
          else (map(select(.type == "text") | .text) | join("\n")) end);
    [inputs] as $all
    | [$all[] | select(.type == "user" and .isMeta != true and .isSidechain != true)
       | {t: hhmm, text: usertext}
       | select(.text != "")
       | select(.text | test("^<(system-reminder|local-command|command-)") | not)] as $asks
    | [$all[] | select(.type == "assistant" and .isSidechain != true)
       | .message.content[]?] as $blocks
    | ([$blocks[] | select(.type == "tool_use")] | length) as $tools
    | ([$blocks[] | select(.type == "text") | .text] | last // "") as $last
    | ([$all[] | select(.type == "pr-link") | .prUrl // empty] | unique) as $prs
    | "**Asked (\($asks | length)):**",
      ($asks[] | "- \(.t) \(.text | gsub("\n"; " ") | if length > 200 then .[0:200] + "…" else . end)"),
      "",
      "**Tool calls:** \($tools)",
      (if ($prs | length) > 0 then "", "**Pull requests:**", ($prs[] | "- \(.)") else empty end),
      "",
      "**Last message:**",
      "",
      (if $last == "" then "_none yet_" else $last end)' "$file" 2>/dev/null
}
