# rex-squad

[中文](README.zh-CN.md) · [Agent skill](skills/rex-squad/SKILL.md)

Minimal, native-first multi-agent coordination helper for [Rex](https://www.superlogical.com/rex/docs).

Instead of wrapping standard Rex commands, `rex-squad` leaves everyday terminal operations to native `rex` (`whoami`, `window new` / `run` / `split`, `send --submit`, `capture --trim`, `block close`) and provides only the two Lua-backed capabilities the `rex` CLI does not offer natively:

1. **`rex-squad ls`** — single-connection Lua inventory of terminals with `cwd`, Git worktree root, foreground process, agent detection, and live Program Status (`idle`/`done`/`working`/`blocked`/`error`/`exited`/`unknown`), plus `--idle-only` reuse ranking.
2. **`rex-squad watch`** — zero-polling `rex.on` event watcher for interactive agents (`blocked`/`error`, optional `--on-done` for `done`/`idle`, `child_exited`, `block_closed`), with `any`/`all`/`follow` modes, sanitized `--notify` wakes, and `--bg` background readiness checks.

## Requirements

- **Rex** CLI & server (verified locally on Linux with Rex `1.0.2-preview.3`, API rev 41)
- **Bash** (3.2+ compatible; macOS system Bash works)
- **jq** (JSON construction & formatting)
- **git** (optional; used for worktree root grouping in `ls`)
- **Python 3.9+** (tests, and path resolution on macOS)

Runs on the machine where the agents run (for example, your remote Linux dev server). It does **not** need to be copied to desktop clients' `init.lua`.

## Install

```bash
./install.sh
```

Defaults:
- Script: `~/.local/bin/rex-squad`
- Lua modules: `~/.local/lib/rex-squad/{ls,watch}.lua`
- Skill: `~/.agents/skills/rex-squad/` (kept separate from `rex skill setup`'s `~/.agents/skills/rex/`)

Custom independent locations (the installer bakes the resolved `--lib-dir` into the installed launcher; you can also override at runtime with `REX_SQUAD_LIB_DIR`):

```bash
./install.sh --bin-dir "$HOME/opt/bin" --lib-dir "$HOME/opt/rex-squad-lua" --skill-dir "$HOME/.agents/skills"
./install.sh --no-skill
```

## Commands

| Command | Purpose |
| --- | --- |
| `rex-squad ls [--all] [--worktree DIR \| --all-worktrees] [--idle-only] [-s\|--session SID] [-S\|--server SERVER] [--json]` | Single-connection Lua inventory of terminal blocks with `cwd`, `worktree`, foreground process, agent name, and live Program Status; `--idle-only` recommends verified agents only |
| `rex-squad watch [--notify BLOCK] [--on-done] [--all \| --follow] [--for DUR] [--bg] [-s\|--session SID] [-S\|--server SERVER] BLOCK...` | Native `rex.on` event watcher (zero polling) for `blocked`/`error` status, optional `done`/`idle` (`--on-done`), `child_exited`, and `block_closed`; default `any` exits on first match, `--all` waits for every worker to settle, `--follow` streams until all exit/close. Notifications include only controlled identifiers/status values (never untrusted program `msg`/`title`). |

Everything else uses native `rex`:

| Operation | Native `rex` command |
| --- | --- |
| Verify caller identity | `rex whoami --json` / `rex block inspect "$REX_BLOCK" --json` |
| Spawn worker in new tab (no focus) | `rex window new NAME -c "$PWD" --interactive --focus=false --json -- CMD...` |
| Spawn worker in split (no focus) | `rex split -b "$REX_BLOCK" --split=right -c "$PWD" --label NAME --interactive --focus=false --json -- CMD...` |
| Send prompt / slash command | `rex send --submit -b BLOCK [TEXT]` (or stdin) |
| Read terminal output | `rex capture -b BLOCK --trim \| tail -n 120` |
| Close temporary spawned worker | `rex block close BLOCK...` |

### Typical workflow

```bash
# 1. Verify caller identity
rex whoami --json

# 2. Check for reusable idle agents in the same worktree
rex-squad ls --idle-only --json

# 3. Spawn a visible tab worker without stealing focus (native rex)
worker=$(rex window new rev-pr -c "$PWD" --interactive --focus=false \
  --env REX_SQUAD_PARENT="$REX_BLOCK" --json -- \
  codex --no-daemon --yolo "Review uncommitted changes; report with rex send --submit -b $REX_BLOCK" \
  | jq -er '.block_ids[0]')

# 4. Arm an event-driven safety net (wakes on blocked/error/exit and interactive done/idle)
rex-squad watch --bg --follow --on-done --notify "$REX_BLOCK" --for 30m "$worker"

# 5. Inspect output and close only temporary spawned workers (native rex)
rex capture -b "$worker" --trim | tail -n 120
rex block close "$worker"
```

Codex workers need `--no-daemon` (or `codex features disable daemon_auto_start` with no running daemon): otherwise they attach to the shared `codex app-server` daemon, whose shells keep the `REX_BLOCK` of whichever pane first started it (and no `REX_SQUAD_PARENT`), so `rex` commands resolve in the wrong session.

## Architecture notes

- **Zero wrapper bloat, zero persistent state:** no duplicate wrappers around `rex whoami` / `run` / `send` / `capture` / `block close`, and no `spawned.jsonl` state file or lockfile. Only transient logs/ready files are created under `${REX_SQUAD_STATE_DIR:-${XDG_RUNTIME_DIR:-/tmp}/rex-squad-$(id -u)}` when `watch --bg` is used.
- **Single-connection Lua modules (`lib/ls.lua`, `lib/watch.lua`):** both commands run via `rex do`, avoiding per-block subprocess overhead and using Rex's native `rex.on` event loop. Both forward `-S/--server` and `-s/--session` directly to `rex`.
- **No model polling & sanitized wakes:** `watch` registers `terminal.program_status_changed`, `terminal.program_status_removed`, `terminal.child_exited`, and `block_closed` handlers before taking an initial snapshot. Cross-session `--notify` targets are resolved automatically, and wake messages only paste controlled metadata (untrusted `msg`/`title` stays in the JSONL stream/log).

## Test

```bash
bash -n bin/rex-squad && bash -n install.sh
python3 -B -m unittest discover -s tests -v
# Live integration tests inside a running Rex terminal:
REX_SQUAD_LIVE=1 python3 -B -m unittest discover -s tests -v
```

## License

[MIT](LICENSE).
