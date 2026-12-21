-- Rex configuration (read by the Rex server).
-- Symlinked to ~/.config/rex by scripts/setup/{local,remote}.sh.
-- Apply changes with `rex config reload`; validate with `rex config check`.
--
-- Visual settings (font, theme, cursor, ...) are app settings that Rex does
-- not read from this file yet. They are applied by `bash apply-settings.sh`.
--
-- Docs: https://www.superlogical.com/rex/docs/customize/config

require("helpers") -- custom actions ported from ../tmux/scripts

-- Name panes "<tab>/<program>" so Go to Anything shows each pane's tab.
-- Starts a watcher that keeps the names current; see auto-label.sh.
do
  local dir = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/")
  rex.exec.start({ "bash", dir .. "/auto-label.sh" }, { detach = true })
end

---------------------------------------------------------------------------
-- Ctrl-Space enters the one-shot leader mode.
-- Exclusive: keys the mode doesn't bind do nothing instead of reaching the
-- shell. Escape cancels.
---------------------------------------------------------------------------

rex.mode("leader", { exclusive = true })
rex.bind("ctrl+space", "client.mode.enter", { name = "leader", once = true })

local function leader(key, action, args)
  rex.bind("leader/" .. key, action, args)
end

-- Repeat the prefix to reach nested tmux.
leader("ctrl+space", "pane.send_key", { key = "ctrl+space" })
leader("shift+;", "client.palette.toggle") -- like tmux's ':' prompt

-- Panes
leader("b", "pane.go_to") -- open the block picker
leader("[Backslash]", "pane.split", { direction = "right" })
leader("-", "pane.split", { direction = "down" })
for key, dir in pairs{ h = "left", j = "down", k = "up", l = "right" } do
  leader(key, "pane.focus", { direction = dir })
end
-- shift+hjkl moves the pane to that edge of the tab, like <C-w>H/J/K/L in
-- nvim. (Rex's own pane.move only swaps with the neighbor.)
for key, dir in pairs{ h = "left", j = "down", k = "up", l = "right" } do
  leader("shift+" .. key, "move_pane_to_edge", { direction = dir })
end
leader("shift+[", "swap_pane", { direction = "previous" })
leader("shift+]", "swap_pane", { direction = "next" })
leader("z", "pane.zoom")
leader("x", "pane.close")
leader("shift+e", "pane.balance")

-- Floating panes
leader("f", "pane.float")
leader("ctrl+m", "pane.minimize_floating")
leader("shift+m", "pane.minimize_all_floating")

-- Tabs (tmux windows)
leader("n", "client.tab.new")
leader("]", "client.tab.next")
leader("[", "client.tab.previous")
for index = 1, 9 do
  leader(tostring(index), "client.tab.goto", { index = index })
end
leader(".", "client.tab.move.forward")
leader(",", "client.tab.move.backward")
leader("shift+r", "rename_tab")
-- Keep Rex focused while Hammerspoon 2 handles picker input.
rex.action{
  name = "pick_target",
  title = "Go to Session, Tab or Pane",
  category = "Dotfiles",
  run = function(ctx)
    local url = "hammerspoon2://rex-picker?block=" .. (ctx.block_id or "")
    local result = rex.exec({ "/usr/bin/open", "-g", url })
    if not result or not result.ok then rex.client.queue("pane.go_to") end
  end,
}
leader("w", "pick_target")
leader("t", "client.sidebar.toggle") -- show/hide the vertical tab sidebar
leader("/", "client.sidebar.filter.focus") -- focus the sidebar's tab filter
-- cmd+[ / cmd+]: focus history across tabs and sessions (replaces Rex's
-- default pane.focus_previous/next, which cycle panes in layout order).
rex.bind("cmd+[", "client.navigate.back")
rex.bind("cmd+]", "client.navigate.forward")

-- Sessions
leader("shift+n", "session.new")
leader("ctrl+n", "session.next")
leader("ctrl+p", "session.previous")
rex.bind("ctrl+cmd+[", "session.previous")
rex.bind("ctrl+cmd+]", "session.next")
leader("shift+,", "move_session", { direction = "previous" })
leader("shift+.", "move_session", { direction = "next" })
leader("shift+s", "session.rename")
leader("s", "session.switch")

-- Copy, paste, scrollback
leader("v", "pane.copy_mode.enter")
leader("shift+p", "pane.paste")
leader("shift+v", "edit_scrollback")

-- Resize panes or move floats with hjkl/arrows until Escape, q or C-c.
for _, mode in ipairs{ "resize", "move" } do
  rex.mode(mode, { exclusive = true })
  for k, dir in pairs{ h = "left", j = "down", k = "up", l = "right" } do
    local args = { mode = mode, direction = dir }
    rex.bind(mode .. "/" .. k, "adjust_pane", args)
    rex.bind(mode .. "/" .. dir, "adjust_pane", args)
  end
  rex.bind(mode .. "/ctrl+c", "client.mode.exit")
  rex.bind(mode .. "/q", "client.mode.exit")
end

leader("r", "client.mode.enter", { name = "resize" })
leader("m", "enter_float_move")
rex.bind("move/c", "center_float", { axis = "both" })
rex.bind("move/x", "center_float", { axis = "x" })
rex.bind("move/y", "center_float", { axis = "y" })

-- Transfer mode (leader T): b break pane, w move tab, p move pane.
rex.mode("transfer", { exclusive = true })
leader("shift+t", "client.mode.enter", { name = "transfer", once = true })
rex.bind("transfer/b", "break_pane_to_session")
rex.bind("transfer/w", "move_tab_to_session")
rex.bind("transfer/p", "move_pane_to_tab")

---------------------------------------------------------------------------
-- Resume plain nvim or rerun it through pixi/uv so the LSP keeps
-- the project's environment after a server restart.
-- Mirrors @resurrect-processes in ../tmux/tmux.conf.shared.
-- Debug from the pane: rex block call -b "$REX_BLOCK" program_resume_records
---------------------------------------------------------------------------

rex.set("resume.trust.nvim", {
  command = { "nvim" },
  detect = true,
})

for _, runner in ipairs({ "pixi", "uv" }) do
  rex.set("resume.trust." .. runner .. "-nvim", {
    command = { runner, "run", "nvim" },
    detect = true,
  })
end

-- >>> pi-console >>>
-- Loads this machine's Pi Console, if installed. `pi-console rex setup` writes the file.
do
	local entry = (os.getenv("HOME") or "") .. "/.local/state/pi-console/rex.lua"
	local file = io.open(entry)
	if file then file:close(); dofile(entry) end
end
-- <<< pi-console <<<
