-- rex-squad/lib/surface.lua
-- Place a detached (--bg) worker block into a visible split beside an anchor block.

local args = rex.args or {}
local session_id = args.session_id or rex.session_id
local block_id = args.block_id
local anchor_id = args.anchor_id
local direction = args.direction or "right"

if not session_id or session_id == "" then
  error("surface requires session_id", 0)
end
if not block_id or block_id == "" then
  error("surface requires block_id", 0)
end
if not anchor_id or anchor_id == "" then
  error("surface requires anchor_id", 0)
end

local SPLIT_MAP = {
  right = { direction = "horizontal", side = "after" },
  left  = { direction = "horizontal", side = "before" },
  below = { direction = "vertical", side = "after" },
  above = { direction = "vertical", side = "before" },
}

local spec = SPLIT_MAP[direction]
if not spec then
  error("invalid surface direction: " .. tostring(direction), 0)
end

local res, err = rex.session.move_block{
  session_id = session_id,
  block_id = block_id,
  anchor_block_id = anchor_id,
  direction = spec.direction,
  side = spec.side,
}
if not res then
  error("session.move_block failed: " .. tostring(err), 0)
end

return {
  session_id = session_id,
  block_id = block_id,
  anchor_id = anchor_id,
  direction = direction,
  revision = res.revision,
}
