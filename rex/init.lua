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

-- A leader key that may change sessions: note the session first, for
-- leader B (last_session in helpers.lua).
local function leader_tracked(key, action, args)
  leader(key, "tracked", { action = action, args = args })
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
leader("shift+[", "swap_pane", { direction = "previous" })
leader("shift+]", "swap_pane", { direction = "next" })
leader("z", "pane.zoom")
leader("x", "pane.close")
leader("d", "popup_hide") -- hide the focused popup; leader q/e brings it back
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
leader_tracked("w", "pane.go_to") -- tab/pane picker
leader_tracked("b", "client.navigate.back") -- previous pane, across tabs and sessions
leader_tracked("f", "client.navigate.forward")

-- Sessions
leader_tracked("shift+n", "session.new")
leader_tracked("ctrl+n", "session.next")
leader_tracked("ctrl+p", "session.previous")
leader("shift+s", "session.rename")
leader_tracked("s", "session.switch")
leader("shift+b", "last_session") -- previous session, across hosts (tmux switch-client -l)

-- Copy, paste, scrollback
leader("v", "pane.copy_mode.enter")
leader("shift+p", "pane.paste")
leader("shift+v", "edit_scrollback")

-- Popups and chat
leader("q", "popup_scratch")
leader("e", "popup_mc")
leader("c", "chat_session") -- jump to the chat session, or back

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
