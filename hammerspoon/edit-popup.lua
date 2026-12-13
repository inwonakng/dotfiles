-- Conservative external editing: only AX text inputs with a readable value and
-- restorable selection qualify. Never fall back to copying/pasting an unknown UI.
require("hs.axuielement")
require("hs.eventtap")
require("hs.task")
require("hs.timer")
require("hs.window")
require("hs.pasteboard")
require("hs.json")
require("hs.plist")
local M = {}
local log = hs.logger.new("edit-popup", "info")
local rexID = "com.superlogical.rex"
local rexPath = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
local moduleDirectory = assert(debug.getinfo(1, "S").source:match("^@(.+)/[^/]+$"))
local active, tap
local fail, restoreClipboard
local tasks, timers = {}, {}

local function later(delay, fn)
    local timer
    timer = hs.timer.doAfter(delay, function()
        timers[timer] = nil
        local ok, err = pcall(fn)
        if not ok then
            if active then fail(active, tostring(err)) else log.e(tostring(err)) end
        end
    end)
    timers[timer] = true
    return timer
end

local function run(path, args, callback)
    local task
    -- Drain output as it arrives: without a streaming callback, hs.task only
    -- reads at exit, so a child that fills the pipe (e.g. a large `defaults
    -- export`) blocks forever.
    local out, err = {}, {}
    task = hs.task.new(path, function(code, stdout, stderr)
        tasks[task] = nil
        table.insert(out, stdout or ""); table.insert(err, stderr or "")
        callback(code, table.concat(out), table.concat(err))
    end, function(_, stdout, stderr)
        table.insert(out, stdout or ""); table.insert(err, stderr or "")
        return true
    end, args)
    if not task then callback(-1, "", "Cannot create task: " .. path); return end
    tasks[task] = true
    if not task:start() then
        tasks[task] = nil
        callback(-1, "", "Cannot start task: " .. path)
    end
end

local function readFile(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local value = file:read("*a")
    file:close()
    return value
end

local function removeFiles(session)
    for _, name in ipairs({ "buffer.txt", "ready", "apply", "result", "result.tmp" }) do
        os.remove(session.directory .. "/" .. name)
    end
    hs.fs.rmdir(session.directory)
end

local function notify(message)
    log.w(message)
    hs.notify.new({ title = "Neovim edit popup", informativeText = message }):send()
end

fail = function(session, message)
    if active ~= session then return end
    if session.guard then session.guard:stop() end
    restoreClipboard(session)
    active = nil
    notify(message .. (session.directory and ("\nText retained at " .. session.directory .. "/buffer.txt") or ""))
end

-- Accessibility ranges count UTF-16 code units, not Lua bytes or codepoints.
local function textRange(value, range)
    local units, first, last = 0, nil, nil
    for byte, code in utf8.codes(value) do
        if units == range.location then first = byte end
        if units == range.location + range.length then last = byte end
        units = units + (code > 0xffff and 2 or 1)
    end
    if units == range.location then first = #value + 1 end
    if units == range.location + range.length then last = #value + 1 end
    if not first or not last then return nil end
    return value:sub(first, last - 1), value:sub(1, first - 1), value:sub(last), units
end

local function focusedElement()
    return hs.axuielement.systemWideElement():attributeValue("AXFocusedUIElement")
end

local function editableInput(element)
    local role = element:attributeValue("AXRole")
    return (role == "AXTextField" or role == "AXTextArea" or role == "AXComboBox")
        and element:attributeValue("AXSubrole") ~= "AXSecureTextField"
        and element:attributeValue("AXProtectedContent") ~= true
        and element:attributeValue("AXEnabled") ~= false
        and element:attributeValue("AXEditable") ~= false
        and element:isAttributeSettable("AXSelectedTextRange")
        and (element:isAttributeSettable("AXValue")
            or element:isAttributeSettable("AXSelectedText")
            or element:attributeValue("AXEditable") == true)
end

local function capture()
    if hs.eventtap.isSecureInputEnabled() then return nil end
    local window, element = hs.window.focusedWindow(), focusedElement()
    if not window or not element or not editableInput(element) then return nil end
    local value = element:attributeValue("AXValue")
    local range = element:attributeValue("AXSelectedTextRange")
    if type(value) ~= "string" or type(range) ~= "table"
        or type(range.location) ~= "number" or type(range.length) ~= "number"
        or range.location < 0 or range.length < 0 then return nil end
    local selected, before, after, length = textRange(value, range)
    if not selected then return nil end
    local app = window:application()
    local emptyWebEditor = false
    -- Safari exposes an empty ProseMirror paragraph as a newline that cannot be
    -- selected. Keep it as an AX-only suffix, not text to edit or paste.
    if value == "\n" and range.location == 0 and range.length == 0
        and element:attributeValue("AXRole") == "AXTextArea"
        and app:bundleID() == "com.apple.Safari" then
        for _, class in ipairs(element:attributeValue("AXDOMClassList") or {}) do
            if class == "ProseMirror" then emptyWebEditor = true; break end
        end
    end
    if emptyWebEditor then
        selected, before, after = "", "", value
    elseif range.length == 0 then
        selected, before, after = value, "", ""
        range = { location = 0, length = length }
    end
    return { element = element, window = window, app = app,
        original = value, range = range, initial = selected, before = before, after = after }
end

local function validTarget(session)
    return not hs.eventtap.isSecureInputEnabled()
        and session.element:isValid() and session.window:id() ~= nil
        and session.element:pid() == session.app:pid()
        and editableInput(session.element)
        and session.element:attributeValue("AXValue") == session.original
end

local function targetFocused(session)
    local window = hs.window.focusedWindow()
    return window and window:id() == session.window:id()
        and hs.application.frontmostApplication() == session.app
        and focusedElement() == session.element
end

restoreClipboard = function(session)
    if session.clipboardCount and hs.pasteboard.changeCount() == session.clipboardCount then
        hs.pasteboard.writeAllData(session.clipboard)
    end
    session.clipboardCount = nil
end

local function paste(session, edited)
    if not validTarget(session) or not targetFocused(session) then
        fail(session, "The original input changed or could not be focused. Nothing pasted."); return
    end
    -- An empty input has nothing to select. Some web editors cannot restore an
    -- empty AX selection, even though the same focused element accepts a paste.
    if session.range.length > 0 then
        session.element:setAttributeValue("AXSelectedTextRange", session.range)
        local range = session.element:attributeValue("AXSelectedTextRange")
        if not range or range.location ~= session.range.location or range.length ~= session.range.length
            or not targetFocused(session) or not validTarget(session) then
            fail(session, "Could not restore the original selection. Nothing pasted."); return
        end
    end
    local expected = session.before .. edited .. session.after
    if expected == session.original then
        active = nil
        removeFiles(session)
        return -- A no-op edit must not race clipboard restoration with a paste.
    end
    if edited == "" then
        if session.range.length > 0 then hs.eventtap.keyStroke({}, "delete", 0, session.app) end
    else
        -- Preserve the clipboard as it is NOW, not as it was when editing began.
        session.clipboard = hs.pasteboard.readAllData()
        if not hs.pasteboard.setContents(edited) then
            fail(session, "Could not set the clipboard. Nothing pasted."); return
        end
        session.clipboardCount = hs.pasteboard.changeCount()
        hs.eventtap.keyStroke({ "cmd" }, "v", 0, session.app)
    end
    local deadline = hs.timer.secondsSinceEpoch() + 1
    local function confirm()
        if active ~= session then return end
        if session.element:isValid() and session.element:attributeValue("AXValue") == expected then
            restoreClipboard(session)
            active = nil
            removeFiles(session)
        elseif hs.timer.secondsSinceEpoch() >= deadline then
            restoreClipboard(session)
            fail(session, "Paste could not be confirmed; it will not be retried.")
        else
            later(0.05, confirm)
        end
    end
    later(0.05, confirm)
end

local function returnToInput(session, edited)
    if not validTarget(session) then
        fail(session, "The original input changed or disappeared. Nothing pasted."); return
    end
    session.window:focus()
    session.element:setAttributeValue("AXFocused", true)
    local deadline = hs.timer.secondsSinceEpoch() + 1
    local interrupted = false
    local types = hs.eventtap.event.types
    session.guard = hs.eventtap.new({ types.keyDown, types.leftMouseDown, types.rightMouseDown,
        types.otherMouseDown }, function() interrupted = true; return false end):start()
    local function check()
        if active ~= session then session.guard:stop(); return end
        if interrupted or not session.guard:isEnabled() then
            session.guard:stop()
            fail(session, "Focus restoration was interrupted. Nothing pasted.")
        elseif targetFocused(session) then
            session.guard:stop()
            paste(session, edited)
        elseif hs.timer.secondsSinceEpoch() >= deadline then
            session.guard:stop()
            fail(session, "Could not focus the original input. Nothing pasted.")
        else
            later(0.05, check)
        end
    end
    later(0.05, check)
end

local function cancel(session, returnFocus)
    active = nil
    removeFiles(session)
    -- Return only if the editor was still on screen when it closed; do not
    -- steal focus if the user already hid it and moved elsewhere.
    if returnFocus and session.element:isValid() then
        session.window:focus()
        session.element:setAttributeValue("AXFocused", true)
    end
end

-- The editor runs in Rex's quick terminal: a panel over the current app with
-- no tab bar. Rex > Settings > Quick Terminal Window > Toolbar: Hidden (see
-- rex/apply-settings.sh) also removes its traffic lights and pane header.
local function rex(args, callback)
    run(rexPath, args, function(code, stdout, stderr)
        if code ~= 0 then
            callback(nil, "rex " .. args[1] .. " failed: " .. (stderr ~= "" and stderr or stdout)); return
        end
        if not stdout:find("%S") then callback({}); return end
        local ok, value = pcall(hs.json.decode, stdout)
        if not ok or type(value) ~= "table" then callback(nil, "Invalid Rex response"); return end
        callback(value)
    end)
end

local function api(session, method, args, callback)
    rex({ "api", "call", "-s", session.rex, method, hs.json.encode(args) }, callback)
end

local function quickTerminal()
    local app = hs.application.get(rexID)
    for _, window in ipairs(app and app:allWindows() or {}) do
        if window:subrole() == "AXSystemDialog" then return window end
    end
end

-- client.quick_terminal.toggle is the only control, so toggle only when the
-- panel is not already in the wanted state, then wait for it to get there.
local function showQuickTerminal(session, visible, callback)
    if (quickTerminal() ~= nil) == visible then callback(); return end
    rex({ "-C", session.client, "do", "client.quick_terminal.toggle" }, function(_, err)
        if active ~= session then return end
        if err then fail(session, err); return end
        local deadline = hs.timer.secondsSinceEpoch() + 2
        local function check()
            if active ~= session then return end
            if (quickTerminal() ~= nil) == visible then callback()
            elseif hs.timer.secondsSinceEpoch() >= deadline then
                fail(session, "Rex's quick terminal did not " .. (visible and "open." or "close."))
            else later(0.05, function() check() end) end
        end
        check()
    end)
end

-- Zooming the editor hides the quick terminal's own shell behind it. Rex ends
-- the zoom when focus moves to another pane, so focus it first.
local function focusEditor(session, callback)
    api(session, "session.focus_block", { block_id = session.block }, function(_, err)
        if active ~= session then return end
        if err then fail(session, err); return end
        api(session, "session.zoom_block", { block_id = session.block, zoom = true }, function(_, zoomErr)
            if active ~= session then return end
            if zoomErr then fail(session, zoomErr); return end
            if callback then callback() end
        end)
    end)
end

local function finish(session)
    if active ~= session then return end
    local result = readFile(session.directory .. "/result")
    local visible = quickTerminal() ~= nil
    local function continue()
        if result == "apply\n" then
            local edited = readFile(session.directory .. "/buffer.txt")
            if not edited then fail(session, "Cannot read the edited text."); return end
            returnToInput(session, edited)
        elseif result == "cancel\n" or not result then
            -- No result means the pane closed and Neovim got SIGHUP; that
            -- never authorizes applying. Never writes to the source or clipboard.
            cancel(session, visible)
        else
            fail(session, "Neovim did not exit successfully. Nothing pasted.")
        end
    end
    -- Leave the panel open if it was already open before this edit.
    if visible and not session.panelWasOpen then showQuickTerminal(session, false, continue) else continue() end
end

-- The quick terminal shows one remembered window of its own session; Rex only
-- records which one in its preferences.
local function quickTerminalWindow(callback)
    run("/usr/bin/defaults", { "export", rexID, "-" }, function(code, stdout, stderr)
        if code ~= 0 then callback(nil, "Cannot read Rex preferences: " .. stderr); return end
        local ok, tab = pcall(function()
            local value = hs.plist.readString(stdout)["QuickTerminal.tab.v1"]
            return hs.json.decode(value)
        end)
        if not ok or type(tab) ~= "table" or type(tab.sessionID) ~= "table"
            or type(tab.sessionID.sessionID) ~= "string" or type(tab.windowID) ~= "string" then
            callback(nil, "Cannot find the window of Rex's quick terminal."); return
        end
        callback(tab.sessionID.sessionID, tab.windowID)
    end)
end

local function openEditor(session, command)
    local app = hs.application.get(rexID)
    if not app then fail(session, "Rex is not running."); return end
    rex({ "client", "ls", "--json" }, function(clients, err)
        if active ~= session then return end
        if err then fail(session, err); return end
        for _, client in ipairs(clients.clients or {}) do
            if client.info and client.info.kind == "app" and client.connection_state ~= "lost"
                and client.principal and client.principal.pid == app:pid() then
                session.client = client.client_id
            end
        end
        if not session.client then fail(session, "The Rex app is not connected to its server."); return end
        session.panelWasOpen = quickTerminal() ~= nil
        -- Open the panel first: it refocuses its last pane as it appears,
        -- which would steal focus from (and unzoom) an editor created earlier.
        showQuickTerminal(session, true, function()
            quickTerminalWindow(function(rexSession, window)
                if active ~= session then return end
                if not rexSession then fail(session, window); return end
                session.rex = rexSession
                api(session, "session.new_split", { window_id = window, direction = "vertical", side = "after",
                    focus = true, layout = { block = { flavor = "com.superlogical.terminal.shell", label = "edit-popup",
                        options = { command = command, cwd = session.directory } } } }, function(split, splitErr)
                    if active ~= session then return end
                    if splitErr then fail(session, splitErr); return end
                    session.block = split.block_ids and split.block_ids[1]
                    if not session.block then fail(session, "Rex did not start the editor."); return end
                    -- Returns once edit-popup.sh, which writes the result, exits.
                    run(rexPath, { "wait", "-s", session.rex, session.block }, function() finish(session) end)
                    focusEditor(session)
                end)
            end)
        end)
    end)
end

local function executable(name)
    for _, directory in ipairs({ os.getenv("HOME") .. "/.local/bin/", "/opt/homebrew/bin/", "/usr/local/bin/", "/usr/bin/" }) do
        local path = directory .. name
        if hs.fs.attributes(path, "mode") == "file" then return path end
    end
end

local function launch(session)
    local nvim = executable("nvim")
    if not nvim then fail(session, "Neovim was not found."); return end
    local temporary = (os.getenv("TMPDIR") or "/tmp/"):gsub("/+$", "")
    run("/usr/bin/mktemp", { "-d", temporary .. "/hs-edit-popup.XXXXXX" }, function(code, stdout, stderr)
        if active ~= session then return end
        if code ~= 0 then fail(session, "Cannot create a private temporary directory: " .. stderr); return end
        session.directory = stdout:gsub("\n$", "")
        local ok, err = pcall(function()
            if not validTarget(session) or not targetFocused(session) then
                active = nil; removeFiles(session); return
            end
            local file = assert(io.open(session.directory .. "/buffer.txt", "wb"))
            assert(file:write(session.initial))
            assert(file:close())
            openEditor(session, { "/bin/bash", moduleDirectory .. "/edit-popup.sh", nvim,
                moduleDirectory .. "/edit-popup-nvim.lua", session.directory })
        end)
        if not ok then fail(session, tostring(err)) end
    end)
end

function M.start()
    if tap then return end
    local types = hs.eventtap.event.types
    local swallowed = false
    tap = hs.eventtap.new({ types.keyDown, types.keyUp }, function(event)
        if event:getKeyCode() ~= hs.keycodes.map.o then return false end
        if event:getType() == types.keyUp then
            local consume = swallowed; swallowed = false; return consume
        end
        if swallowed then return true end
        local flags = event:getFlags()
        if not flags.ctrl or flags.cmd or flags.alt or flags.shift or flags.fn then return false end
        local ok, session = pcall(capture)
        if not ok then log.w(tostring(session)); return false end
        if not session then return false end
        if active then
            -- Bring back an editor whose panel was hidden before it finished.
            local pending = active
            if not pending.block or quickTerminal() then return false end
            swallowed = true
            later(0, function()
                if active ~= pending then return end
                pending.panelWasOpen = false
                showQuickTerminal(pending, true, function() focusEditor(pending) end)
            end)
            return true
        end
        active, swallowed = session, true
        -- Do not launch processes or move focus inside the event-tap callback.
        later(0, function() if active == session then launch(session) end end)
        return true
    end):start()
    if not tap:isEnabled() then notify("Cannot watch Ctrl+o. Check Hammerspoon Accessibility/Input Monitoring permissions.") end
end

function M.stop()
    if tap then tap:stop(); tap = nil end
    if active then
        if active.guard then active.guard:stop() end
        restoreClipboard(active)
        fail(active, "Hammerspoon reloaded; automatic paste-back was cancelled.")
    end
    for timer in pairs(timers) do timer:stop() end
    for task in pairs(tasks) do task:terminate() end
    timers, tasks = {}, {}
end

return M
