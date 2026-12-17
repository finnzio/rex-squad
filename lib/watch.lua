-- rex-squad/lib/watch.lua
-- Event-driven watcher for Rex worker blocks (zero polling).
-- Modes:
--   any    (default): stop on the first matching event from any worker
--   all             : stop once every worker has settled (terminal exit/close,
--                     or done/idle when --on-done is enabled)
--   follow          : stream all matching events until every worker exits/closes

local TERMINAL = "com.superlogical.terminal"

local SAFE_STATES = {
  idle = true,
  working = true,
  done = true,
  blocked = true,
  error = true,
}

local SAFE_KINDS = {
  permission = true,
  question = true,
  auth = true,
}

local SAFE_REASONS = {
  request = true,
  exit = true,
  session = true,
  closed = true,
  not_found = true,
}

local args = rex.args or {}
local workers = args.workers
if type(workers) ~= "table" or #workers == 0 then
  error("watch requires at least one worker block_id", 0)
end

local notify_block = args.notify
local notify_session = args.notify_session
local watch_done = args.on_done == true
local mode = args.mode or "any"
local ready_file = args.ready_file

if mode ~= "any" and mode ~= "all" and mode ~= "follow" then
  error("invalid watch mode: " .. tostring(mode), 0)
end

local target_set = {}
local live_targets = {}
local unsettled = {}
local live_count = 0
local unsettled_count = 0
local active_sigs = {} -- active_sigs[block_id][record_id] = sig

for _, wid in ipairs(workers) do
  if type(wid) ~= "string" or wid == "" then
    error("invalid worker block_id", 0)
  end
  if notify_block and wid == notify_block then
    error("watch refuses to monitor its own --notify target to prevent wake loops", 0)
  end
  if not target_set[wid] then
    target_set[wid] = true
    live_targets[wid] = true
    unsettled[wid] = true
    live_count = live_count + 1
    unsettled_count = unsettled_count + 1
    active_sigs[wid] = {}
  end
end

local function is_not_found_err(err)
  if not err then return false end
  local lower = tostring(err):lower()
  return lower:find("not found", 1, true) ~= nil or lower:find("not_found", 1, true) ~= nil
end

local function resolve_block_session(block_id, preferred_session)
  if preferred_session and preferred_session ~= "" then
    local listed = rex.session.list_blocks{ session_id = preferred_session }
    if listed and listed.blocks then
      for _, b in ipairs(listed.blocks) do
        if b.block_id == block_id then
          return preferred_session
        end
      end
    end
  end
  local sessions, serr = rex.call("session.list")
  if not sessions then
    return nil, "session.list failed: " .. tostring(serr)
  end
  for _, s in ipairs(sessions.sessions or {}) do
    local listed = rex.session.list_blocks{ session_id = s.session_id }
    if listed and listed.blocks then
      for _, b in ipairs(listed.blocks) do
        if b.block_id == block_id then
          return s.session_id
        end
      end
    end
  end
  return nil, "block not found in any session: " .. tostring(block_id)
end

if notify_block and notify_block ~= "" then
  local resolved, rerr = resolve_block_session(notify_block, notify_session or rex.session_id)
  if not resolved then
    error("failed to resolve --notify block session: " .. tostring(rerr), 0)
  end
  notify_session = resolved
end

local function json_escape(str)
  return tostring(str)
    :gsub("\\", "\\\\")
    :gsub("\"", "\\\"")
    :gsub("\n", "\\n")
    :gsub("\r", "\\r")
    :gsub("\t", "\\t")
end

local function emit_event(ev_obj)
  local parts = {}
  for k, v in pairs(ev_obj) do
    local encoded
    if type(v) == "number" or type(v) == "boolean" then
      encoded = tostring(v)
    else
      encoded = "\"" .. json_escape(v) .. "\""
    end
    table.insert(parts, "\"" .. json_escape(k) .. "\":" .. encoded)
  end
  table.sort(parts)
  io.write("{" .. table.concat(parts, ",") .. "}\n")
  io.flush()
end

local notify_failed = false

-- Only controlled identifiers and numeric status values are submitted to the
-- parent terminal. Untrusted program msg/title stay in JSONL output/logs only.
local function send_notify(ev_obj)
  if not notify_block or notify_block == "" then return true end
  local summary = string.format(
    "[rex-squad watch] worker=%s event=%s",
    ev_obj.block_id,
    ev_obj.event
  )
  if ev_obj.state and SAFE_STATES[ev_obj.state] then
    summary = summary .. " state=" .. ev_obj.state
  end
  if ev_obj.kind and SAFE_KINDS[ev_obj.kind] then
    summary = summary .. " kind=" .. ev_obj.kind
  end
  if type(ev_obj.exit_code) == "number" then
    summary = summary .. " exit_code=" .. tostring(ev_obj.exit_code)
  end
  if ev_obj.reason and SAFE_REASONS[ev_obj.reason] then
    summary = summary .. " reason=" .. ev_obj.reason
  end
  summary = summary .. ". Inspect with: rex capture -b " .. ev_obj.block_id .. " --trim"

  local res, err = rex.block.call(TERMINAL, "input", {
    session_id = notify_session,
    block_id = notify_block,
    parts = {
      { paste = summary },
      { key = "enter" },
    },
  })
  if not res then
    notify_failed = true
    io.stderr:write("rex-squad watch: failed to notify " .. notify_block .. ": " .. tostring(err) .. "\n")
    io.stderr:flush()
    return false
  end
  return true
end

local stopped = false

local function stop_watch(code)
  if stopped then return end
  stopped = true
  rex.stop(code)
end

local function mark_settled(block_id, is_terminal)
  if unsettled[block_id] then
    unsettled[block_id] = nil
    unsettled_count = unsettled_count - 1
  end
  if is_terminal and live_targets[block_id] then
    live_targets[block_id] = nil
    live_count = live_count - 1
  end
end

local function finish_if_needed(block_id, is_terminal, settles_worker)
  if is_terminal or settles_worker then
    mark_settled(block_id, is_terminal)
  end
  local exit_code = notify_failed and 1 or 0
  if mode == "any" then
    stop_watch(exit_code)
  elseif mode == "all" and (unsettled_count <= 0 or live_count <= 0) then
    stop_watch(exit_code)
  elseif mode == "follow" and live_count <= 0 then
    stop_watch(exit_code)
  end
end

local function handle_trigger(ev_obj, is_terminal, settles_worker, rec_id)
  if stopped then return end
  if not is_terminal then
    local key = rec_id or "__root__"
    local sig = table.concat({
      tostring(ev_obj.event or ""),
      tostring(ev_obj.state or ""),
      tostring(ev_obj.kind or ""),
      tostring(ev_obj.msg or ""),
    }, "|")
    if active_sigs[ev_obj.block_id][key] == sig then
      return
    end
    active_sigs[ev_obj.block_id][key] = sig
  end

  emit_event(ev_obj)
  send_notify(ev_obj)
  finish_if_needed(ev_obj.block_id, is_terminal, settles_worker)
end

local function process_status_record(wid, rec, explicit_id)
  if not rec then return end
  local rec_id = explicit_id or rec.id or "__root__"
  local state = rec.state
  local is_exception = (state == "blocked" or state == "error")
  local is_done = (watch_done and (state == "done" or state == "idle"))

  if not is_exception and not is_done then
    -- Reset deduplication signature when the record transitions back to working/idle.
    active_sigs[wid][rec_id] = nil
    return
  end

  local ev_obj = {
    block_id = wid,
    event = "program_status",
    state = state,
    msg = rec.msg or rec.title or "",
  }
  if rec.id and rec.id ~= "" then
    ev_obj.record_id = rec.id
  end
  if rec.kind and rec.kind ~= "" then
    ev_obj.kind = rec.kind
  end
  handle_trigger(ev_obj, false, is_done, rec_id)
end

-- Register handlers before taking the initial snapshot so events arriving during
-- startup are not missed.
rex.on("terminal.program_status_changed", function(ctx, ev)
  local wid = ctx.block_id or ev.block_id
  if not wid or not live_targets[wid] then return end
  process_status_record(wid, ev.record, ev.id)
end)

rex.on("terminal.program_status_removed", function(ctx, ev)
  local wid = ctx.block_id or ev.block_id
  if not wid or not active_sigs[wid] then return end
  if ev.ids then
    for _, id in ipairs(ev.ids) do
      active_sigs[wid][id == "" and "__root__" or id] = nil
    end
  end
end)

rex.on("terminal.child_exited", function(ctx, ev)
  local wid = ctx.block_id or ev.block_id
  if not wid or not live_targets[wid] then return end
  handle_trigger({
    block_id = wid,
    event = "child_exited",
    exit_code = ev.exit_code,
    msg = ev.error or "",
  }, true, true, nil)
end)

rex.on("block_closed", function(ctx, ev)
  local wid = ev.block_id or ctx.block_id
  if not wid or not live_targets[wid] then return end
  handle_trigger({
    block_id = wid,
    event = "block_closed",
    reason = ev.reason or "closed",
  }, true, true, nil)
end)

-- Initial snapshot across all workers and all status records.
for _, wid in ipairs(workers) do
  if stopped then break end
  if live_targets[wid] then
    local proc, perr = rex.block.call(TERMINAL, "process", { session_id = rex.session_id, block_id = wid })
    if not proc then
      if is_not_found_err(perr) then
        handle_trigger({ block_id = wid, event = "block_closed", reason = "not_found" }, true, true, nil)
      else
        error("failed to inspect worker " .. wid .. ": " .. tostring(perr), 0)
      end
    elseif proc.last_exit ~= nil then
      handle_trigger({
        block_id = wid,
        event = "child_exited",
        exit_code = proc.last_exit.exit_code,
        msg = proc.last_exit.error or "",
      }, true, true, nil)
    else
      local st, serr = rex.block.call(TERMINAL, "program_status", { session_id = rex.session_id, block_id = wid })
      if not st then
        if is_not_found_err(serr) then
          handle_trigger({ block_id = wid, event = "block_closed", reason = "not_found" }, true, true, nil)
        else
          error("failed to query program_status for " .. wid .. ": " .. tostring(serr), 0)
        end
      else
        for _, rec in ipairs(st.records or {}) do
          if stopped then break end
          process_status_record(wid, rec, rec.id)
        end
      end
    end
  end
end

if ready_file and ready_file ~= "" then
  local fh = io.open(ready_file, "w")
  if fh then
    fh:write("ready\n")
    fh:close()
  end
end
