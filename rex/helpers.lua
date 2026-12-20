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

rex.action{
  name = "rename_tab",
  title = "Rename Tab (Suggest Folder Name)",
  category = "Dotfiles",
  run = function(ctx)
    local cwd = block_cwd(ctx)
    local folder = cwd and cwd:match("([^/]+)/*$")
    if not folder then
      rex.client.queue("client.tab.rename")
      return
    end
    local cur = current_window(view(ctx.session_id), ctx)
    if not cur then error("no current tab", 0) end
    local name = rex.ui.input{ title = "Rename tab", placeholder = folder, confirm = "Rename" }
    if name == nil then return end
    call("session.set_window_label", {
      session_id = ctx.session_id, window_id = cur.window_id,
      label = name == "" and folder or name,
    })
  end,
}

local function shell_block(opts, label)
  return { block = { flavor = SHELL, options = opts or {}, label = label } }
end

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
      }, "popup/scrollback"),
    })
  end,
}

---------------------------------------------------------------------------
-- Floating bounds are [x, y, width, height] as fractions of the tab.
-- Resize from the bottom right, shifting only when growth hits an edge.
---------------------------------------------------------------------------

local function focused_layer(ctx)
  local v = view(ctx.session_id)
  local window = not ctx.block_id and current_window(v, ctx)
  local _, layer = locate(v, by_id(ctx.block_id or (window and window.focused_block_id)))
  return layer
end

local function apply_bounds(ctx, layer)
  call("session.resize_layer", {
    session_id = ctx.session_id, layer_id = layer.layer_id, bounds = layer.bounds,
  })
end

rex.action{
  name = "enter_float_move",
  title = "Enter Move Mode for Floating Pane",
  category = "Dotfiles",
  run = function(ctx)
    local layer = focused_layer(ctx)
    if layer and layer.kind == "floating" then
      rex.client.queue("client.mode.enter", { name = "move" })
    end
  end,
}

rex.action{
  name = "center_float",
  title = "Center Floating Pane",
  category = "Dotfiles",
  args = { axis = "string" },
  run = function(ctx, args)
    local layer = focused_layer(ctx)
    if not layer or layer.kind ~= "floating" then return end
    local axis, bounds = args.axis, layer.bounds
    if axis ~= "x" and axis ~= "y" and axis ~= "both" then error("axis must be x, y or both", 0) end
    if axis ~= "y" then bounds[1] = (1 - bounds[3]) / 2 end
    if axis ~= "x" then bounds[2] = (1 - bounds[4]) / 2 end
    apply_bounds(ctx, layer)
  end,
}

local STEP = { left = -0.05, right = 0.05, up = -0.05, down = 0.05 }

rex.action{
  name = "adjust_pane",
  title = "Resize Pane or Move Float",
  category = "Dotfiles",
  args = { mode = "string", direction = "string" },
  run = function(ctx, args)
    local dir, mode = args.direction, args.mode
    local step = STEP[dir]
    if not step then error("direction must be left, right, up or down", 0) end
    if mode ~= "move" and mode ~= "resize" then error("mode must be move or resize", 0) end
    local layer = focused_layer(ctx)
    if not layer then return end
    if layer.kind == "tiled" then
      if mode == "resize" then rex.client.queue("pane.resize", { direction = dir }) end
      return
    end

    local bounds = layer.bounds
    local pos = (dir == "left" or dir == "right") and 1 or 2
    local size = pos + 2
    if mode == "move" then
      bounds[pos] = bounds[pos] + step
    else
      bounds[size] = math.max(0.1, math.min(1, bounds[size] + step))
    end
    bounds[pos] = math.max(0, math.min(1 - bounds[size], bounds[pos]))
    apply_bounds(ctx, layer)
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
-- Move the pane to an edge of its tab, spanning it (vim's <C-w>H/J/K/L).
-- It joins the panes lined up along that axis as an equal member: with k of
-- them, it gets 1/(k+1) of the tab and the rest shrink in proportion.
-- session.move_block only places a block beside another block, never beside
-- a split. So the pane stays put and the rest of the layout is rebuilt next
-- to it, one block at a time, keeping each split's direction and ratio.
---------------------------------------------------------------------------

local EDGES = {
  left = { "horizontal", "before" }, right = { "horizontal", "after" },
  up = { "vertical", "before" }, down = { "vertical", "after" },
}

local function first_block(node)
  while node.split do node = node.split.before end
  return node.block_id
end

-- The layout with one block removed, collapsing the split that held it.
local function without(node, id)
  if node.block_id then return node.block_id ~= id and node or nil end
  local s = node.split
  local before, after = without(s.before, id), without(s.after, id)
  if not before or not after then return before or after end
  return { split = { direction = s.direction, ratio = s.ratio, before = before, after = after } }
end

-- How many panes or groups node lines up along direction.
local function count_along(node, direction)
  local s = node.split
  if not s or s.direction ~= direction then return 1 end
  return count_along(s.before, direction) + count_along(s.after, direction)
end

-- Arrange node's blocks in the space that its first block already holds.
local function rebuild(sid, node)
  if not node.split then return end
  local s = node.split
  call("session.move_block", {
    session_id = sid, block_id = first_block(s.after), anchor_block_id = first_block(s.before),
    direction = s.direction, side = "after", ratio = s.ratio,
  })
  rebuild(sid, s.before)
  rebuild(sid, s.after)
end

rex.action{
  name = "move_pane_to_edge",
  title = "Move Pane to Edge",
  category = "Dotfiles",
  args = { direction = "string" }, -- "left", "right", "up" or "down"
  run = function(ctx, args)
    local edge = EDGES[args.direction]
    if not edge then error("direction must be left, right, up or down", 0) end
    if not ctx.block_id then error("no focused pane", 0) end
    local _, layer = locate(view(ctx.session_id), by_id(ctx.block_id))
    if not layer or layer.kind ~= "tiled" or not layer.layout then return end
    local root = layer.layout.split
    if not root then return end -- the only pane
    local dir, side = edge[1], edge[2]
    if root.direction == dir and root[side].block_id == ctx.block_id then return end

    local rest = without(layer.layout, ctx.block_id)
    local k = count_along(rest, dir)
    call("session.move_block", {
      session_id = ctx.session_id, block_id = first_block(rest), anchor_block_id = ctx.block_id,
      direction = dir, side = side == "after" and "before" or "after",
      -- ratio is the before part's share: the rest's when the pane goes after.
      ratio = side == "after" and k / (k + 1) or 1 / (k + 1),
    })
    rebuild(ctx.session_id, rest)
  end,
}

---------------------------------------------------------------------------
-- Move the current session up/down the sidebar's session order. Rex has
-- client.tab.move.* for tabs but no action for sessions; session.move
-- places a session just before another, or at the end without one.
---------------------------------------------------------------------------

rex.action{
  name = "move_session",
  title = "Move Session Up/Down",
  category = "Dotfiles",
  args = { direction = "string" }, -- "previous" or "next"
  run = function(ctx, args)
    if args.direction ~= "previous" and args.direction ~= "next" then
      error("direction must be previous or next", 0)
    end
    local sessions = call("session.list", {}).sessions or {}
    for i, s in ipairs(sessions) do
      if s.session_id == ctx.session_id then
        local before
        if args.direction == "previous" then
          if i == 1 then return end
          before = sessions[i - 1].session_id
        else
          if i == #sessions then return end
          local after_next = sessions[i + 2] -- nil: move to the end
          before = after_next and after_next.session_id
        end
        call("session.move", { session_id = s.session_id, before_session_id = before })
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
