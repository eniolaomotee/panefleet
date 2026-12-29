#!/bin/bash
# Pull request and CI status for the branch a work tree is on, read with the
# GitHub CLI. Sourced by bin/fleet-monitor.

# Turn the JSON of `gh pr view --json number,state,isDraft,reviewDecision,
# statusCheckRollup,url` on stdin into one line:
#   <number> <OPEN|DRAFT|MERGED|CLOSED> <pass|fail|running|none> <review|-> <url>
fleet_pr_parse() {
  command -v jq >/dev/null 2>&1 || return 1
  jq -r '
    def checks:
      (.statusCheckRollup // []) as $c
      | if ($c | length) == 0 then "none"
        elif any($c[]; (.conclusion // .state // "")
                 | IN("FAILURE", "ERROR", "TIMED_OUT", "CANCELLED",
                      "ACTION_REQUIRED", "STARTUP_FAILURE")) then "fail"
        elif any($c[]; ((.status // "") | IN("IN_PROGRESS", "QUEUED", "PENDING",
                                            "WAITING", "REQUESTED"))
                 or ((.state // "") | IN("PENDING", "EXPECTED"))) then "running"
        else "pass" end;
    select((.number | type) == "number")
    | select((.url // "") | test("^https://[^[:space:]]+$"))
    | "\(.number) \(if .isDraft == true then "DRAFT" else (.state // "OPEN") end) \(checks) \((.reviewDecision // "") | if . == "" then "-" else . end) \(.url)"' 2>/dev/null
}

# Print the status line for the pull request of the branch checked out in a
# directory, or "none" when the branch has no pull request or gh is missing.
fleet_pr_fetch() {
  local dir="$1" line=""
  if command -v gh >/dev/null 2>&1; then
    line=$(cd "$dir" 2>/dev/null \
      && GH_PROMPT_DISABLED=1 gh pr view \
        --json number,state,isDraft,reviewDecision,statusCheckRollup,url 2>/dev/null \
      | fleet_pr_parse)
  fi
  echo "${line:-none}"
}
