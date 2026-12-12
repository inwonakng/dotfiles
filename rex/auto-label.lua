-- Names panes "<tab>/<program>", such as "pi-console/nvim", so the quick
-- switcher (Go to Anything) shows which tab each pane is in. Unnamed tabs
-- ("Window 89abcdef") use the pane's directory instead.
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
local DEBOUNCE_SECS = 0.3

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

-- The foreground process of one terminal block: whether Rex reported one,
-- its program name (nil when unknown), and its directory.
local function foreground(sid, block_id)
  local ok, p = pcall(call, "block.method", {
    session_id = sid, block_id = block_id, method = "process", args = {},
  })
  local fg = ok and p.foreground
  if not fg then return false end
  -- login is the root-owned wrapper around the shell. It shows up in front
  -- when Rex can't see the real program, so it names nothing useful; such
  -- panes are named after their tab alone.
  if fg.name == "login" then return true, nil, fg.cwd end
  return true, fg.name, fg.cwd
end

local function relabel_session(sid)
  local ok, v = pcall(call, "session.view", { session_id = sid })
  if not ok then return end -- the session may be gone already
  local tab_label = {}
  for _, w in ipairs(v.windows or {}) do tab_label[w.window_id] = w.label end

  local changed = false
  for _, b in ipairs(call("session.list_blocks", { session_id = sid }).blocks or {}) do
    local ours = b.label == DEFAULT_LABEL or b.label == owned[b.block_id]
    local tab = tab_label[b.window_id]
    if ours and b.placement == "placed" and tab then
      local found, program, cwd = foreground(sid, b.block_id)
      if found then
        if tab:match("^Window %x+$") then tab = basename(cwd) or tab end
        local label = (program and tab .. "/" .. program or tab):sub(1, MAX_LABEL)
        if label ~= b.label then
          call("session.set_block_label", {
            session_id = sid, block_id = b.block_id, label = label,
          })
        end
        if owned[b.block_id] ~= label then
          owned[b.block_id] = label
          changed = true
        end
      end
    end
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

-- Relabel a session once per burst of changes: session_view_changed follows
-- almost every layout change, including the relabels themselves.
local pending = {}
local function schedule(ctx)
  local sid = ctx.session_id
  if not sid then return end
  if pending[sid] then pending[sid]:cancel() end
  pending[sid] = rex.after(DEBOUNCE_SECS, function()
    pending[sid] = nil
    relabel_session(sid)
  end)
end

for _, event in ipairs{
  "session_view_changed",     -- panes created, moved, or closed; tabs renamed
  "terminal.process_changed", -- a different program in front
  "terminal.pwd_changed",     -- the directory unnamed tabs are named after
} do
  rex.on(event, schedule)
end

prune()
for _, s in ipairs(sessions()) do
  local ok, err = pcall(relabel_session, s.session_id)
  if not ok then print("Error: " .. tostring(err)) end
end
rex.every(3600, prune)
