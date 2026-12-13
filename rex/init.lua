-- Rex configuration (read by the Rex server).
-- Symlinked to ~/.config/rex by scripts/setup/{local,remote}.sh.
-- Apply changes with `rex config reload`; validate with `rex config check`.
--
-- Visual settings (font, theme, cursor, ...) are app settings that Rex does
-- not read from this file yet. They are applied by `bash apply-settings.sh`.
--
-- Docs: https://www.superlogical.com/rex/docs/customize/config

require("helpers") -- custom actions ported from ../tmux/scripts

-- Open the Mac overlay without taking keyboard focus away from Rex.
rex.action{
  name = "pick_target",
  title = "Go to Session, Tab or Pane",
  category = "Dotfiles",
  run = function(ctx)
    local url = "hammerspoon://rex-picker?block=" .. (ctx.block_id or "")
    local result = rex.exec({ "/usr/bin/open", "-g", url })
    if not result or not result.ok then rex.client.queue("pane.go_to") end
  end,
}

---------------------------------------------------------------------------
-- Leader key, mirroring the tmux prefix (C-w) in ../tmux/tmux.conf.shared.
-- C-w enters the one-shot "leader" mode; the next key runs one action.
-- Exclusive: keys the mode doesn't bind do nothing instead of reaching the
-- shell. Escape cancels.
---------------------------------------------------------------------------

rex.mode("leader", { exclusive = true })
rex.bind("ctrl+w", "client.mode.enter", { name = "leader", once = true })

local function leader(key, action, args)
  rex.bind("leader/" .. key, action, args)
end

-- C-w C-w sends C-w to the terminal (tmux send-prefix).
leader("ctrl+w", "pane.send_key", { key = "ctrl+w" })
leader("shift+;", "client.palette.toggle") -- like tmux's ':' prompt

-- Panes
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
leader("d", "pane.minimize_floating")
leader("shift+e", "pane.balance")

-- Tabs (tmux windows)
leader("n", "client.tab.new")
leader("]", "client.tab.next")
leader("[", "client.tab.previous")
for index = 1, 9 do
  leader(tostring(index), "client.tab.goto", { index = index })
end
leader(".", "client.tab.move.forward")
leader(",", "client.tab.move.backward")
leader("shift+r", "client.tab.rename")
leader("w", "pick_target")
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
leader("shift+s", "session.rename")
leader("s", "session.switch")

-- Copy, paste, scrollback
leader("v", "pane.copy_mode.enter")
leader("shift+p", "pane.paste")
leader("shift+v", "edit_scrollback")

-- The Mac owns the floating windows, even when the current pane is remote.
for key, target in pairs{ a = "agents", q = "scratch", c = "chat" } do
  local name = "summon_" .. target
  local url = "hammerspoon://rex-summon?target=" .. target
  rex.action{
    name = name, title = "Summon Rex Window: " .. target, category = "Dotfiles",
    run = function()
      local result = rex.exec({ "/usr/bin/open", "-g", url })
      if not result or not result.ok then error("Could not reach Hammerspoon", 0) end
    end,
  }
  leader(key, name)
end

-- Resize mode (leader r): hjkl/arrows resize until Escape, q or C-c.
rex.mode("resize", { exclusive = true })
leader("r", "client.mode.enter", { name = "resize" })
for _, k in ipairs{
  { "h", "left" }, { "j", "down" }, { "k", "up" }, { "l", "right" },
  { "left", "left" }, { "down", "down" }, { "up", "up" }, { "right", "right" },
} do
  rex.bind("resize/" .. k[1], "pane.resize", { direction = k[2] })
end
rex.bind("resize/ctrl+c", "client.mode.exit")
rex.bind("resize/q", "client.mode.exit")

-- Transfer mode (leader t): b break pane, w move tab, p move pane.
rex.mode("transfer", { exclusive = true })
leader("t", "client.mode.enter", { name = "transfer", once = true })
rex.bind("transfer/b", "break_pane_to_session")
rex.bind("transfer/w", "move_tab_to_session")
rex.bind("transfer/p", "move_pane_to_tab")

---------------------------------------------------------------------------
-- Resume rules: after a server restart, rerun nvim launched through
-- pixi/uv (project mode) so the LSP keeps the project's environment.
-- Mirrors @resurrect-processes in ../tmux/tmux.conf.shared.
-- Debug from the pane: rex block call -b "$REX_BLOCK" program_resume_records
---------------------------------------------------------------------------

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
