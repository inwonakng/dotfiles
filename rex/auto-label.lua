-- Names panes "[host] <tab>/<program>", such as "[gpu01] pi-console/nvim".
-- Unnamed tabs ("Window 89abcdef") use the pane's directory instead.
--
-- Run by auto-label.sh, which init.lua starts; see there to stop or reset.
-- Only renames panes that still have Rex's default label ("shell") or the
-- label this script gave them, so panes you name yourself and the popups in
-- helpers.lua keep their names.
--
--   rex do auto-label.lua --all       keep labels up to date, in every session
--   rex do auto-label.lua reset=true  give this script's panes back "shell"

local DEFAULT_LABEL = "shell"
local MAX_LABEL = 128
local is_mac = (os.getenv("OSTYPE") or ""):match("^darwin")
local host = is_mac and "local" or (os.getenv("HOSTNAME") or ""):match("^[^.]+")
local HOST_PREFIX = host and "[" .. host .. "] " or ""
-- How long a layout change waits for the rest of its burst.
local VIEW_SETTLE_SECS = 0.3
-- How long a program must stay in front before its pane is renamed, so
-- short commands such as `ls` or a quick `git status` rename nothing.
local PROCESS_SETTLE_SECS = 2

local HOME = os.getenv("HOME") or ""
local STATE_FILE = (os.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state"))
  .. "/rex/auto-label.json"

-- block_id -> the label this script last gave it. Kept in a file so a
-- restarted watcher still knows which labels are its own.
local owned = {}

local function load_owned()
  local f = io.open(STATE_FILE)
  if not f then return end
  local ok, data = pcall(rex.json.decode, f:read("*a"))
  f:close()
  if ok and type(data) == "table" then owned = data end
end

local function save_owned()
  local f, err = io.open(STATE_FILE, "w")
  if not f then rex.log("warn", "auto-label: " .. tostring(err)); return end
  -- An empty table would encode as [], which reads back fine either way.
  f:write(rex.json.encode(owned))
  f:close()
end

local function call(method, args)
  local res, err = rex.call(method, args)
  if res == nil then error(method .. ": " .. tostring(err), 0) end
  return res
end

local function basename(path)
  if not path or path == "" then return nil end
  if path == HOME then return "~" end
  return path:match("([^/]+)/*$") or path
end

-- block_id -> { program = name or false, cwd = path }, from process_changed
-- and pwd_changed events, so most renames need no calls to read them.
-- program is false when Rex can't tell: it shows login, the root-owned
-- wrapper around the shell (e.g. for sandboxed programs). Such panes are
-- named after their tab alone.
local procs = {}

local function proc_from(fg)
  if not fg or not fg.name then return nil end
  return { program = fg.name ~= "login" and fg.name, cwd = fg.cwd }
end

local function fetch_proc(sid, block_id)
  local ok, p = pcall(call, "block.method", {
    session_id = sid, block_id = block_id, method = "process", args = {},
  })
  procs[block_id] = ok and proc_from(p.foreground) or nil
  return procs[block_id]
end

local function url_path(url)
  local path = url and url:match("^file://[^/]*(/.*)$")
  return path and (path:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- sid -> the last session.view read: its revision, each window's label,
-- and each placed block's window and label (kept current with our renames).
local views = {}
-- sid -> set of view revisions that our own renames produced.
local own_revs = {}

-- Rename one pane if it is ours and its name is out of date. Returns true
-- when `owned` changed and needs saving.
local function relabel_block(sid, view, block_id)
  local b = view.blocks[block_id]
  if not b or not (b.label == DEFAULT_LABEL or b.label == owned[block_id]) then return false end
  local proc = procs[block_id] or fetch_proc(sid, block_id)
  if not proc then return false end
  local tab = view.tabs[b.window_id]
  if tab:match("^Window %x+$") then tab = basename(proc.cwd) or tab end
  local title = proc.program and tab .. "/" .. proc.program or tab
  local label = (HOST_PREFIX .. title):sub(1, MAX_LABEL)
  if label ~= b.label then
    local res = call("session.set_block_label", {
      session_id = sid, block_id = block_id, label = label,
    })
    own_revs[sid] = own_revs[sid] or {}
    if res.revision then own_revs[sid][res.revision] = true end
    b.label = label
  end
  if owned[block_id] == label then return false end
  owned[block_id] = label
  return true
end

-- Read the layout and rename every pane of ours in the session.
local function relabel_session(sid)
  local ok, v = pcall(call, "session.view", { session_id = sid })
  if not ok then views[sid] = nil; return end -- the session may be gone already
  local view = { revision = v.revision, tabs = {}, blocks = {} }
  for _, w in ipairs(v.windows or {}) do
    view.tabs[w.window_id] = w.label
    for _, layer in ipairs(w.layers or {}) do
      for _, b in ipairs(layer.blocks or {}) do
        view.blocks[b.block_id] = { window_id = w.window_id, label = b.label }
      end
    end
  end
  views[sid] = view
  -- Events up to this revision are already covered.
  for rev in pairs(own_revs[sid] or {}) do
    if rev <= view.revision then own_revs[sid][rev] = nil end
  end
  local changed = false
  for block_id in pairs(view.blocks) do
    if relabel_block(sid, view, block_id) then changed = true end
  end
  if changed then save_owned() end
end

local function sessions()
  return call("session.list", {}).sessions or {}
end

-- Forget blocks that no longer exist, so the state file doesn't grow.
local function prune()
  local alive = {}
  for _, s in ipairs(sessions()) do
    for _, b in ipairs(call("session.list_blocks", { session_id = s.session_id }).blocks or {}) do
      alive[b.block_id] = true
    end
  end
  local changed = false
  for id in pairs(owned) do
    if not alive[id] then owned[id] = nil; changed = true end
  end
  if changed then save_owned() end
end

-- `rex do` can only call a session it is attached to. Attach to all of them;
-- scope "all" keeps the terminal events that --all subscribed to.
call("session.attach_all", { event_scope = "all" })
load_owned()

if rex.args.reset then
  for _, s in ipairs(sessions()) do
    for _, b in ipairs(call("session.list_blocks", { session_id = s.session_id }).blocks or {}) do
      if owned[b.block_id] and b.label == owned[b.block_id] then
        call("session.set_block_label", {
          session_id = s.session_id, block_id = b.block_id, label = DEFAULT_LABEL,
        })
      end
    end
  end
  owned = {}
  save_owned()
  return
end

-- One timer per key, restarted by each event, so a burst of events leads
-- to one rename pass once it settles.
local pending = {}
local function debounce(key, secs, fn)
  if pending[key] then pending[key]:cancel() end
  pending[key] = rex.after(secs, function()
    pending[key] = nil
    fn()
  end)
end

-- Panes created, moved or closed, and tabs renamed: reread the layout.
-- Skips the change each of our own renames causes, and stale events.
rex.on("session_view_changed", function(ctx, ev)
  local sid, rev = ctx.session_id, ev.revision
  if not sid then return end
  if rev and own_revs[sid] and own_revs[sid][rev] then
    own_revs[sid][rev] = nil
    return
  end
  if rev and views[sid] and rev <= views[sid].revision then return end
  debounce(sid, VIEW_SETTLE_SECS, function() relabel_session(sid) end)
end)

-- A different program in front, or (for unnamed tabs) a new directory:
-- rename that pane alone, once the program has stayed for a while.
local function relabel_later(sid, block_id)
  debounce(block_id, PROCESS_SETTLE_SECS, function()
    local view = views[sid]
    if view and view.blocks[block_id] then
      if relabel_block(sid, view, block_id) then save_owned() end
    else
      relabel_session(sid) -- a pane this watcher hasn't seen yet
    end
  end)
end

rex.on("terminal.process_changed", function(ctx, ev)
  local block_id = ctx.block_id or ev.block_id
  if not (ctx.session_id and block_id) then return end
  procs[block_id] = proc_from(ev.foreground or (ev.payload or {}).foreground)
  relabel_later(ctx.session_id, block_id)
end)

rex.on("terminal.pwd_changed", function(ctx, ev)
  local block_id = ctx.block_id or ev.block_id
  if not (ctx.session_id and block_id) then return end
  local path = url_path(ev.pwd or (ev.payload or {}).pwd)
  if procs[block_id] and path then procs[block_id].cwd = path end
  relabel_later(ctx.session_id, block_id)
end)

rex.on("block_closed", function(ctx, ev)
  local block_id = ev.block_id
  if not block_id then return end
  procs[block_id] = nil
  if pending[block_id] then pending[block_id]:cancel(); pending[block_id] = nil end
  local view = ctx.session_id and views[ctx.session_id]
  if view then view.blocks[block_id] = nil end
end)

rex.on("session_destroyed", function(ctx)
  if ctx.session_id then views[ctx.session_id] = nil; own_revs[ctx.session_id] = nil end
end)

prune()
for _, s in ipairs(sessions()) do
  local ok, err = pcall(relabel_session, s.session_id)
  if not ok then print("Error: " .. tostring(err)) end
end
rex.every(3600, prune)
