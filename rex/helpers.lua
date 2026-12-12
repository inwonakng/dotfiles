-- Custom actions ported from ../tmux/scripts. Loaded by init.lua.
--
-- Every action that shows a picker also accepts its answer as an argument,
-- so it can run without a person, e.g. `rex do move_tab_to_session to=ID`.
--
-- Calls go through rex.call with explicit IDs: Rex 1.0.1's rex.session and
-- rex.block helpers lack some methods (such as transfer_window).

local TERM = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"

-- Call a server method, raising its error. A connection only reaches
-- sessions it is attached to, so attach to all of them and retry once.
local function call(method, args)
  local res, err = rex.call(method, args)
  if res == nil and tostring(err):find("not attached", 1, true) then
    rex.call("session.attach_all", { event_scope = "session" })
    res, err = rex.call(method, args)
  end
  if res == nil then error(method .. ": " .. tostring(err), 0) end
  return res
end

local function block_method(session_id, block_id, method, args)
  return call("block.method", {
    session_id = session_id, block_id = block_id, method = method, args = args or {},
  })
end

local function view(session_id)
  return call("session.view", { session_id = session_id })
end

-- Find the window, layer and block entry in a view that match pred.
local function locate(v, pred)
  for _, w in ipairs(v.windows or {}) do
    for _, layer in ipairs(w.layers or {}) do
      for _, b in ipairs(layer.blocks or {}) do
        if pred(b) then return w, layer, b end
      end
    end
  end
end

local function by_id(id)
  return function(b) return b.block_id == id end
end

local function current_window(v, ctx)
  local w = ctx.block_id and locate(v, by_id(ctx.block_id))
  if w then return w end
  for _, win in ipairs(v.windows or {}) do
    if win.window_id == v.active_window_id then return win end
  end
end

local function url_decode(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- The block's working directory: what the shell reported (OSC 7), else the
-- foreground process's directory, like tmux's pane_current_path.
local function block_cwd(ctx)
  if not ctx.block_id then return nil end
  local ok, r = pcall(block_method, ctx.session_id, ctx.block_id, "pwd")
  if ok and r.pwd then
    local path = r.pwd:match("^file://[^/]*(/.*)$")
    return path and url_decode(path) or r.pwd
  end
  local ok2, p = pcall(block_method, ctx.session_id, ctx.block_id, "process")
  if ok2 and p.foreground then return p.foreground.cwd end
end

local function shell_block(opts, label)
  return { block = { flavor = SHELL, options = opts or {}, label = label } }
end

---------------------------------------------------------------------------
-- Popups (replaces toggle-popup-{scratch,mc}.sh): one floating, labelled
-- terminal per Rex session. Hiding detaches it from every tab, so it keeps
-- running without a minimized capsule and survives closing the tab it was
-- shown in. Showing places it over the current tab.
---------------------------------------------------------------------------

local POPUP_BOUNDS = { 0.1, 0.075, 0.8, 0.85 } -- tmux popup was 80% x 85%

-- Popup panes are labelled "popup/<name>", matching auto-label.lua's
-- "<tab>/<program>" panes. Toggled popups used to be "popup-<name>".
local function popup_label(name) return "popup/" .. name end
local LEGACY_PREFIX = "popup-"
local toggled = {} -- labels of the popups toggle_popup manages

local function find_block(sid, pred)
  for _, b in ipairs(call("session.list_blocks", { session_id = sid }).blocks or {}) do
    if pred(b) then return b end
  end
end

local function hide_popup(sid, block_id)
  call("session.detach_block", { session_id = sid, block_id = block_id })
end

-- Float a detached or elsewhere-placed block over window w.
local function show_popup(sid, w, ctx, block_id)
  -- float_block needs the block in the tiled layout first, so dock it beside
  -- a tiled pane: the focused one if it is tiled, else the first one.
  local tiled = (w.layers or {})[1]
  local anchor
  for _, b in ipairs(tiled and tiled.blocks or {}) do
    if b.block_id == ctx.block_id or not anchor then anchor = b.block_id end
  end
  if not anchor then error("this tab has no tiled pane to show the popup over", 0) end
  call("session.move_block", { session_id = sid, block_id = block_id, anchor_block_id = anchor })
  call("session.float_block", { session_id = sid, block_id = block_id, bounds = POPUP_BOUNDS })
  call("session.focus_block", { session_id = sid, block_id = block_id })
end

local function toggle_popup(ctx, name, command)
  local sid = ctx.session_id
  local label = popup_label(name)
  local v = view(sid)
  local cur = current_window(v, ctx)
  if not cur then error("no current tab", 0) end
  local b = find_block(sid, function(blk)
    return blk.label == label or blk.label == LEGACY_PREFIX .. name
  end)
  if b and b.label ~= label then
    call("session.set_block_label", { session_id = sid, block_id = b.block_id, label = label })
  end

  if not b then
    local opts = { cwd = block_cwd(ctx) }
    if command then opts.command = command end
    call("session.new_layer", {
      session_id = sid,
      window_id = cur.window_id,
      bounds = POPUP_BOUNDS,
      focus = true,
      layout = shell_block(opts, label),
    })
  elseif b.placement == "placed" and b.window_id == cur.window_id then
    if cur.focused_block_id == b.block_id then
      hide_popup(sid, b.block_id)
    else
      call("session.focus_block", { session_id = sid, block_id = b.block_id })
    end
  else
    show_popup(sid, cur, ctx, b.block_id)
  end
end

for _, p in ipairs{
  { "scratch", "Scratch Shell", nil },
  { "mc", "Midnight Commander", { "mc" } },
} do
  local name, title, command = p[1], p[2], p[3]
  toggled[popup_label(name)] = true
  toggled[LEGACY_PREFIX .. name] = true
  rex.action{
    name = "popup_" .. name,
    title = "Toggle Popup: " .. title,
    category = "Dotfiles",
    run = function(ctx) toggle_popup(ctx, name, command) end,
  }
end

-- Hide the focused popup; on any other floating pane, minimize it.
rex.action{
  name = "popup_hide",
  title = "Hide Popup",
  category = "Dotfiles",
  run = function(ctx)
    local b = ctx.block_id and find_block(ctx.session_id, by_id(ctx.block_id))
    if b and toggled[b.label] then
      hide_popup(ctx.session_id, b.block_id)
    else
      rex.client.queue("pane.minimize_floating")
    end
  end,
}

---------------------------------------------------------------------------
-- Chat (replaces toggle-popup-chat.sh): a dedicated "chat" session running
-- irssi. Toggling jumps there, or back to where you were.
---------------------------------------------------------------------------

local CHAT_LABEL = "chat"
local remember_session -- defined under "Last session" below

rex.action{
  name = "chat_session",
  title = "Toggle Chat Session",
  category = "Dotfiles",
  run = function(ctx)
    remember_session(ctx)
    local chat
    for _, s in ipairs(call("session.list", {}).sessions or {}) do
      if s.label == CHAT_LABEL then chat = s.session_id end
    end
    if chat and chat == ctx.session_id then
      rex.client.queue("client.navigate.back")
      return
    end
    if not chat then
      chat = call("session.create", {
        label = CHAT_LABEL,
        initial_windows = {
          { window_label = "irssi", layout = shell_block({ command = { "irssi" } }) },
        },
      }).session_id
    end
    rex.client.queue("session.select", { session_id = chat })
  end,
}

---------------------------------------------------------------------------
-- Scrollback in $EDITOR (replaces edit-in-vim.sh). Opens a near-full-window popup.
-- This Lua runs on the client's machine, but the popup runs on the session's
-- server, so the popup captures the scrollback itself into a file on its own
-- machine. That works the same for local and remote sessions.
---------------------------------------------------------------------------

-- Runs in the popup as: bash -ic SCRIPT bash SESSION_ID BLOCK_ID.
-- bash -i so EDITOR and PATH come from the interactive shell config.
-- .sh: same highlighting as the tmux helper.
local SCROLLBACK_SCRIPT = [[
rex=$(command -v rex) || rex=~/.local/bin/rex
[ -x "$rex" ] || rex="/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
dir=$(mktemp -d) || exit 1
trap 'rm -rf "$dir"' EXIT
file="$dir/scrollback.sh"
if ! "$rex" capture -s "$1" -b "$2" --unwrap --trim >"$file"; then
  read -rp "Could not capture the scrollback. Press Enter to close."
  exit 1
fi
"${EDITOR:-nvim}" "+normal G$" "$file"
]]

rex.action{
  name = "edit_scrollback",
  title = "Edit Scrollback in $EDITOR",
  category = "Dotfiles",
  run = function(ctx)
    local sid, bid = ctx.session_id, ctx.block_id
    if not bid then error("no focused pane", 0) end
    local cur = current_window(view(sid), ctx)
    if not cur then error("no current tab", 0) end
    call("session.new_layer", {
      session_id = sid,
      window_id = cur.window_id,
      bounds = { 0.025, 0.025, 0.95, 0.95 },
      focus = true,
      layout = shell_block({
        command = { "bash", "-ic", SCROLLBACK_SCRIPT, "bash", sid, bid },
        cwd = block_cwd(ctx),
      }, popup_label("scrollback")),
    })
  end,
}

---------------------------------------------------------------------------
-- Swap with the previous/next pane in layout order (tmux swap-pane -U/-D).
---------------------------------------------------------------------------

rex.action{
  name = "swap_pane",
  title = "Swap Pane with Previous/Next",
  category = "Dotfiles",
  args = { direction = "string" }, -- "previous" or "next"
  run = function(ctx, args)
    local _, layer = locate(view(ctx.session_id), by_id(ctx.block_id))
    local blocks = layer and layer.blocks or {}
    if #blocks < 2 then return end
    for i, b in ipairs(blocks) do
      if b.block_id == ctx.block_id then
        local step = args.direction == "previous" and -1 or 1
        local other = blocks[(i - 1 + step) % #blocks + 1]
        call("session.swap_blocks", {
          session_id = ctx.session_id, block_id = b.block_id, other_block_id = other.block_id,
        })
        return
      end
    end
  end,
}

---------------------------------------------------------------------------
-- Transfer (replaces transfer.sh), with pickers in the command palette.
---------------------------------------------------------------------------

-- Sessions as picker items, current session first as transfer.sh did.
local function session_items(ctx, include_current)
  local items, rest = {}, {}
  for _, s in ipairs(call("session.list", {}).sessions or {}) do
    local item = { id = s.session_id, title = s.label, icon = "terminal" }
    if s.session_id ~= ctx.session_id then
      table.insert(rest, item)
    elseif include_current then
      item.detail = "current"
      table.insert(items, item)
    end
  end
  for _, item in ipairs(rest) do table.insert(items, item) end
  return items
end

local function pick(title, items)
  if #items == 0 then error("nothing to choose from", 0) end
  return rex.ui.pick{ title = title, items = items }
end

-- Move a block into a new, unfocused tab of its session; return the tab.
local function break_block(sid, block_id)
  local nw = call("session.new_window", { session_id = sid, focus = false, layout = shell_block() })
  local tmp = nw.block_ids[1]
  call("session.move_block", { session_id = sid, block_id = block_id, anchor_block_id = tmp })
  call("block.close", { session_id = sid, block_id = tmp })
  return nw.window_id
end

rex.action{
  name = "move_tab_to_session",
  title = "Move Tab to Session…",
  category = "Dotfiles",
  args = { to = "string?" },
  run = function(ctx, args)
    local cur = current_window(view(ctx.session_id), ctx)
    if not cur then error("no current tab", 0) end
    local to = args.to or pick("Move tab to session", session_items(ctx, false))
    if not to then return end
    call("session.transfer_window", {
      session_id = ctx.session_id, window_id = cur.window_id, to_session_id = to,
    })
  end,
}

rex.action{
  name = "break_pane_to_session",
  title = "Break Pane to Session…",
  category = "Dotfiles",
  args = { to = "string?" },
  run = function(ctx, args)
    local to = args.to or pick("Break pane to session", session_items(ctx, true))
    if not to then return end
    local window_id = break_block(ctx.session_id, ctx.block_id)
    if to ~= ctx.session_id then
      call("session.transfer_window", {
        session_id = ctx.session_id, window_id = window_id, to_session_id = to,
      })
    end
  end,
}

rex.action{
  name = "move_pane_to_tab",
  title = "Move Pane to Tab…",
  category = "Dotfiles",
  args = { to = "string?" }, -- "SESSION_ID WINDOW_ID"
  run = function(ctx, args)
    local to = args.to
    if not to then
      local items = {}
      for _, s in ipairs(session_items(ctx, true)) do
        for i, w in ipairs(view(s.id).windows or {}) do
          local here = false
          for _, layer in ipairs(w.layers or {}) do
            for _, b in ipairs(layer.blocks or {}) do
              if b.block_id == ctx.block_id then here = true end
            end
          end
          if not here then
            table.insert(items, {
              id = s.id .. " " .. w.window_id,
              title = s.title .. ":" .. i .. " " .. w.label,
              icon = "terminal",
            })
          end
        end
      end
      to = pick("Move pane to tab", items)
      if not to then return end
    end

    local sid, window_id = to:match("^(%S+) (%S+)$")
    if not sid then error("bad target: " .. to, 0) end
    local target
    for _, w in ipairs(view(sid).windows or {}) do
      if w.window_id == window_id then target = w end
    end
    if not (target and target.focused_block_id) then error("tab not found", 0) end

    if sid ~= ctx.session_id then
      -- Blocks change sessions only inside a tab: break the pane out, send
      -- that tab over, then move the pane into the target tab, which closes
      -- the temporary tab.
      local tmp_window = break_block(ctx.session_id, ctx.block_id)
      call("session.transfer_window", {
        session_id = ctx.session_id, window_id = tmp_window, to_session_id = sid,
      })
    end
    call("session.move_block", {
      session_id = sid, block_id = ctx.block_id, anchor_block_id = target.focused_block_id,
    })
  end,
}

---------------------------------------------------------------------------
-- Last session (tmux switch-client -l), across hosts. Rex has no event for
-- the app showing another session, so the session-switching leader keys go
-- through `tracked`, which notes the session they leave. last_session then
-- jumps to the session before the current one, and back on the next press.
--
-- Config actions run on this machine even for a remote session, and the app
-- looks up a queued session.select only on this machine's server. A session
-- on another host is shown by asking the app, through that host's server,
-- with client.perform while the action runs (afterwards, the app may pick
-- another window).
---------------------------------------------------------------------------

local LAST_SESSION_FILE = (os.getenv("XDG_STATE_HOME")
  or ((os.getenv("HOME") or "") .. "/.local/state")) .. "/rex/last-session.json"

-- client_id -> { current = place, previous = place }, where a place is
-- { session_id = ID, host = label } and host is absent for this machine.
local function load_places()
  local f = io.open(LAST_SESSION_FILE)
  if not f then return {} end
  local ok, data = pcall(rex.json.decode, f:read("*a"))
  f:close()
  return ok and type(data) == "table" and data or {}
end

local function save_places(all)
  local f = io.open(LAST_SESSION_FILE, "w")
  if not f then
    rex.exec({ "mkdir", "-p", (LAST_SESSION_FILE:match("^(.*)/")) })
    f = io.open(LAST_SESSION_FILE, "w")
  end
  if not f then rex.log("warn", "last_session: cannot write " .. LAST_SESSION_FILE); return end
  f:write(rex.json.encode(all))
  f:close()
end

local function same_place(a, b)
  return a ~= nil and b ~= nil and a.session_id == b.session_id and (a.host or "") == (b.host or "")
end

-- Note the session ctx is in. Returns the client's places and all of them.
function remember_session(ctx)
  local all = load_places()
  if not (ctx.client_id and ctx.session_id) then return nil, all end
  local mine = all[ctx.client_id] or {}
  local here = { session_id = ctx.session_id, host = ctx.server }
  if not same_place(mine.current, here) then
    mine.previous, mine.current = mine.current, here
    all[ctx.client_id] = mine
    save_places(all)
  end
  return mine, all
end

-- Run a client action, after noting the session it may leave.
rex.action{
  name = "tracked",
  title = "Run Action, Remembering This Session",
  category = "Dotfiles",
  args = { action = "string", args = "object?" },
  run = function(ctx, args)
    remember_session(ctx)
    rex.client.queue(args.action, args.args)
  end,
}

local function session_label(sessions, id)
  for _, s in ipairs(sessions or {}) do
    if s.session_id == id then return s.label or id end
  end
end

-- This app's client ID on another server: its app client with the same label.
local function app_client_on(srv, host, ctx)
  -- rex.call: Rex 1.0.1's rex.client has no inspect in the config file.
  local me = rex.call("client.inspect", { client_id = ctx.client_id })
  local label = me and me.client and me.client.info and me.client.info.label
  local res, err = srv.call("client.list", {})
  if not res then error(host .. ": " .. tostring(err), 0) end
  local found
  for _, c in ipairs(res.clients or {}) do
    local info = c.info or {}
    if info.kind == "app" and info.label == label and c.connection_state ~= "lost" then
      if found then
        error("more than one Rex app on " .. host .. " is labelled " .. tostring(label), 0)
      end
      found = c.client_id
    end
  end
  if not found then error("this Rex app is not connected to " .. host, 0) end
  return found
end

rex.action{
  name = "last_session",
  title = "Go to Last Session",
  category = "Dotfiles",
  run = function(ctx)
    local mine, all = remember_session(ctx)
    local target = mine and mine.previous
    if not target then error("no previous session yet", 0) end
    local where = target.host or "this machine"

    local function forget()
      mine.previous = nil
      save_places(all)
    end

    if target.host then
      local ok, srv = pcall(rex.server, target.host)
      if not ok then error("not connected to " .. target.host, 0) end
      local list, err = srv.call("session.list", {})
      if not list then error(target.host .. ": " .. tostring(err), 0) end
      if not session_label(list.sessions, target.session_id) then
        forget()
        error("the last session on " .. where .. " is gone", 0)
      end
      local res, perr = srv.call("client.perform", {
        client_id = app_client_on(srv, target.host, ctx),
        action = "session.select",
        args = { session_id = target.session_id },
      })
      if not res then error(target.host .. ": " .. tostring(perr), 0) end
    else
      -- rex.call reaches this machine's server only when the current
      -- session is here too. Otherwise the app reports a missing session.
      if not ctx.server then
        local list = rex.call("session.list", {})
        if list and not session_label(list.sessions, target.session_id) then
          forget()
          error("the last session on " .. where .. " is gone", 0)
        end
      end
      rex.client.queue("session.select", { session_id = target.session_id })
    end

    mine.previous, mine.current = mine.current, target
    save_places(all)
  end,
}
