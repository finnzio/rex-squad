# rex-squad

[中文](README.zh-CN.md) · [Agent skill](skills/rex-squad/SKILL.md)

Lightweight multi-agent squad coordination built on top of [Rex](https://www.superlogical.com/rex/docs)'s native `rex do` Lua runtime and CLI.

It fills the multi-agent orchestration layer without polling: worktree-scoped agent inventory, reusable idle-agent discovery, tab/split/detached worker spawning, tagged or raw message delivery, event-driven exception/exit watching, and spawn-tracked cleanup.

## Requirements

- **Rex** CLI & server (verified locally on Linux with Rex `1.0.2-preview.3`, API rev 41)
- **Bash** (3.2+ compatible; macOS system Bash works)
- **jq** (JSON construction & formatting)
- **git** (optional; used for worktree root grouping in `ls` and `whoami`)
- **Python 3.9+** (tests, and path resolution on macOS)

Runs on the machine where the agents run (for example, your remote Linux dev server). It does **not** need to be copied to desktop clients' `init.lua`.

## Install

```bash
./install.sh
```

Defaults:
- Script: `~/.local/bin/rex-squad`
- Lua modules: `~/.local/lib/rex-squad/{ls,spawn,surface,watch}.lua`
- Skill: `~/.agents/skills/rex-squad/` (kept separate from `rex skill setup`'s `~/.agents/skills/rex/`)

Custom independent locations (the installer bakes the resolved `--lib-dir` into the installed launcher; you can also override at runtime with `REX_SQUAD_LIB_DIR`):

```bash
./install.sh --bin-dir "$HOME/opt/bin" --lib-dir "$HOME/opt/rex-squad-lua" --skill-dir "$HOME/.agents/skills"
./install.sh --no-skill
```

## Commands

| Command | Purpose |
| --- | --- |
| `rex-squad whoami [--json]` | Validate `$REX_BLOCK` and report session, window, label, and Git worktree root |
| `rex-squad ls [--all] [--worktree DIR \| --all-worktrees] [--idle-only] [--session SID] [--json]` | Single-connection Lua inventory of terminal blocks with `cwd`, `worktree`, foreground process, agent name, and live Program Status (`idle`/`done`/`working`/`blocked`/`error`/`exited`/`unknown`); `--idle-only` recommends verified agents only |
| `rex-squad spawn [options] -- CMD [ARG]...` | Launch a worker in a new tab (default, non-focusing), `--bg` hidden detached block, or `--split [right\|left\|above\|below]` (also supports `--session SID`, `--keep-open`, `--no-interactive`, `--env KEY`); injects `REX_SQUAD_PARENT` & `REX_SQUAD_ROLE` and records the block under a lock for safe cleanup. Do not pass sensitive secrets via `--env` (Rex stores terminal env options). |
| `rex-squad send [--raw] [--from BLOCK] [--allow-self] BLOCK [MESSAGE]` | Deliver a prompt (from args or stdin, preserving trailing newlines) via atomic `rex send --submit`; prepends `[rex-squad from=...]` unless `--raw` is set (use `--raw` for slash commands like `/clear`) |
| `rex-squad read [--lines N] BLOCK` | Capture the trailing `N` lines (default `120`) of a terminal via `rex capture --trim` |
| `rex-squad surface [--split DIR] [--anchor BLOCK] [--session SID] BLOCK` | Place a `--bg` detached block into a visible split beside `$REX_BLOCK` (or `--anchor`) |
| `rex-squad watch [--notify BLOCK] [--on-done] [--all \| --follow] [--for DUR] [--bg] [--session SID] BLOCK...` | Native `rex.on` event watcher (zero polling) for `blocked`/`error` status, `child_exited`, and `block_closed`; default `any` exits on first match, `--all` waits for every worker to settle, `--follow` streams until all exit/close. Notifications include only controlled identifiers/status values (never untrusted program `msg`/`title`). |
| `rex-squad cleanup [--all-spawned] [--parent BLOCK] [BLOCK...]` | Close explicit blocks, or `--all-spawned` to close only temporary workers created by this orchestrator without touching reused agents; non-`not found` close errors preserve state records and exit non-zero |

### Typical workflow

```bash
# 1. Verify caller identity & worktree
rex-squad whoami --json

# 2. Check for reusable idle agents in the same worktree
rex-squad ls --idle-only --json

# 3. Spawn a visible tab worker without stealing focus (or --bg for detached)
worker=$(rex-squad spawn --name rev-pr --cwd "$PWD" --json -- \
  codex --no-daemon --yolo "Review uncommitted changes; report with rex-squad send $REX_BLOCK" | jq -r .block_id)

# 4. Arm an event-driven safety net (background watcher notifies on blocked/error/exit;
#    --on-done also wakes when an interactive agent finishes and returns to its prompt)
rex-squad watch --bg --follow --on-done --notify "$REX_BLOCK" --for 30m "$worker"

# 5. Inspect output and clean up only spawned workers
rex-squad read --lines 120 "$worker"
rex-squad cleanup --all-spawned
```

Codex workers need `--no-daemon`: otherwise they attach to the shared `codex app-server` daemon, whose shells keep the `REX_BLOCK` of the pane that first started it (and no `REX_SQUAD_PARENT`), so `rex-squad send` back to the Orchestrator fails with `block not found`. Have workers run `rex-squad whoami --json` first to confirm they see their own block.

## Architecture notes

- **Single-connection Lua modules (`lib/*.lua`):** `ls`, `spawn`, `surface`, and `watch` run via `rex do`, avoiding per-block subprocess overhead and using Rex's native `rex.on` event loop.
- **No model polling:** `watch` registers `terminal.program_status_changed`, `terminal.program_status_removed`, `terminal.child_exited`, and `block_closed` handlers before scanning every worker's current process and full status record list. Notifications resolve cross-session `--notify` blocks and only paste controlled metadata (untrusted `msg`/`title` stays in the JSONL stream/log).
- **Worktree & ownership guardrails:** `ls` scopes to the current Git worktree by default and `--idle-only` requires a verified agent with no live `working`/`blocked`/`error` child records; `send` refuses self-sends unless `--allow-self`; `watch` refuses to watch its own `--notify` block; `cleanup --all-spawned` uses a per-user state directory (`${REX_SQUAD_STATE_DIR:-${XDG_RUNTIME_DIR:-/tmp}/rex-squad-$(id -u)}`) with cross-process locking so only caller-owned workers are removed.

## Test

```bash
bash -n bin/rex-squad && bash -n install.sh
python3 -B -m unittest discover -s tests -v
# Live integration tests inside a running Rex terminal:
REX_SQUAD_LIVE=1 python3 -B -m unittest discover -s tests -v
```

## License

[MIT](LICENSE).
