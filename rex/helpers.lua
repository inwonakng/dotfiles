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
-- Popups: one floating, labelled terminal per session, toggled from any tab.
-- Replaces toggle-popup-{scratch,mc,chat}.sh. Unlike the tmux version, each
-- Rex session has its own instance.
---------------------------------------------------------------------------

local POPUP_BOUNDS = { 0.1, 0.075, 0.8, 0.85 } -- tmux popup was 80% x 85%

local function toggle_popup(ctx, name, command)
  local sid = ctx.session_id
  local label = "popup-" .. name
  local v = view(sid)
  local cur = current_window(v, ctx)
  local w, layer, b = locate(v, function(blk) return blk.label == label end)

  if not b then
    local opts = { cwd = block_cwd(ctx) }
    if command then opts.command = command end
    call("session.new_layer", {
      session_id = sid,
      window_id = cur and cur.window_id,
      bounds = POPUP_BOUNDS,
      focus = true,
      layout = shell_block(opts, label),
    })
    return
  end

  local id = b.block_id
  if cur and w.window_id ~= cur.window_id then
    -- Bring it to this tab: dock it beside the focused pane, then float it.
    call("session.move_block", { session_id = sid, block_id = id, anchor_block_id = ctx.block_id })
    call("session.float_block", { session_id = sid, block_id = id, bounds = POPUP_BOUNDS })
    call("session.focus_block", { session_id = sid, block_id = id })
  elseif layer.kind ~= "floating" then
    call("session.focus_block", { session_id = sid, block_id = id })
  elseif layer.state ~= "minimized" and w.focused_block_id == id then
    call("session.set_layer_state", { session_id = sid, layer_id = layer.layer_id, state = "minimized" })
  else
    call("session.set_layer_state", {
      session_id = sid, layer_id = layer.layer_id, state = "normal", focus = true,
    })
  end
end

for _, p in ipairs{
  { "scratch", "Scratch Shell", nil },
  { "mc", "Midnight Commander", { "mc" } },
  { "chat", "IRC (irssi)", { "irssi" } },
} do
  local name, title, command = p[1], p[2], p[3]
  rex.action{
    name = "popup_" .. name,
    title = "Toggle Popup: " .. title,
    category = "Dotfiles",
    run = function(ctx) toggle_popup(ctx, name, command) end,
  }
end

---------------------------------------------------------------------------
-- Scrollback in $EDITOR (replaces edit-in-vim.sh). Opens a new tab.
---------------------------------------------------------------------------

rex.action{
  name = "edit_scrollback",
  title = "Edit Scrollback in $EDITOR",
  category = "Dotfiles",
  run = function(ctx)
    local sid, bid = ctx.session_id, ctx.block_id
    if not bid then error("no focused pane", 0) end
    local max = 983040
    local r = block_method(sid, bid, "format", {
      format = "text", unwrap = true, trim = true, max_bytes = max,
    })
    local parts = { r.content or "" }
    local offset = #parts[1]
    local id = r.id
    while id do
      local more = block_method(sid, bid, "blob_read", { id = id, offset = offset, max_bytes = max })
      local data = more.data or ""
      table.insert(parts, data)
      offset = offset + #data
      if more.eof or data == "" then break end
    end

    local base = os.tmpname()
    local path = base .. ".sh" -- .sh: same highlighting as the tmux helper
    local f = assert(io.open(path, "w"))
    f:write(table.concat(parts))
    f:close()

    -- EDITOR comes from interactive shell config, so read it with bash -i.
    local script = '"${EDITOR:-nvim}" "+normal G$" "$1"; rm -f "$1" "$2"'
    call("session.new_window", {
      session_id = sid,
      window_label = "scrollback",
      layout = shell_block({
        command = { "bash", "-ic", script, "bash", path, base },
        cwd = block_cwd(ctx),
      }),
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
