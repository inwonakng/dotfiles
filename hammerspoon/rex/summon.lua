-- Outside Rex, Ctrl-W is a one-shot leader. Inside Rex the native leader
-- dispatches these same targets via the URL, leaving all its other keys alone.
local M = {}
local appID = "com.superlogical.rex"
local rex = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
local keys = { a = "agents", q = "scratch", c = "chat" }
local tap, pending, dispatch
local remembered = {}
local editor = "hs-edit-popup"

local function matches(title, label)
    return title == label or title:sub(-#label - 3) == " - " .. label
end

-- A reload can leave both a tile and a summoned window on the same session.
-- Only the native window we owned before the reload is eligible for recovery.
function M.restoreTarget(win, saved)
    local app = win:application()
    if not app or app:bundleID() ~= appID or app:pid() ~= saved.pid or win:id() ~= saved.id then return end
    local target, title = saved.target, win:title() or ""
    if type(target) ~= "string" then return end
    local variant = target == "agents" and (title:match("^agents%-.+") or title:match(" %- agents%-.+"))
    if matches(title, target) or variant then
        remembered[target] = saved.id
        return target
    end
end

local function findWindow(app, target, sessions, floatingPids)
    local found, openSession, fallback
    local pid = app:pid()
    local windows = app:allWindows()
    for _, session in ipairs(sessions) do
        local label = session.label
        if label == target or (target == "agents" and label:match("^agents%-.+")) then
            fallback = fallback or session
            for _, window in ipairs(windows) do
                if window:isStandard() and matches(window:title(), label) then
                    -- A tiled window identifies a session to attach to, never a window to move.
                    openSession = openSession or session
                    local id = window:id()
                    if floatingPids[id] == pid then
                        if id == remembered[target] then return window, session end
                        found = found or { window, session }
                    end
                end
            end
        end
    end
    if found then return table.unpack(found) end
    return nil, openSession or fallback
end

local function waitFor(sleep, check, message)
    local deadline = hs.timer.absoluteTime() + 3e9
    repeat
        local result = check()
        if result then return result end
        sleep(0.04)
    until hs.timer.absoluteTime() >= deadline
    error(message, 0)
end

local function resolve(target, run, sleep, uninterrupted, floatingPids, popup)
    local app = hs.application.get(appID)
    if not app then
        assert(hs.application.launchOrFocusByBundleID(appID), "Cannot launch Rex")
        app = waitFor(sleep, function() return hs.application.get(appID) end, "Rex did not launch")
    end
    local function json(args)
        local output = run(rex, args)
        return assert(hs.json.decode(output), "Invalid Rex response")
    end
    local function sessions()
        return json({ "ls", "--json" }).sessions or {}
    end
    local window, session = findWindow(app, target, sessions(), floatingPids)
    if window and not popup then
        remembered[target] = window:id()
        return window
    end
    local client = waitFor(sleep, function()
        for _, c in ipairs(json({ "client", "ls", "--json" }).clients) do
            if c.info and c.info.kind == "app" and c.principal.pid == app:pid() then return c.client_id end
        end
    end, "Rex Mac client unavailable")
    if popup then popup.client = client end
    if window then
        popup.window, popup.id = window, session.session_id
        return window
    end

    -- New Window creates a shell in a new, randomly named session. Identify
    -- both the native window and that session before doing anything to either.
    local known = {}
    for _, s in ipairs(sessions()) do known[s.session_id] = true end
    for _, w in ipairs(app:allWindows()) do known[w:id()] = true end
    assert(uninterrupted(), "Rex summon interrupted")
    run(rex, { "-C", client, "do", "client.window.new" })
    -- The AX window appears before its shell and title are ready. Identify
    -- it by the new native ID, not by whichever window has keyboard focus.
    window = waitFor(sleep, function()
        local candidate
        for _, w in ipairs(app:allWindows()) do
            if w:id() and not known[w:id()] and w:isStandard() then
                assert(not candidate, "Multiple Rex windows opened at once")
                candidate = w
            end
        end
        return candidate
    end, "Rex did not open a new window")

    -- Rift calls this only after floating and sizing the window.
    return window, function(ensureFocus)
        local starter = waitFor(sleep, function()
            local fresh
            for _, s in ipairs(sessions()) do
                if not known[s.session_id] then
                    assert(not fresh, "Multiple Rex sessions opened at once")
                    fresh = s
                end
            end
            if fresh and matches(window:title(), fresh.label) then return fresh.session_id end
        end, "Cannot identify the starter session in the new Rex window")
        local function api(method)
            return json({ "api", "call", "-s", starter, method })
        end
        local initial = api("session.view")
        local block = assert(initial.windows[1].focused_block_id, "Missing starter shell")
        if not uninterrupted() then return end
        if not session and target == "scratch" then
            run(rex, { "session", "rename", starter, target })
            session = { label = target, session_id = starter }
        else
            if not session then
                if popup then
                    -- A harmless idle tab keeps the session alive between edits.
                    -- Never leave an interactive shell accepting stray keystrokes.
                    run(rex, { "new", editor, "--window", "Idle", "--shell=none", "--",
                        "/usr/bin/tail", "-f", "/dev/null" })
                elseif target == "agents" then
                    -- Let Pi Console create and register its own Overview, but keep
                    -- navigation here so the invoking Rex window stays untouched.
                    local bin = os.getenv("HOME") .. "/.local/bin/pi-console"
                    if hs.fs.attributes(bin .. "-dev") then bin = bin .. "-dev" end
                    run("/usr/bin/env", { "PI_CONSOLE_REX_CLIENT_STEP=1", bin, "rex", "overview", block })
                elseif target == "chat" then
                    run(rex, { "new", target, "--cwd", os.getenv("HOME"), "--", "irssi" })
                end
                session = select(2, findWindow(app, target, sessions(), floatingPids))
                assert(session, "Rex session did not start: " .. target)
            end
            -- session.select is scoped to the starter, but the Mac client can
            -- also consult the key window. Reacquire this exact one if necessary.
            if not ensureFocus() then return end
            assert(matches(window:title(), initial.label), "Rex starter session changed")
            run(rex, { "-C", client, "do", "-s", starter, "-b", block, "session.select", "session_id=" .. session.session_id })
        end
        waitFor(sleep, function() return matches(window:title(), session.label) end, "Rex did not open " .. session.label)
        remembered[target] = window:id()
        if popup then popup.window, popup.id = window, session.session_id end
        -- Never clean up an existing session, or a starter that received input,
        -- gained panes, changed layout, or started a foreground job.
        if starter ~= session.session_id and uninterrupted() then
            local blocks = api("session.list_blocks").blocks
            local process = json({ "block", "call", "-s", starter, "-b", block, "process" })
            local shell = process.foreground and process.foreground.name
            if #initial.windows == 1 and #blocks == 1 and blocks[1].block_id == block
                and (shell == "bash" or shell == "zsh")
                and blocks[1].owner == client and blocks[1].label == "shell"
                and api("session.view").revision == initial.revision and uninterrupted() then
                run(rex, { "api", "call", "-s", starter, "session.destroy", '{"undoable":true}' })
            end
        end
    end
end

function M.showingPopup(popup)
    return popup.window and matches(popup.window:title() or "", editor)
end

function M.openPopup(rift, popup, run, finished)
    rift.summon(editor, function(target, execute, sleep, uninterrupted, floatingPids)
        return resolve(target, execute, sleep, uninterrupted, floatingPids, popup)
    end, { w = 710, h = 200 }, function(err, window)
        if err then finished(err); return end
        if not window or not M.showingPopup(popup) then finished("Rex popup interrupted"); return end
        run(rex, { "run", "-s", popup.id, "--json", "--cwd", popup.directory,
            "--shell=none", "--keep-open", "--", table.unpack(popup.command) }, function(code, output, errors)
            local tab = code == 0 and hs.json.decode(output)
            popup.block = tab and tab.block_ids and tab.block_ids[1]
            if not popup.block then finished("Cannot start Rex editor: " .. errors); return end
            -- Rex's Mac client keeps its own tab selection. It can consult the
            -- key window even with -s, so never select after focus moved.
            local focused = hs.window.focusedWindow()
            if not focused or focused:id() ~= window:id() or not M.showingPopup(popup) then
                finished("Rex popup interrupted"); return
            end
            run(rex, { "-C", popup.client, "do", "-s", popup.id, "-b", popup.block, "session.select",
                "session_id=" .. popup.id, "window_id=" .. tab.window_id }, function(exit, _, stderr)
                if exit ~= 0 then finished("Cannot select Rex editor: " .. stderr); return end
                -- Closing just the editor tab leaves the native window alive.
                run(rex, { "wait", "-s", popup.id, popup.block }, function() popup.exited = true end)
                finished()
            end)
        end)
    end)
end

function M.closePopup(rift, popup, run, notify, finished)
    local function closeTab()
        if not popup.block then finished(); return end
        run(rex, { "api", "call", "-s", popup.id, "block.close", hs.json.encode({ block_id = popup.block }) },
            function(code, _, errors)
                if code ~= 0 and not popup.exited then notify("Cannot close Rex editor: " .. errors) end
                finished()
            end)
    end
    if not M.showingPopup(popup) then closeTab(); return end
    rift.parkPopup(popup.window, function() return M.showingPopup(popup) end, function(err)
        if err then notify("Cannot park Rex editor: " .. tostring(err)) end
        closeTab()
    end)
end

function M.start(rift)
    local function summon(target)
        rift.summon(target, resolve)
    end
    hs.urlevent.bind("rex-summon", function(_, params)
        for _, target in pairs(keys) do
            if params.target == target then return summon(target) end
        end
    end)
    local types = hs.eventtap.event.types
    local swallowed = {}
    tap = hs.eventtap.new({ types.keyDown, types.keyUp }, function(event)
        local code = event:getKeyCode()
        if event:getType() == types.keyUp then
            local consume = swallowed[code]
            swallowed[code] = nil
            return consume == true
        end
        if swallowed[code] then return true end
        local flags = event:getFlags()
        local plain = not (flags.cmd or flags.alt or flags.shift or flags.fn)
        local leader = plain and flags.ctrl and code == hs.keycodes.map.w
        if not pending and not leader then return false end
        local app = hs.application.frontmostApplication()
        local armed = pending and pending.app == app and hs.timer.absoluteTime() < pending.deadline
        pending = nil
        if not app or app:bundleID() == appID then return false end
        if armed then
            if leader then return false end -- Ctrl-W Ctrl-W: let the second one through
            local target = plain and not flags.ctrl and keys[hs.keycodes.map[code]]
            if target then dispatch = hs.timer.doAfter(0, function() summon(target) end) end
        elseif leader then
            pending = { app = app, deadline = hs.timer.absoluteTime() + 2e9 }
        else
            return false
        end
        swallowed[code] = true
        return true
    end):start()
    if not tap:isEnabled() then hs.alert.show("Cannot watch Ctrl-W. Check Hammerspoon permissions.") end
end

function M.stop()
    if tap then tap:stop() end
    if dispatch then dispatch:stop() end
    tap, pending, dispatch = nil, nil, nil
    hs.urlevent.bind("rex-summon", nil)
end

return M
