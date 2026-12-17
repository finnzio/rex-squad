# rex-squad

[English](README.md) · [Agent 技能](skills/rex-squad/SKILL.md)

基于 [Rex](https://www.superlogical.com/rex/docs) 原生 `rex do`（Lua 运行时）与 CLI 构建的轻量级多 Agent 协作编排工具。

用于在 Rex 中补齐零轮询的多 Agent 小队工作流：按 Git worktree 盘点并优先复用空闲 Agent、启动可见 Tab / 分屏 / 隐藏后台 worker、带来源标记或原始斜杠命令投递、基于 Program Status 与退出事件的零轮询监听，以及只清理临时 worker 的安全收尾。

## 依赖

- **Rex** CLI 与 server（本机已在 Linux Rex `1.0.2-preview.3`、API rev 41 上实测验证）
- **Bash**（兼容 Bash 3.2+，macOS 自带 Bash 可运行）
- **jq**（JSON 构造与格式化）
- **git**（可选；用于 `ls` 与 `whoami` 按 worktree 根路径归组）
- **Python 3.9+**（运行测试，以及 macOS 路径解析）

本工具只安装在 Agent 实际运行的机器上（例如远端 Linux 开发机），**不需要**同步到桌面客户端的 `init.lua`。

## 安装

```bash
./install.sh
```

默认安装位置：
- 命令：`~/.local/bin/rex-squad`
- Lua 模块：`~/.local/lib/rex-squad/{ls,spawn,surface,watch}.lua`
- 技能：`~/.agents/skills/rex-squad/`（与 `rex skill setup` 托管的 `~/.agents/skills/rex/` 互不冲突）

自定义独立目录（`install.sh` 会把实际 `--lib-dir` 绝对路径写入安装后的启动脚本，也可通过环境变量 `REX_SQUAD_LIB_DIR` 在运行时覆盖）：

```bash
./install.sh --bin-dir "$HOME/opt/bin" --lib-dir "$HOME/opt/rex-squad-lua" --skill-dir "$HOME/.agents/skills"
./install.sh --no-skill
```

## 命令一览

| 命令 | 用途 |
| --- | --- |
| `rex-squad whoami [--json]` | 校验 `$REX_BLOCK` 存活并输出 session、window、label 与 Git worktree 根目录 |
| `rex-squad ls [--all] [--worktree DIR \| --all-worktrees] [--idle-only] [--session SID] [--json]` | 通过单条 `rex do` 连接盘点终端的 `cwd`、`worktree`、前台进程、Agent 识别与活跃 Program Status（`idle`/`done`/`working`/`blocked`/`error`/`exited`/`unknown`）；`--idle-only` 仅推荐已识别且无阻塞/运行中子任务的 Agent |
| `rex-squad spawn [options] -- CMD [ARG]...` | 默认开不抢焦点的新 Tab 启动 worker（支持 `--bg` 隐藏 detached block、`--split` 分屏、`--session SID`、`--keep-open`、`--no-interactive`、`--env KEY`）；自动加载用户 `PATH`，注入 `REX_SQUAD_PARENT`/`REX_SQUAD_ROLE` 并加锁登记到用户独立状态目录（默认 `${XDG_RUNTIME_DIR:-/tmp}/rex-squad-$(id -u)`）。请勿通过 `--env` 转发高敏密钥（Rex 会在服务端保存终端环境配置） |
| `rex-squad send [--raw] [--from BLOCK] [--allow-self] BLOCK [MESSAGE]` | 通过原子 `rex send --submit` 发送任务（支持参数或 stdin 多行文本，保留原始尾部换行）；默认带 `[rex-squad from=...]` 来源行，发 `/clear` 等斜杠命令加 `--raw` |
| `rex-squad read [--lines N] BLOCK` | 抓取目标终端末尾 `N` 行输出（默认 `120`） |
| `rex-squad surface [--split DIR] [--anchor BLOCK] [--session SID] BLOCK` | 将 `--bg` 创建的隐藏 block 挂回到当前窗口指定方向，方便人工接管查看 |
| `rex-squad watch [--notify BLOCK] [--on-done] [--all \| --follow] [--for DUR] [--bg] [--session SID] BLOCK...` | 基于原生 `rex.on` 的零轮询事件监听，捕获 `blocked`/`error`、`child_exited` 和 `block_closed`；默认 `any` 遇首个匹配即退，`--all` 等全部结算，`--follow` 持续监听直至全部退出/关闭；唤醒文本仅包含受控字段，不粘贴外部不可信 `msg`/`title` |
| `rex-squad cleanup [--all-spawned] [--parent BLOCK] [BLOCK...]` | 关闭指定 block，或 `--all-spawned` 仅关闭当前编排者派出的临时 worker，不误关预存复用的 Agent；非 `not found` 错误保留登记并返回非零 |

### 典型流程

```bash
# 1. 校验自身身份与 worktree
rex-squad whoami --json

# 2. 优先查找同 worktree 空闲可复用 Agent
rex-squad ls --idle-only --json

# 3. 缺口时按需启动新 worker（默认新 Tab 不抢焦点；--bg 可隐藏）
worker=$(rex-squad spawn --name rev-pr --cwd "$PWD" --json -- \
  codex --no-daemon --yolo "只读审查未提交改动，完成后执行 rex-squad send $REX_BLOCK 汇报" | jq -r .block_id)

# 4. 挂零轮询安全网：blocked/error/退出时唤醒；--on-done 让交互式 Agent 做完回到提示符时也唤醒
#    （Codex/Claude 可加 --bg 后台守护后直接结束回合）
rex-squad watch --bg --follow --on-done --notify "$REX_BLOCK" --for 30m "$worker"

# 5. 核验交付并仅清理本次派出的临时 worker
rex-squad read --lines 120 "$worker"
rex-squad cleanup --all-spawned
```

Codex worker 必须加 `--no-daemon`：否则它会接入共享的 `codex app-server` 守护进程，命令沿用最先启动该进程的窗格的 `REX_BLOCK`（且没有 `REX_SQUAD_PARENT`），`rex-squad send` 回 Orchestrator 会报 `block not found`。让 worker 先运行 `rex-squad whoami --json`，确认看到的是自己的 block。

## 验证

```bash
bash -n bin/rex-squad && bash -n install.sh
python3 -B -m unittest discover -s tests -v
# 在运行中的 Rex 终端内跑真实集成测试：
REX_SQUAD_LIVE=1 python3 -B -m unittest discover -s tests -v
```

## 许可证

[MIT](LICENSE)。
