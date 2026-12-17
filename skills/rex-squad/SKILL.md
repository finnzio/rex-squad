---
name: rex-squad
description: >
  Coordinate multi-agent workers and event-driven waits in Rex without model
  polling. Use when orchestrating sibling agents, reusing idle agents in the
  same Git worktree, spawning visible tab or hidden detached workers, sending
  task contracts, or watching worker status/exit events via rex-squad.
metadata:
  short-description: "Multi-agent coordination in Rex via rex-squad"
---

# rex-squad

Use the installed `rex-squad` executable (built on `rex do` Lua scripts + `rex`
CLI). Keep `rex skill setup`'s built-in `rex` skill for general terminal control;
this skill adds multi-agent squad discovery, task dispatch, event-driven waits,
and safe cleanup.

If `rex-squad` is not on `PATH`, check `${HOME}/.local/bin/rex-squad`. If
missing, report the missing dependency instead of polling or guessing focused
panes.

## 1. Validate caller identity first

Before dispatching or reusing any worker, verify `$REX_BLOCK` and record the
canonical worktree root:

```bash
rex-squad whoami --json
```

- Never guess a caller or recipient from the focused window/pane if `REX_BLOCK`
  is missing or fails validation.
- Record your verified `block_id` (`ORCH="$REX_BLOCK"`) to pass as the return
  address in task contracts.

## 2. Reuse idle agents in the same worktree first

Always inventory live terminals in the current worktree before spawning new
workers:

```bash
rex-squad ls --json                # all terminals in the current worktree
rex-squad ls --idle-only --json    # ranked reusable candidates (idle > done > agent)
```

- **Worktree boundary:** `rex-squad ls` filters to the current Git worktree
  root by default. Never hijack terminals in other worktrees, and never
  interrupt `working` or `blocked` terminals.
- **Pre-dispatch check:** before assigning to a `done` or `unknown`-status
  candidate, inspect the tail of its screen to confirm it sits cleanly at an
  empty prompt with no unsent draft or confirmation dialog:

```bash
rex-squad read --lines 30 <block_id>
```

- **Reset context if starting an unrelated task:** send a raw slash command
  (no source tag prefix):

```bash
rex-squad send --raw <block_id> '/clear'
```

- **Dispatch a task contract** (stdin avoids shell quoting issues for multi-line
  contracts):

```bash
rex-squad send <worker_block_id> <<EOF
Task: <goal & scope>
Orchestrator: $REX_BLOCK
Allowed edits: <explicit paths; Reviewer is read-only>
Verification: <checks to run>
Delivery: on completion, failure, or blocker, run:
  rex-squad send "$REX_BLOCK" "<summary, verification, gaps>"
EOF
```

## 3. Spawn new workers only as fallback

Spawn when no suitable idle agent exists in the current worktree, or when
parallelism across disjoint file sets is justified.

- **Default (visible new tab, does not steal focus):**

```bash
rex-squad spawn --name be-auth --cwd "$PWD" --json -- \
  codex --no-daemon --yolo "<task contract; report with rex-squad send $REX_BLOCK>"
```

- **Hidden detached worker (`--bg`):** runs without adding a tab; bring it into
  view on demand with `rex-squad surface <block_id>`:

```bash
rex-squad spawn --bg --name rev-pr --cwd "$PWD" --json -- \
  claude --dangerously-skip-permissions "<read-only review contract>"
rex-squad surface <worker_block_id>
```

- **Split beside current pane (`--split right|left|above|below`):** opens next
  to `$REX_BLOCK` without stealing focus.
- **Environment & PATH:** `spawn` runs with Rex `interactive = true` by default
  so login/interactive shell `PATH` is loaded automatically (avoiding `exit 127`
  failures). It also injects `REX_SQUAD_PARENT` and `REX_SQUAD_ROLE` (reserved
  and cannot be overridden via `--env`). Use `--env KEY` to forward non-secret
  configuration variables by name; do **not** use `--env` for sensitive secrets,
  since Rex stores terminal env options in server state.
- **Unattended worker flags:**
  - Claude Code: `claude --dangerously-skip-permissions`
  - Codex: `codex --no-daemon --yolo`. **`--no-daemon` is required in Rex
    too.** Without it the new Codex client attaches to the shared
    `codex app-server` daemon, and its shell commands run with the
    environment of whichever pane first started that daemon: a stale
    `REX_BLOCK` from another session and no `REX_SQUAD_PARENT`. Every
    `rex` / `rex-squad` call then resolves in the wrong session, so the
    worker's report fails with `block not found or Rex server unreachable`
    even though the Orchestrator block is alive.
  - Antigravity: `agy --dangerously-skip-permissions`
  - Grok: `grok --always-approve`

### Contract checklist for every spawned or reused worker

- Put long contracts in a scratch file and pass its path in the launch
  prompt, or send them with `rex-squad send <block_id> < contract.md`
  (`rex-squad send <block_id>` with neither a message nor stdin fails with
  `empty message`).
- Give the worker its own expected `block_id` (from `spawn --json`) and the
  Orchestrator `block_id`, and make its first step a self-check:

```bash
rex-squad whoami --json        # block_id must equal the worker's own block
rex block inspect "<orchestrator_block_id>" --json >/dev/null && echo reachable
```

  If `whoami` shows a different block or the Orchestrator is not reachable,
  the worker's environment is polluted (see the Codex daemon note above).
  The worker should say so on its own screen and continue the task; the
  Orchestrator recovers the result with `rex-squad read` after the
  `--on-done` wake (section 4).
- Ask for a durable artifact (a report file path) in addition to the
  `rex-squad send` message, so a lost message never loses the result.

## 4. Wait without model polling

Never keep a model turn alive with sleep loops or repeated `rex-squad read`
checks.

- **Normal completion:** workers actively report back via
  `rex-squad send "$REX_SQUAD_PARENT" "..."` (or the explicit Orchestrator
  `block_id` from the contract).
- **Safety net for `blocked`, `error`, exit, or closure (`rex-squad watch`):**
  uses Rex native Lua events (`rex.on`), zero polling. Wake notifications only
  include controlled fields (`worker`, `event`, `state`, `kind`, `exit_code`,
  `reason`)—never untrusted program `msg`/`title` text (inspect full output with
  `rex-squad read` or the watcher JSONL log).
  - By default `watch` exits after the **first** matching event (`any` mode).
    When watching multiple workers in the background, pass `--follow` to stay
    armed until every worker exits/closes, or re-arm after handling a wake.
  - **Always add `--on-done` for interactive agents (Codex, Claude Code, agy,
    Grok).** They do not exit when the task ends; they return to their prompt
    (`done`/`idle`). Without `--on-done` the watcher only fires on
    `blocked`, `error`, exit, or close, so a worker that finished but whose
    `rex-squad send` failed (or was never run) wakes nobody and the user
    has to tell you it is done.

```bash
# Interactive agent workers: wake on finish as well as on blocked/error/exit.
rex-squad watch --bg --follow --on-done --notify "$REX_BLOCK" --for 60m <worker_1> <worker_2>
```

  - An `--on-done` wake can also fire when a worker pauses at its prompt
    mid-task; read its screen before accepting it as finished.

  - For agents with native async command wakeup (e.g. `agy` background command):
    run `rex-squad watch --for 20m <worker_1> <worker_2>` (default `any` exits on
    first event; add `--all --on-done` to wait until every worker settles).
  - Never watch your own `--notify` block (`rex-squad watch` rejects self-watch
    to prevent wake loops).
- **Long builds/tests in Codex:** keep using `codex-bg` (which supports Rex
  progress panes natively). Do not attach `rex-squad watch` to a `codex-bg`
  read-only viewer block.

### Troubleshooting a failed report

If a worker reports `rex-squad: block not found or Rex server unreachable`
for the Orchestrator, do not conclude the Orchestrator is gone. Have the worker
run `rex-squad whoami --json`: a `block_id` other than its own means it
inherited a foreign `REX_BLOCK` (usually a Codex worker started without
`--no-daemon`). Fall back to `rex-squad read` for this task and start later
Codex workers with `codex --no-daemon --yolo`.

## 5. Verify delivery and clean up safely

A status or wake event only signals that something happened; verify actual
output before accepting work:

```bash
rex-squad read --lines 120 <worker_block_id>
```

After final acceptance, close **only** temporary workers spawned by this
orchestrator—never close pre-existing agents that you reused:

```bash
rex-squad cleanup --all-spawned
# or close specific spawned blocks:
rex-squad cleanup <worker_1> <worker_2>
```
