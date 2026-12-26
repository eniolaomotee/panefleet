# panefleet

[![CI](https://github.com/eniolaomotee/panefleet/actions/workflows/ci.yml/badge.svg)](https://github.com/eniolaomotee/panefleet/actions/workflows/ci.yml)

A tmux control center for running several Claude Code agents side by side. One pane is a live monitor, the rest are agents. The monitor shows what each agent is doing right now, the changed files and commit graph of the repo they work in, and flags any file touched by more than one of them.

> Status: early. The scripts were imported unchanged from private daily use and are being cleaned up in the open. Read [Known limits](#known-limits) before running it on a shared machine.

## What it does

- **Live dashboard.** The monitor redraws every two seconds. Each agent shows as working, waiting on you, or idle (and for how long), with its current task and its latest line of output. Below that, each repo shows its branch, changed files and commit graph.
- **Alerts.** A desktop notification and a bell when an agent starts waiting on you or finishes a turn, so you can look away.
- **Prompt and approve from the monitor.** Press `p` to send a prompt to one agent or all of them, and `y` to answer a permission prompt after seeing what is being asked.
- **Task queue.** Press `t` to keep a list of tasks, hand the next one to an agent, or let idle agents take them on their own.
- **One worktree per agent.** `fleet --isolate` gives every agent its own git worktree and branch, so they never overwrite each other's edits.
- **Pull request and CI status.** Each repo line shows its branch's pull request, whether checks pass, and the review state. `o` opens it in the browser.
- **Token counts.** Each agent shows how much context it is carrying and how much it has written.
- **Session digest.** `D` writes a markdown summary of what every agent was asked and did, with commits and pull requests.
- **File conflict detection.** Press `s` in the monitor to list changed and new files per agent, with a warning for files modified by more than one agent.
- **Launcher.** `fleet` asks how many agents you want and what they should work on, then builds a tmux session with the monitor on the left and agents stacked on the right.
- **Phase mode.** Pick a markdown plan, select its `### Phase` sections, and each agent starts with that phase as its prompt.
- **Zoom and return.** Press `1` to `9` to zoom into an agent, `F2` to come back to the monitor.
- **Per-agent logs.** Press `l` to page through what an agent was asked, what it answered and each tool call it made, read from Claude Code's own transcript. Without `jq`, or for a pane that is not running Claude, it falls back to the raw pane log.
- **Edit verification hook.** `fleet-verify` is a Claude Code `PostToolUse` hook that syntax-checks edited Python and JavaScript files and reports type and lint errors.

## How this compares to Claude Code's built-in features

TODO: an honest comparison with subagents, background agents and worktrees in Claude Code itself, and when this tool is and is not worth using.

## Requirements

- macOS or Linux. It is developed on macOS, and CI runs the tests on Linux.
- bash, git and tmux 3.0 or newer
- [fzf](https://github.com/junegunn/fzf) and [bat](https://github.com/sharkdp/bat)
- [Claude Code](https://claude.com/claude-code) available as `claude`
- `jq` for the verify hook, readable agent logs, token counts, pull request status and the digest
- [GitHub CLI](https://cli.github.com) (`gh`), optional, for pull request status

## Setup

```bash
git clone https://github.com/eniolaomotee/panefleet.git
export PATH="$PWD/panefleet/bin:$PATH"
```

The scripts call each other by name, so `bin/` must be on your `PATH`. They also load `lib/state.sh` relative to their own location, so keep the checkout intact instead of copying single scripts elsewhere.

## First run

From a directory that is a git repo, or that contains git repos:

```bash
fleet
```

With no arguments you get a menu: choose a mode, a repo and the number of agents. You land in the monitor pane.

To skip the menu, pass options. With any option `fleet` never prompts:

```bash
fleet --agents 3                                   # three agents in the current directory
fleet --feature "CSV export" --agents 2 --repo ~/code/api
fleet --plan docs/plan.md --phase "Phase 2"        # brief agents from one section of a plan
fleet --agents 2 --worktree feature/login          # work in a new git worktree
fleet --agents 3 --isolate                         # one worktree and branch per agent
```

| Option | Meaning |
| --- | --- |
| `-n`, `--agents N` | Number of agents, default 1. In phase mode, per phase. |
| `-r`, `--repo PATH` | Directory the agents work in. Default: current directory. |
| `--name NAME` | Fleet name. Default: the directory name. |
| `--feature TEXT` | Every agent is briefed on this feature. |
| `--plan FILE` | Brief agents from a markdown plan. Each `### Phase ...` section becomes one group of agents. |
| `--phase TEXT` | With `--plan`: only the phase whose heading contains TEXT. Repeatable. Default: every phase. |
| `--worktree NAME` | Create git worktree `../wt-NAME` on a new branch `NAME` and run the agents there. |
| `--isolate` | Give every agent its own git worktree `../wt-REPO-ID-N` on branch `fleet-ID-N`. Not with `--worktree`. |
| `--no-attach` | Create the session and print its name without attaching. |
| `-h`, `--help` | Show the help text. |

A mistake in the options stops the launch before any tmux session is created. The menu also offers a hybrid mode that has no flag yet.

Inside the monitor:

| Key | Action |
| --- | --- |
| `1` to `9` | Zoom into an agent |
| `F2` | Return to the monitor from any agent |
| `f` | Focus an agent without zooming |
| `a` | Add an agent to this fleet |
| `x` | Remove an agent from this fleet |
| `p` | Send a prompt to one agent or all agents |
| `y` | Answer an agent that is waiting on a permission prompt |
| `t` | Task queue |
| `g` | Full git graph of a repo |
| `d` | Diff of an agent's work tree against `HEAD` |
| `s` | File status and conflicts |
| `l` | View an agent's log |
| `o` | Open a repo's pull request in the browser |
| `D` | Write and show a session digest |
| `n` | Toggle desktop alerts |
| `m` | Toggle mouse mode |
| `r` | Refresh now |
| `?` | Help |

The dashboard reads each agent's state from what is on its screen:

| Shown as | Meaning |
| --- | --- |
| `● working` | The agent is running a turn |
| `◆ needs you` | It is waiting on a question or a permission prompt |
| `○ idle 5m` | Nothing on its screen has changed for that long |

Where Claude Code records an agent as busy or idle, that record is used instead of the screen. A prompt on screen still counts as `needs you`.

### Alerts

When an agent starts waiting on you, or finishes a turn, the monitor rings the terminal bell and shows a desktop notification (macOS Notification Center, or `notify-send` on Linux). The agent whose pane you are in is skipped. Press `n` to switch alerts off and on, or start with `FLEET_NOTIFY=0`.

To send alerts somewhere else, set `FLEET_NOTIFY_CMD` to a program. It is run for each alert with the title and the body as its two arguments.

### Prompting and approving

`p` asks which agent (or `a` for all), takes one line of text and types it into the agent's pane. `y` shows the bottom of a waiting agent's screen so you can read the question, then `y` accepts the highlighted choice and `n` rejects it. Nothing is ever approved without that second key.

### Task queue

`t` opens the queue: a text file with one task per line. `a` adds a task, `s` sends the top task to an agent you pick, `x` deletes one, `A` toggles auto mode. In auto mode the monitor gives the top task to an agent once it has been idle for ten seconds. It never picks the pane you are in. Auto mode is off until you switch it on, per fleet.

The file is `panefleet.tasks` inside the repo's git directory, so it is not tracked and is shared by every fleet on that repo. Set `FLEET_TASKS` to use another file. You can edit it with any editor.

A task is typed into the agent as a prompt. If you had a half-typed prompt in that agent's input box, the task is added to it, which is why auto mode waits for the agent to be quiet and skips your current pane.

### Adding an agent to a running fleet

A fleet does not have to keep the size it was launched with. Press `a` in the monitor, or run `fleet add` from any terminal:

```bash
fleet add                       # one more agent in the fleet you are in, or the only one running
fleet add --name Reviewer       # with a name
fleet add --agents 2 --session fleet-12345
fleet add --feature "CSV export"
```

The new agent gets a pane under the others, a name, a log and a briefing prompt, and the monitor lists it on its next redraw. It starts in the directory the fleet was launched on (`--repo` picks another). In a fleet launched with `--isolate`, or with `fleet add --isolate`, it gets its own worktree and branch like the rest. With more than one fleet running and a terminal outside all of them, `--session` is required.

### Removing an agent

Press `x` in the monitor, pick the agent and confirm with `y`, or run `fleet remove` with the agent's number or name:

```bash
fleet remove 3
fleet remove Reviewer --session fleet-12345
```

The agent's pane closes, which stops whatever it was doing, so the monitor warns you when the agent is working or waiting on you. The other agents keep their names and logs, and the ones below it move up a number. Nothing on disk is deleted: files the agent changed stay, a worktree and branch made by `--isolate` are left in place, and its Claude session can be reopened with `claude --resume`. The last agent of a fleet cannot be removed; end the fleet with `tmux kill-session -t <session>` instead.

### Isolation

Without `--isolate`, all agents edit the same checkout. With it, agent N works in `../wt-<repo>-<id>-N` on a new branch `fleet-<id>-N` cut from the current `HEAD`. The monitor then shows one repo section per agent, and `s` warns about any file changed in more than one worktree, which is a merge conflict in the making.

Worktrees are not removed when the fleet ends, because they hold the agents' work. When you are done with one:

```bash
git worktree remove ../wt-myrepo-12345-1
git branch -d fleet-12345-1
```

### Pull requests

If the [GitHub CLI](https://cli.github.com) and `jq` are installed, the monitor looks up the pull request for each repo's current branch about once a minute, in the background, and shows it on the repo line: `PR #37 ✓ checks approved`. Set `FLEET_PR=0` to turn the lookups off.

### Token counts

`ctx` is the size of the agent's latest request, a measure of how full its context is. `out` is the total it has written. Both come from Claude Code's transcript. The monitor shows counts, not prices.

### Session digest

`D` writes a markdown digest to `${XDG_DATA_HOME:-~/.local/share}/panefleet/digests/` and opens it: commits made since the fleet started, uncommitted changes, and for each agent what it was asked, how many tool calls it made, the pull requests it opened and its last message. No model is called to write it.

Set `FLEET_REFRESH` to a whole number of seconds to change the redraw interval. While you are zoomed into an agent the monitor skips drawing but keeps watching the agents, so alerts and the task queue still work. `fleet-monitor <session> --once` prints a single frame and exits, which is handy in scripts.

To stop everything: `tmux kill-session -t <session-name>`. The session name is shown at the top of the monitor.

### Verify hook (optional)

`fleet-verify` checks each file an agent edits and reports problems back to that agent. It is separate from the launcher and works in any Claude Code session.

Add it to `~/.claude/settings.json`, or to `.claude/settings.json` in a project, using the full path to your checkout:

```json
{
  "hooks": {
    "PostToolUse": [
      {
        "matcher": "Edit|Write",
        "hooks": [
          {
            "type": "command",
            "command": "/path/to/panefleet/bin/fleet-verify",
            "timeout": 60
          }
        ]
      }
    ]
  }
}
```

What it reports:

| File type | Check | Result |
| --- | --- | --- |
| `.py` | `python -m py_compile` | Syntax errors are sent to the agent as blocking feedback |
| `.py` | `pyright`, if installed | Type errors are added to the agent's context |
| `.js` | `node --check` | Syntax errors are sent to the agent as blocking feedback |
| `.ts`, `.tsx` | `tsc --noEmit`, if the project has a `tsconfig.json` | Type errors in the edited file are added to the agent's context |
| `.js`, `.jsx`, `.ts`, `.tsx` | `eslint`, if the project has a config and a local install | Lint errors are added to the agent's context |

The edit has already happened by the time the hook runs, so "blocking" means the agent is told to fix the error, not that the edit is undone. The hook stays silent when a file is fine, when it is not inside a Python or Node project, or when `jq` is missing. Each report is capped at 2000 characters. Running `tsc` on a large project can be slow, which is what the `timeout` is for.

## Key bindings and your other tmux sessions

tmux key tables are shared by every session on the server, so the monitor cannot bind a key for one session only. It binds `F2`, the mouse wheel and drag-to-copy with a check instead: the fleet behaviour runs only in sessions the monitor has marked with the `@panefleet` option, and in every other session the key does what it did before. If you already had one of those keys bound, your command is kept as the fallback.

Drag-to-copy uses the first clipboard tool it finds: `pbcopy`, `wl-copy` (on Wayland), `xclip`, then `xsel`. With none of them installed, tmux's own copy behaviour applies.

## Where state lives

Each fleet keeps its runtime state in a private directory:

```
${XDG_STATE_HOME:-~/.local/state}/panefleet/<session>/
```

It holds the pane labels, the agent prompts, the per-agent logs, the mouse preference and the relay directory. The directories are created with mode 700. If one already exists with a different owner or looser permissions, the scripts stop with an error instead of using it.

The relay types the contents of `relay/send-*` files into agent panes, which amounts to running commands as you. It only reads regular files you own, from that private directory, and re-checks the directory on every pass.

State is removed when the session ends. Anything left behind by a crash is cleared the next time you run `fleet`. Agent logs go with it, so copy a log out first if you want to keep it.

## Known limits

- **tmux key bindings are server-wide.** The monitor binds `F2`, the mouse wheel and drag-to-copy in the root table, which affects your other tmux sessions until the server restarts.
- **Agent state is a screen reading.** Working, waiting and idle are detected from text Claude Code prints. A change to its interface can make an agent show as idle until the patterns in `lib/dashboard.sh` are updated. Other programs in a pane always show as idle.
- **Several features depend on Claude Code's files.** Busy and idle status, readable logs, token counts and the digest find an agent's session and transcript through `~/.claude/sessions` and `~/.claude/projects`, which are not a documented interface. If their layout changes, status falls back to reading the screen, logs fall back to the raw pane log, and token counts and digest details disappear.
- **Prompts are typed, not delivered.** `p`, `y` and the task queue send keystrokes to the agent's pane. They assume the agent is at its input box or prompt.
- **No config file.** The launcher takes flags, but there is no way yet to save defaults.
- **The key bindings stay registered until the tmux server restarts.** They only act inside fleet sessions (see [Key bindings and your other tmux sessions](#key-bindings-and-your-other-tmux-sessions)), but `tmux list-keys` will still show the wrappers after a fleet ends.
- **The launcher is interactive only.** There are no flags or config file yet.
- **`fleet-verify` covers Python and JavaScript/TypeScript only.**
- **The commands are still named `fleet*`,** not `panefleet`.

## Development

```bash
brew install shellcheck bats-core tmux
shellcheck bin/* lib/*.sh test/*.bats
bats test
```

CI runs the same checks plus a gitleaks secret scan on every pull request.

## License

[MIT](LICENSE)
