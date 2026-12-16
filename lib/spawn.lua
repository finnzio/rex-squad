-- rex-squad/lib/spawn.lua
-- Create a worker terminal as a new tab (default), split, or detached background block.

local SHELL_FLAVOR = "com.superlogical.terminal.shell"

local args = rex.args or {}
local session_id = args.session_id or rex.session_id
if not session_id or session_id == "" then
  error("spawn requires session_id", 0)
end

local command = args.command
if type(command) ~= "table" or #command == 0 then
  error("spawn requires non-empty command array", 0)
end

local label = args.label or "worker"
local mode = args.mode or "tab" -- tab | bg | split
local focus = args.focus == true
local keep_open = args.keep_open == true
local interactive = args.interactive ~= false

local options = {
  command = command,
  interactive = interactive,
}

if args.cwd and args.cwd ~= "" then
  options.cwd = args.cwd
end

if args.env and type(args.env) == "table" then
  local has_env = false
  for _ in pairs(args.env) do
    has_env = true
    break
  end
  if has_env then
    options.env = args.env
  end
end

if keep_open then
  options.exit = { on_completion = false }
end

local SPLIT_MAP = {
  right = { direction = "horizontal", side = "after" },
  left  = { direction = "horizontal", side = "before" },
  below = { direction = "vertical", side = "after" },
  above = { direction = "vertical", side = "before" },
}

if mode == "bg" then
  local created, err = rex.session.new_block{
    session_id = session_id,
    flavor = SHELL_FLAVOR,
    label = label,
    options = options,
  }
  if not created or not created.block_id then
    error("session.new_block failed: " .. tostring(err), 0)
  end
  return {
    session_id = session_id,
    block_id = created.block_id,
    window_id = nil,
    label = label,
    placement = "detached",
    parent = args.parent,
  }
elseif mode == "split" then
  local anchor = args.anchor or args.parent
  if not anchor or anchor == "" then
    error("split mode requires anchor block_id", 0)
  end
  local spec = SPLIT_MAP[args.split or "right"]
  if not spec then
    error("invalid split direction: " .. tostring(args.split), 0)
  end
  local created, err = rex.session.new_split{
    session_id = session_id,
    anchor_id = anchor,
    direction = spec.direction,
    side = spec.side,
    focus = focus,
    layout = {
      block = {
        flavor = SHELL_FLAVOR,
        label = label,
        options = options,
      },
    },
  }
  if not created or not created.block_ids or #created.block_ids == 0 then
    error("session.new_split failed: " .. tostring(err), 0)
  end
  return {
    session_id = session_id,
    block_id = created.block_ids[1],
    window_id = args.window_id,
    label = label,
    placement = "placed",
    parent = args.parent,
  }
else
  local created, err = rex.session.new_window{
    session_id = session_id,
    window_label = label,
    focus = focus,
    layout = {
      block = {
        flavor = SHELL_FLAVOR,
        label = label,
        options = options,
      },
    },
  }
  if not created or not created.block_ids or #created.block_ids == 0 then
    error("session.new_window failed: " .. tostring(err), 0)
  end
  return {
    session_id = session_id,
    block_id = created.block_ids[1],
    window_id = created.window_id,
    label = label,
    placement = "placed",
    parent = args.parent,
  }
end
