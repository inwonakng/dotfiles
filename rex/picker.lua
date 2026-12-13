-- Run by Hammerspoon on the Mac, once per server. The event loop and
-- blocking stdin reader run in separate `rex do` processes so neither
-- has to poll, and choosing a remote row never needs a new SSH connection.
local function call(method, args)
  local result, err = rex.call(method, args)
  if not result then error(method .. ": " .. tostring(err), 0) end
  return result
end

local function emit(message)
  print(rex.json.encode(message))
  io.flush()
end

local function handle_target(target)
  if target.close_session then
    assert(target.session_id and target.revision and not target.window_id and not target.block_id, "Invalid session target")
    local args = { session_id = target.session_id }
    call("session.attach", args)
    -- Don't destroy a session that gained tabs while the picker was stale.
    if call("session.view", args).revision ~= target.revision then
      error("Session changed. Please confirm again.", 0)
    end
    call("session.destroy", args)
    return
  end
  if target.close_tab then
    -- Without a window ID Rex would close the active tab instead.
    assert(target.session_id and target.window_id, "Missing tab target")
    call("session.attach", { session_id = target.session_id })
    call("session.close_window", { session_id = target.session_id, window_id = target.window_id })
    return
  end
  if target.block_id then
    call("session.attach", { session_id = target.session_id })
    call("session.focus_block", { session_id = target.session_id, block_id = target.block_id })
  end
  call("client.perform", {
    client_id = rex.client_id,
    action = "session.select",
    args = { session_id = target.session_id, window_id = target.window_id },
  })
end

if rex.args.select then
  for line in io.lines() do
    local ok, err = pcall(handle_target, rex.json.decode(line))
    emit(ok and { ok = true } or { error = tostring(err) })
  end
  return
end

-- Publish only display data and stable IDs. Never write a pane's label.
local sessions, panes = {}, {}
local priority = { error = 4, blocked = 3, working = 2, done = 1 }
local function strongest(items, field)
  local best
  for _, item in ipairs(items) do
    local status = item[field]
    if (priority[status] or 0) > (priority[best] or 0) then best = status end
  end
  return best
end

local function publish()
  for _, session in ipairs(sessions) do
    for _, tab in ipairs(session.children or {}) do tab.status = strongest(tab.children, "status") end
    session.status = strongest(session.children or {}, "status")
  end
  emit({ sessions = sessions })
end

local function describe(pane, fg)
  local name = fg and fg.name ~= "login" and fg.name or "shell"
  pane.label = pane.custom or name
  pane.directory = fg and fg.cwd and fg.cwd:match("([^/]+)/*$")
end

local function program_status(session, block)
  local result = rex.call("block.method", {
    session_id = session, block_id = block, method = "program_status", args = {},
  })
  return strongest(result and result.records or {}, "state")
end

local function refresh(session)
  local v = rex.call("session.view", { session_id = session.id })
  if not v then return end -- closed while the layout was settling
  session.revision = v.revision
  session.children = {}
  for _, w in ipairs(v.windows or {}) do
    local tab = { id = w.window_id, label = w.label, children = {} }
    table.insert(session.children, tab)
    for _, layer in ipairs(w.layers or {}) do
      for _, b in ipairs(layer.blocks or {}) do
        local pane = panes[b.block_id]
        local custom = b.label ~= "shell" and b.label or nil
        if not pane or pane.custom ~= custom then
          pane = { id = b.block_id, custom = custom }
          local p = rex.call("block.method", {
            session_id = session.id, block_id = b.block_id, method = "process", args = {},
          })
          describe(pane, p and p.foreground)
          pane.status = program_status(session.id, b.block_id)
          panes[b.block_id] = pane
        end
        table.insert(tab.children, pane)
      end
    end
  end
end

local function rebuild(list)
  sessions = {}
  for _, s in ipairs(list) do
    local session = { id = s.session_id, label = s.label }
    refresh(session)
    table.insert(sessions, session)
  end
  publish()
end

-- Coalesce layout bursts, including moves between sessions.
local pending, dirty, relist = nil, {}, false
local function schedule(ctx)
  if ctx and ctx.session_id then dirty[ctx.session_id] = true else relist = true end
  if pending then return end
  pending = rex.after(0.15, function()
    pending = nil
    if relist then
      rebuild(call("session.list", {}).sessions or {})
    else
      for _, session in ipairs(sessions) do
        if dirty[session.id] then refresh(session) end
      end
      publish()
    end
    dirty, relist = {}, false
  end)
end

for _, event in ipairs({ "session_created", "session_destroyed", "session_moved", "session_label_changed" }) do
  rex.on(event, function() schedule() end)
end
rex.on("session_view_changed", schedule)
rex.on("block_closed", function(ctx, ev) panes[ctx.block_id or ev.block_id] = nil end)
-- A report can replace or clear only one of several records in a terminal.
local function status_changed(ctx, ev)
  local pane = panes[ctx.block_id or ev.block_id]
  if not pane then return end
  local status = program_status(ctx.session_id or ev.session_id, pane.id)
  if status ~= pane.status then
    pane.status = status
    publish()
  end
end
rex.on("terminal.program_status_changed", status_changed)
rex.on("terminal.program_status_removed", status_changed)
rex.on("terminal.process_changed", function(ctx, ev)
  local pane = panes[ctx.block_id or ev.block_id]
  if not pane then return end
  local label, dir = pane.label, pane.directory
  describe(pane, ev.foreground or (ev.payload or {}).foreground)
  if label ~= pane.label or dir ~= pane.directory then publish() end
end)

if rex.args.discover then
  local client
  for _, c in ipairs(call("client.list", {}).clients) do
    if c.info and c.info.kind == "app" and c.info.platform == "macos" then
      client = c.info.label
      break
    end
  end
  if not client then rex.stop(); return end
  emit({ client = client, hosts = rex.servers() })
end
rebuild(call("session.attach_all", { event_scope = "all" }).sessions or {})
