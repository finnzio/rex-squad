-- rex-squad/lib/ls.lua
-- Inventory terminal blocks with cwd, git worktree root, foreground process,
-- and Program Status Protocol state over a single Rex API connection.

local TERMINAL = "com.superlogical.terminal"

local KNOWN_AGENTS = {
  claude = true,
  codex = true,
  agy = true,
  antigravity = true,
  grok = true,
  opencode = true,
  pi = true,
  cursor = true,
  agent = true,
  gemini = true,
  aider = true,
}

local STATE_SEVERITY = {
  blocked = 5,
  error = 4,
  working = 3,
  done = 2,
  idle = 1,
}

local function normalize_path(path)
  if not path or path == "" then return nil end
  local p = path:gsub("\\", "/")
  if p:match("^/[A-Za-z]:/") then
    p = p:sub(2)
  end
  if #p > 1 and not p:match("^[A-Za-z]:/$") then
    p = p:gsub("/+$", "")
  end
  return p
end

local function decode_url_path(raw)
  if not raw or raw == "" then return nil end
  local path = raw:match("^file://[^/]*(/.*)$") or raw
  path = path:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end)
  return normalize_path(path)
end

local worktree_cache = {}
local function git_worktree_root(dir)
  if not dir or dir == "" then return nil end
  if worktree_cache[dir] ~= nil then
    return worktree_cache[dir] or nil
  end
  local r = rex.exec({ "git", "-C", dir, "rev-parse", "--show-toplevel" }, { timeout = 3 })
  if r and r.ok and r.stdout and r.stdout ~= "" then
    local root = normalize_path((r.stdout:gsub("[\r\n]+$", "")))
    worktree_cache[dir] = root
    return root
  end
  worktree_cache[dir] = false
  return nil
end

local function collect_live_pids(proc)
  local pids = {}
  local has_any = false
  if not proc then return pids, false end
  if proc.foreground and proc.foreground.pid then
    pids[proc.foreground.pid] = true
    has_any = true
  end
  if proc.child and proc.child.pid then
    pids[proc.child.pid] = true
    has_any = true
  end
  if proc.ancestors then
    for _, anc in ipairs(proc.ancestors) do
      if anc.pid then
        pids[anc.pid] = true
        has_any = true
      end
    end
  end
  return pids, has_any
end

local function filter_live_records(records, live_pids, has_live_pids)
  local active = {}
  if not records then return active end
  for _, rec in ipairs(records) do
    local owned = true
    if rec.owner and rec.owner.pid and has_live_pids then
      if not live_pids[rec.owner.pid] then
        owned = false
      end
    end
    if owned then
      table.insert(active, rec)
    end
  end
  return active
end

local function detect_agent(proc, active_records)
  if proc then
    local fg = proc.foreground and (proc.foreground.name or ""):lower() or ""
    if fg ~= "" and KNOWN_AGENTS[fg] then
      return fg
    end
    if proc.ancestors then
      for _, anc in ipairs(proc.ancestors) do
        local name = (anc.name or ""):lower()
        if name ~= "" and KNOWN_AGENTS[name] then
          return name
        end
      end
    end
    local child = proc.child and (proc.child.name or ""):lower() or ""
    if child ~= "" and KNOWN_AGENTS[child] then
      return child
    end
  end
  for _, rec in ipairs(active_records) do
    local app = (rec.effective_app or rec.app or ""):lower()
    if app ~= "" and KNOWN_AGENTS[app] then
      return app
    end
  end
  return nil
end

local function summarize_status(proc, active_records)
  if proc and proc.last_exit ~= nil then
    return "exited", nil, nil, proc.last_exit.exit_code
  end
  if #active_records == 0 then
    return "unknown", nil, nil, nil
  end
  -- Aggregate across all live records (root and children) so a blocked or
  -- working child record is never hidden behind an idle root record.
  local best_state = nil
  local best_sev = 0
  local best_kind = nil
  local best_msg = nil
  for _, rec in ipairs(active_records) do
    local st = rec.state or "idle"
    local sev = STATE_SEVERITY[st] or 1
    if sev > best_sev then
      best_sev = sev
      best_state = st
      best_kind = rec.kind
      best_msg = rec.msg or rec.title
    end
  end
  return best_state or "idle", best_kind, best_msg, nil
end

local function collect_session(session_id, session_label, args, out)
  local view, verr = rex.session.view{ session_id = session_id }
  if not view then
    error("session.view failed for " .. tostring(session_id) .. ": " .. tostring(verr), 0)
  end
  local listed, lerr = rex.session.list_blocks{ session_id = session_id }
  if not listed then
    error("session.list_blocks failed for " .. tostring(session_id) .. ": " .. tostring(lerr), 0)
  end

  local window_labels = {}
  local active_window_id = view.active_window_id
  for _, w in ipairs(view.windows or {}) do
    window_labels[w.window_id] = w.label or ""
  end

  local filter_wt = args.worktree and normalize_path(args.worktree) or nil
  local idle_only = args.idle_only == true or args.idle_only == "true"
  local self_block = args.self_block or ""

  for _, b in ipairs(listed.blocks or {}) do
    if b.creator_name == TERMINAL then
      local pwd_res = rex.block.call(TERMINAL, "pwd", { session_id = session_id, block_id = b.block_id })
      local proc_res = rex.block.call(TERMINAL, "process", { session_id = session_id, block_id = b.block_id })
      local st_res = rex.block.call(TERMINAL, "program_status", { session_id = session_id, block_id = b.block_id })

      local cwd = nil
      if proc_res and proc_res.foreground and proc_res.foreground.cwd then
        cwd = normalize_path(proc_res.foreground.cwd)
      elseif proc_res and proc_res.child and proc_res.child.cwd then
        cwd = normalize_path(proc_res.child.cwd)
      elseif pwd_res and pwd_res.pwd then
        cwd = decode_url_path(pwd_res.pwd)
      end

      local wt_root = git_worktree_root(cwd)
      local effective_root = wt_root or cwd

      local live_pids, has_live_pids = collect_live_pids(proc_res)
      local raw_records = (st_res and st_res.records) or {}
      local active_records = filter_live_records(raw_records, live_pids, has_live_pids)
      local status, blocked_kind, status_msg, exit_code = summarize_status(proc_res, active_records)
      local agent = detect_agent(proc_res, active_records)
      local fg_name = proc_res and proc_res.foreground and proc_res.foreground.name or nil
      local child_name = proc_res and proc_res.child and proc_res.child.name or nil

      local include = true
      if filter_wt and effective_root ~= filter_wt then
        include = false
      end
      if include and idle_only then
        -- Only recommend verified agents that are not self and have no working/blocked/error state.
        if b.block_id == self_block or agent == nil then
          include = false
        elseif status == "idle" or status == "done" or status == "unknown" then
          include = true
        else
          include = false
        end
      end

      if include then
        local priority = 7
        if agent ~= nil and status == "idle" then
          priority = 1
        elseif agent ~= nil and status == "done" then
          priority = 2
        elseif agent ~= nil and status == "unknown" then
          priority = 3
        elseif status == "working" then
          priority = 4
        elseif status == "blocked" then
          priority = 5
        elseif status == "error" then
          priority = 6
        elseif status == "exited" then
          priority = 9
        end

        table.insert(out, {
          session_id = session_id,
          session_label = session_label or "",
          window_id = b.window_id,
          window_label = b.window_id and (window_labels[b.window_id] or "") or nil,
          active_window = (b.window_id ~= nil and b.window_id == active_window_id),
          block_id = b.block_id,
          label = b.label or "",
          placement = b.placement or "detached",
          cwd = cwd,
          worktree = wt_root,
          foreground = fg_name,
          child = child_name,
          agent = agent,
          status = status,
          blocked_kind = blocked_kind,
          status_msg = status_msg,
          exit_code = exit_code,
          is_self = (self_block ~= "" and b.block_id == self_block),
          reuse_priority = priority,
        })
      end
    end
  end
end

local args = rex.args or {}
local scan_all = args.all == true or args.all == "true"
local results = {}

if scan_all then
  local sessions, err = rex.call("session.list")
  if not sessions then
    error("session.list failed: " .. tostring(err), 0)
  end
  for _, s in ipairs(sessions.sessions or {}) do
    collect_session(s.session_id, s.label, args, results)
  end
else
  local sid = args.session_id or rex.session_id
  if not sid or sid == "" then
    error("no target session_id; run inside Rex or pass --session/--all", 0)
  end
  local label = ""
  local sessions = rex.call("session.list")
  if sessions and sessions.sessions then
    for _, s in ipairs(sessions.sessions) do
      if s.session_id == sid then
        label = s.label or ""
        break
      end
    end
  end
  collect_session(sid, label, args, results)
end

table.sort(results, function(a, b)
  if a.reuse_priority ~= b.reuse_priority then
    return a.reuse_priority < b.reuse_priority
  end
  if (a.window_label or "") ~= (b.window_label or "") then
    return (a.window_label or "") < (b.window_label or "")
  end
  return a.block_id < b.block_id
end)

return { blocks = results, empty = (#results == 0) }
