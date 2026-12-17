# rex-squad

[English](README.md) · [Agent 技能](skills/rex-squad/SKILL.md)

面向 [Rex](https://www.superlogical.com/rex/docs) 的极简、贴近原生的多 Agent 协作辅助工具。

日常终端操作全部直接使用原生 `rex`（`whoami`、`window new` / `run` / `split`、`send --submit`、`capture --trim`、`block close`），`rex-squad` 只补齐原生 `rex` CLI 缺失的两项 Lua 能力：

1. **`rex-squad ls`** — 通过单条 `rex do` 连接盘点终端的 `cwd`、Git worktree 根目录、前台进程、Agent 识别与活跃 Program Status（`idle`/`done`/`working`/`blocked`/`error`/`exited`/`unknown`），并支持 `--idle-only` 空闲复用排序。
2. **`rex-squad watch`** — 基于原生 `rex.on` 的零轮询事件监听，捕获 `blocked`/`error`、交互式 Agent 的 `done`/`idle`（`--on-done`）、`child_exited` 和 `block_closed`，支持 `any`/`all`/`follow` 模式、防注入的受控字段唤醒与 `--bg` 后台启动就绪校验。

## 依赖

- **Rex** CLI 与 server（本机已在 Linux Rex `1.0.2-preview.3`、API rev 41 上实测验证）
- **Bash**（兼容 Bash 3.2+，macOS 自带 Bash 可运行）
- **jq**（JSON 构造与格式化）
- **git**（可选；用于 `ls` 按 worktree 根路径归组）
- **Python 3.9+**（运行测试，以及 macOS 路径解析）

本工具只安装在 Agent 实际运行的机器上（例如远端 Linux 开发机），**不需要**同步到桌面客户端的 `init.lua`。

## 安装

```bash
./install.sh
```

默认安装位置：
- 命令：`~/.local/bin/rex-squad`
- Lua 模块：`~/.local/lib/rex-squad/{ls,watch}.lua`
- 技能：`~/.agents/skills/rex-squad/`（与 `rex skill setup` 托管的 `~/.agents/skills/rex/` 互不冲突）

自定义独立目录（`install.sh` 会把实际 `--lib-dir` 绝对路径写入安装后的启动脚本，也可通过环境变量 `REX_SQUAD_LIB_DIR` 在运行时覆盖）：

```bash
./install.sh --bin-dir "$HOME/opt/bin" --lib-dir "$HOME/opt/rex-squad-lua" --skill-dir "$HOME/.agents/skills"
./install.sh --no-skill
```

## 命令一览

| 命令 | 用途 |
| --- | --- |
| `rex-squad ls [--all] [--worktree DIR \| --all-worktrees] [--idle-only] [-s\|--session SID] [-S\|--server SERVER] [--json]` | 单连接盘点终端的 `cwd`、`worktree`、前台进程、Agent 识别与活跃 Program Status；`--idle-only` 仅推荐已识别且无阻塞/运行中子任务的 Agent |
| `rex-squad watch [--notify BLOCK] [--on-done] [--all \| --follow] [--for DUR] [--bg] [-s\|--session SID] [-S\|--server SERVER] BLOCK...` | 基于原生 `rex.on` 的零轮询事件监听，捕获 `blocked`/`error`、`done`/`idle`（`--on-done`）、`child_exited` 和 `block_closed`；默认 `any` 遇首个匹配即退，`--all` 等全部结算，`--follow` 持续监听直至全部退出/关闭；唤醒文本仅包含受控字段，不粘贴外部不可信 `msg`/`title` |

其余操作直接使用原生 `rex`：

| 操作 | 原生 `rex` 命令 |
| --- | --- |
| 校验自身身份 | `rex whoami --json` / `rex block inspect "$REX_BLOCK" --json` |
| 新 Tab 启动 worker（不抢焦点） | `rex window new NAME -c "$PWD" --interactive --focus=false --json -- CMD...` |
| 分屏启动 worker（不抢焦点） | `rex split -b "$REX_BLOCK" --split=right -c "$PWD" --label NAME --interactive --focus=false --json -- CMD...` |
| 发送任务 / 斜杠命令 | `rex send --submit -b BLOCK [TEXT]`（支持 stdin） |
| 查看终端输出 | `rex capture -b BLOCK --trim \| tail -n 120` |
| 关闭临时派出的 worker | `rex block close BLOCK...` |

### 典型流程

```bash
# 1. 校验自身身份
rex whoami --json

# 2. 优先查找同 worktree 空闲可复用 Agent
rex-squad ls --idle-only --json

# 3. 缺口时用原生 rex 新开 Tab 启动 worker（不抢焦点）
worker=$(rex window new rev-pr -c "$PWD" --interactive --focus=false \
  --env REX_SQUAD_PARENT="$REX_BLOCK" --json -- \
  codex --no-daemon --yolo "只读审查未提交改动，完成后执行 rex send --submit -b $REX_BLOCK 汇报" \
  | jq -er '.block_ids[0]')

# 4. 挂零轮询安全网：blocked/error/退出以及交互式 Agent 完成回到提示符时唤醒
rex-squad watch --bg --follow --on-done --notify "$REX_BLOCK" --for 30m "$worker"

# 5. 用原生 rex 核验交付并仅关闭本次派出的临时 worker
rex capture -b "$worker" --trim | tail -n 120
rex block close "$worker"
```

Codex worker 需要加 `--no-daemon`（或已执行 `codex features disable daemon_auto_start` 且停掉后台共享 daemon）：否则它会接入共享的 `codex app-server` 守护进程，沿用最先启动该进程的窗格的 `REX_BLOCK`（且没有 `REX_SQUAD_PARENT`），导致 `rex` 命令解析到错误的会话。

## 验证

```bash
bash -n bin/rex-squad && bash -n install.sh
python3 -B -m unittest discover -s tests -v
# 在运行中的 Rex 终端内跑真实集成测试：
REX_SQUAD_LIVE=1 python3 -B -m unittest discover -s tests -v
```

## 许可证

[MIT](LICENSE)。
