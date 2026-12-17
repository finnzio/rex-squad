---
name: rex-squad
description: >
  Coordinate multi-agent workers and event-driven waits in Rex without model
  polling. Combines native `rex` CLI commands (`whoami`, `window new`, `split`,
  `send`, `capture`, `block close`) with `rex-squad ls` (worktree-scoped agent
  discovery) and `rex-squad watch` (zero-polling `rex.on` event waits).
metadata:
  short-description: "Native-first multi-agent coordination in Rex"
---

# rex-squad

Use native `rex` for all standard terminal operations (`whoami`, `window new` /
`run` / `split`, `send --submit`, `capture --trim`, `block close`), and use the
minimal `rex-squad` helper only for the two things `rex` CLI does not provide
natively:

- **`rex-squad ls`** — single-connection Lua inventory of terminals with `cwd`,
  Git worktree root, foreground process, agent name, and live Program Status.
- **`rex-squad watch`** — zero-polling `rex.on` event watcher for interactive
  agents (`blocked` / `error` / `done` / `idle` / `child_exited` / `block_closed`).

If `rex-squad` is not on `PATH`, check `${HOME}/.local/bin/rex-squad`. Both
subcommands accept `-S/--server SERVER` and `-s/--session SID` just like `rex`.

## 1. Validate caller identity first

Before dispatching or reusing any worker, verify `$REX_BLOCK` against the live
Rex server and record the canonical worktree root:

```bash
rex whoami --json
rex block inspect "$REX_BLOCK" --json
git rev-parse --show-toplevel
```

- Never guess a caller or recipient from the focused window/pane if `REX_BLOCK`
  is missing or `rex block inspect` fails.
- Record your verified `block_id` (`ORCH="$REX_BLOCK"`) to pass as the return
  address in task contracts.

## 2. Reuse idle agents in the same worktree first

Always inventory live terminals in the current worktree before spawning new
workers:

```bash
rex-squad ls --json                # all terminals in the current worktree
rex-squad ls --idle-only --json    # ranked reusable candidates (idle > done > unknown)
```

- **Worktree boundary:** `rex-squad ls` filters to the current Git worktree
  root by default. Never hijack terminals in other worktrees, and never
  interrupt `working` or `blocked` terminals.
- **Pre-dispatch check:** before assigning to a `done` or `unknown`-status
  candidate, inspect the tail of its screen to confirm it sits cleanly at an
  empty prompt with no unsent draft or confirmation dialog:

```bash
rex capture -b "<block_id>" --trim | tail -n 30
```

- **Reset context if starting an unrelated task:**

```bash
rex send --submit -b "<block_id>" '/clear'
```

- **Dispatch a task contract** (stdin avoids shell quoting issues; never send
  to your own `$REX_BLOCK`):

```bash
rex send --submit -b "<worker_block_id>" <<EOF
[from=$REX_BLOCK]
Task: <goal & scope>
Orchestrator: $REX_BLOCK
Allowed edits: <explicit paths; Reviewer is read-only>
Verification: <checks to run>
Delivery: write report to <artifact_path>, then run:
  rex send --submit -b "$REX_BLOCK" "[from=\$REX_BLOCK] <summary, verification, gaps>"
EOF
```

## 3. Spawn new workers only as fallback

Spawn with native `rex` when no suitable idle agent exists in the current
worktree, or when parallelism across disjoint file sets is justified. Record
each spawned `block_id` (`.block_ids[0]`) so you only close workers you
created.

- **Default (visible new tab, does not steal focus):**

```bash
worker=$(rex window new be-auth -c "$PWD" --interactive --focus=false \
  --env REX_SQUAD_PARENT="$REX_BLOCK" --json -- \
  codex --no-daemon --yolo "<task contract; report with rex send --submit -b $REX_BLOCK>" \
  | jq -er '.block_ids[0]')
```

- **Split beside current pane (does not steal focus):**

```bash
worker=$(rex split -b "$REX_BLOCK" --split=right -c "$PWD" --label rev-pr \
  --interactive --focus=false --env REX_SQUAD_PARENT="$REX_BLOCK" --json -- \
  claude --dangerously-skip-permissions "<read-only review contract>" \
  | jq -er '.block_ids[0]')
```

- **Environment & PATH:** always pass `--interactive` so login/interactive
  shell `PATH` is loaded (avoiding `exit 127`). Use `--env KEY` / `--env KEY=VAL`
  only for non-secret configuration variables—Rex saves terminal env options in
  server state.
- **Hidden detached worker (optional):** if you truly need a worker without a
  tab, use native `rex api call -s "$REX_BLOCK" session.new_block` (and
  `session.move_block` to place it into a split later).
- **Unattended worker flags:**
  - Claude Code: `claude --dangerously-skip-permissions`
  - Codex: `codex --no-daemon --yolo` (or disable auto-start permanently with
    `codex features disable daemon_auto_start` and stop any running daemon).
    Without `--no-daemon` when a shared `codex app-server` daemon is running,
    the worker's shell commands inherit the `REX_BLOCK` of whichever pane first
    started that daemon (and no `REX_SQUAD_PARENT`), so `rex` calls resolve in
    the wrong session and fail with `block not found`.
  - Antigravity: `agy --dangerously-skip-permissions`
  - Grok: `grok --always-approve`

### Contract checklist for every spawned or reused worker

- Put long contracts in a scratch file and pass its path in the launch prompt,
  or pipe them with `rex send --submit -b "<block_id>" < contract.md`.
- Give the worker its own expected `block_id` and the Orchestrator `block_id`,
  and make its first step a self-check:

```bash
rex whoami --json                                              # block_id must match the worker's own block
rex block inspect "<orchestrator_block_id>" --json >/dev/null && echo reachable
```

  If `whoami` shows a different block or the Orchestrator is not reachable,
  the worker's environment is polluted (typically a Codex worker attached to a
  shared daemon). The worker should note that on screen and continue; the
  Orchestrator recovers the result with `rex capture` after the `--on-done`
  wake (section 4).
- Ask for a durable artifact (a report file path) in addition to the
  `rex send --submit` reply, so a lost message never loses the result.

## 4. Wait without model polling

Never keep a model turn alive with sleep loops or repeated `rex capture`
checks.

- **Normal completion:** workers actively report back via
  `rex send --submit -b "$REX_SQUAD_PARENT" "..."` (or the explicit
  Orchestrator `block_id` from the contract).
- **Safety net for `blocked`, `error`, `done`/`idle`, exit, or closure
  (`rex-squad watch`):** uses Rex native Lua events (`rex.on`), zero polling.
  Wake notifications only include controlled fields (`worker`, `event`,
  `state`, `kind`, `exit_code`, `reason`)—never untrusted program `msg`/`title`
  text (inspect full output with `rex capture` or the watcher JSONL log).
  - By default `watch` exits after the **first** matching event (`any` mode).
    When watching multiple workers in the background, pass `--follow` to stay
    armed until every worker exits/closes, or re-arm after handling a wake.
  - **Always add `--on-done` for interactive agents (Codex, Claude Code, agy,
    Grok).** They do not exit when the task ends; they return to their prompt
    (`done`/`idle`). Without `--on-done`, the watcher only fires on `blocked`,
    `error`, exit, or close.

```bash
# Interactive agent workers: wake on finish as well as on blocked/error/exit.
rex-squad watch --bg --follow --on-done --notify "$REX_BLOCK" --for 60m "$worker_1" "$worker_2"
```

  - An `--on-done` wake can also fire when a worker pauses at its prompt
    mid-task; inspect its screen with `rex capture` before accepting it as
    finished.
  - For agents with native async command wakeup (e.g. `agy` background command):
    run `rex-squad watch --for 20m "$worker_1" "$worker_2"` (default `any` exits
    on first event; add `--all --on-done` to wait until every worker settles).
  - Never watch your own `--notify` block (`rex-squad watch` rejects self-watch
    to prevent wake loops).
- **Long builds/tests in Codex:** keep using `codex-bg` (which supports Rex
  progress panes natively). Do not attach `rex-squad watch` to a `codex-bg`
  read-only viewer block.

### Troubleshooting a failed report

If a worker reports `block not found` for the Orchestrator, do not conclude the
Orchestrator is gone. Have the worker run `rex whoami --json`: a `block_id`
other than its own means it inherited a foreign `REX_BLOCK` (usually a Codex
worker attached to a shared daemon). Fall back to `rex capture` for this task
and ensure Codex workers run with `--no-daemon`.

## 5. Verify delivery and clean up safely

A status or wake event only signals that something happened; verify actual
output before accepting work:

```bash
rex capture -b "<worker_block_id>" --trim | tail -n 120
```

After final acceptance, close **only** temporary workers that you spawned—never
close pre-existing agents that you reused:

```bash
rex block close "<worker_1>" "<worker_2>"
```
