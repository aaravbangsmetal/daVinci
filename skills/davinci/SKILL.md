---
name: davinci
description: Drive daVinci, the macOS terminal multiplexer, from inside one of its panes or beside the app. When DAVINCI_PANE is set you are running inside daVinci: any request to open, split, close or arrange panes, tabs, windows or sessions, start or message agents, or create or manage git worktrees uses this skill and the davinci CLI or MCP, not another terminal app's tools. Also use it to open a browser pane beside them, run tests in another pane, or change a daVinci setting.
---

# daVinci

daVinci is a macOS terminal multiplexer. The `davinci` CLI, its MCP server and
the app endpoint expose the same actions, panes and settings.

## Quick rules

- When `DAVINCI_PANE` is set you are inside daVinci: use this skill and `${DAVINCI_CLI:-davinci}` (or the daVinci MCP tools) for panes, tabs, windows, sessions, agents and worktrees, not another terminal app's tools.
- Prefer the daVinci MCP tools. Use the `${DAVINCI_CLI:-davinci}` CLI when MCP is not configured.
- You are running in a pane: `DAVINCI_PANE` is your own pane ID.
- Call `davinci_state` before acting, and read it again after changes.
- `davinci_pane` with `op: "split"` and no pane splits your own pane; `davinci_open` opens beside you.
- Never type into a pane you did not create without the person's go-ahead.
- Check a pane's program before sending input (`davinci_state` or `davinci pane info`).
- Message another agent with `davinci_agent_message`; it prefixes `[from name pane]`.
- Prefer a worktree for helper agents (`davinci_worktree` or `--worktree`).
- Close only what you opened. Branches and dirty worktrees are never deleted silently.
- Every action is visible to the person. Say what you are about to do in one line.

## Recipes

### Split and run tests

MCP: `davinci_pane` with `{"op": "split"}` (splits your pane), then `davinci_send` with
`{"pane": "<new pane>", "text": "make test", "submit": true}`.

CLI:

```sh
davinci split "$DAVINCI_PANE" right
davinci send <new-pane> "make test" --key Enter
davinci wait <new-pane> --exit
davinci read <new-pane> --history
```

### Open a dev server page beside you

MCP: `davinci_open` with `{"url": "http://localhost:3000"}`.

CLI:

```sh
davinci open http://localhost:3000
```

`open` puts the browser pane beside `DAVINCI_PANE` when it is set.

### Change a setting

MCP: `davinci_settings` with `{"op": "schema"}` to list keys, then
`{"op": "set", "key": "pane.spacing", "value": "compact"}`. The app applies
the change live. `{"op": "undo"}` restores the previous value.

CLI:

```sh
davinci config schema
davinci config get pane.spacing
davinci config set pane.spacing compact
davinci config undo
```

Without the app running, `davinci config` edits `config.toml` directly.

### Spawn a helper agent in a worktree and wait for its answer

MCP: `davinci_agent_spawn` with
`{"agent": "codex", "task": "add tests for the parser", "worktree": {"branch": "feat/parser-tests"}}`,
then `davinci_agent_message` with `{"pane": "<new pane>", "text": "status?", "wait": true}`.

CLI:

```sh
davinci agent spawn codex --task "add tests for the parser" --split right --worktree feat/parser-tests
davinci agent send <new-pane> "status?" --wait
davinci agent list
```

### Review another agent's diff

Read the pane, then inspect its worktree in your own pane:

```sh
davinci read <pane> --history --limit 4000
davinci worktree list
git -C <worktree-path> diff
```

Use `davinci worktree add <branch> --base <rev>` when you want to test the
change yourself.

### Hand off between agents

Messages are typed input, prefixed with the sender so the receiver knows who
wrote:

```text
[from claude 1a2b3c4d] the parser tests pass; please review the diff
```

Send with `davinci agent send <pane> "<text>" --wait`, or `davinci_agent_message`
from MCP. Reply the same way. The person sees every message in the pane.

### Clean up worktrees

```sh
davinci worktree list
davinci worktree remove <branch-or-path>
davinci worktree remove <branch-or-path> --force   # only when you mean to discard changes
```

A dirty worktree is refused without `--force`. Branches are never deleted.

## Command and tool reference

<!-- BEGIN davinci reference -->
### CLI

```text
daVinci agent commands.

Usage: davinci <command> [options]
Commands:
  state [--json]                          what is open and focused
  actions [--group g] [--query q] [--json]
                                          every action and whether it can run now
  action <id> [--pane p] [k=v ...]        run one action
  config schema|get [key]|set <key> <value>|undo [--json]
                                          settings as data
  mcp [--json]                            an MCP server over stdio
  agent spawn <name|--cmd c> [--task t] [--split right|down|left|up]
        [--of pane] [--tab|--window] [--cwd dir] [--title t]
        [--worktree branch [--base ref]]
  agent send <pane> <text> [--wait] [--quiet ms] [--timeout ms]
  agent list
                                          run other agents in panes and talk to them
  worktree add <branch> [--base ref] [--path dir]
        [--open split|tab|window] [--agent name [--task t]]
  worktree list [--json]
  worktree remove <path|branch> [--force]
                                          git worktrees, each opened in a pane
  setup claude|codex|opencode [--apply] [--force]
                                          add daVinci's MCP server and skill to a harness
  brain --provider codex                  the Ask brain relay (started by the app)
  ask stats [--json]                      Ask timing statistics

Options:
  --json                                  Machine-readable output
Exit codes: 0 ok, 1 error, 2 usage, 3 not found, 4 timeout
```

### MCP tools

| Tool | Does |
|---|---|
| `davinci_state` | The window tree, panes, programs, focus and UI state |
| `davinci_actions` | List actions, with whether each can run now |
| `davinci_do` | Run an action exactly as its menu item does |
| `davinci_settings` | Settings as data: schema, get, set or undo |
| `davinci_pane` | The pane model: new, split, close, focus or undo |
| `davinci_send` | Terminal input; submit adds Enter |
| `davinci_read` | Terminal text from the screen or history |
| `davinci_wait` | Wait for a prompt, text, exit or quiet output |
| `davinci_open` | Open a browser pane |
| `davinci_agent_spawn` | Start an agent in a pane, optionally in a new worktree |
| `davinci_agent_message` | Type a message to another agent and optionally return its reply |
| `davinci_agents` | The agents running in panes |
| `davinci_worktree` | Git worktrees: add, list or remove |
| `davinci_find` | Find text in a pane |
| `davinci_image` | A pane rendered as an image |
<!-- END davinci reference -->
