-- Outside Rex, Ctrl-W is a one-shot leader. Inside Rex the native leader
-- dispatches these same targets via the URL, leaving all its other keys alone.
local M = {}
local appID = "com.superlogical.rex"
local rex = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
local keys = { a = "agents", q = "scratch", c = "chat" }
local tap, pending, dispatch
local remembered = {}

local function matches(title, label)
    return title == label or title:sub(-#label - 3) == " - " .. label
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
    local window, session
    if not popup then window, session = findWindow(app, target, sessions(), floatingPids) end
    if window then
        remembered[target] = window:id()
        return window
    end

    -- New Window creates a shell in a new, randomly named session. Identify
    -- both the native window and that session before doing anything to either.
    local client = waitFor(sleep, function()
        for _, c in ipairs(json({ "client", "ls", "--json" }).clients) do
            if c.info and c.info.kind == "app" and c.principal.pid == app:pid() then return c.client_id end
        end
    end, "Rex Mac client unavailable")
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

    if popup then popup.window, popup.client = window, client end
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
                    -- Keep the terminal until Hammerspoon reads the result. Otherwise
                    -- Rex may show a different session in this window on exit.
                    local created = json({ "new", target, "--json", "--cwd", popup.directory,
                        "--shell=none", "--keep-open", "--", table.unpack(popup.command) })
                    popup.id = created.session_id
                    popup.block = created.initial_windows[1].block_ids[1]
                    session = { label = target, session_id = popup.id }
                elseif target == "agents" then
                    -- Let Pi Console create and register its own Overview, but keep
                    -- navigation here so the invoking Rex window stays untouched.
                    local bin = os.getenv("HOME") .. "/.local/bin/pi-console"
                    if hs.fs.attributes(bin .. "-dev") then bin = bin .. "-dev" end
                    run("/usr/bin/env", { "PI_CONSOLE_REX_CLIENT_STEP=1", bin, "rex", "overview", block })
                elseif target == "chat" then
                    run(rex, { "new", target, "--cwd", os.getenv("HOME"), "--", "irssi" })
                end
                session = session or select(2, findWindow(app, target, sessions(), floatingPids))
                assert(session, "Rex session did not start: " .. target)
            end
            -- session.select is scoped to the starter, but the Mac client can
            -- also consult the key window. Reacquire this exact one if necessary.
            if not ensureFocus() then return end
            assert(matches(window:title(), initial.label), "Rex starter session changed")
            run(rex, { "-C", client, "do", "-s", starter, "-b", block, "session.select", "session_id=" .. session.session_id })
        end
        waitFor(sleep, function() return matches(window:title(), session.label) end, "Rex did not open " .. session.label)
        if popup then popup.attached = true else remembered[target] = window:id() end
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

function M.openPopup(rift, popup, finished)
    rift.summon(popup.label, function(target, run, sleep, uninterrupted, floatingPids)
        return resolve(target, run, sleep, uninterrupted, floatingPids, popup)
    end, { w = 800, h = 310 }, function(err)
        if not err and not popup.attached then err = "Rex popup interrupted" end
        finished(err)
    end)
end

function M.showingPopup(popup)
    return popup.window and matches(popup.window:title() or "", popup.label)
end

function M.closePopup(popup, run, notify, finished)
    if not popup.id then finished(); return end
    -- Closing a native window detaches it; the server session lives on.
    -- Only destroy a session if it still contains just our editor.
    run(rex, { "api", "call", "-s", popup.id, "session.list_blocks" }, function(code, output, errors)
        local view = code == 0 and hs.json.decode(output)
        if not view then
            notify("Cannot inspect Rex editor: " .. errors)
            finished()
            return
        end
        local function cleanup(method, params)
            run(rex, { "api", "call", "-s", popup.id, method, params }, function(exit, _, stderr)
                if exit ~= 0 then notify("Cannot close Rex editor: " .. stderr) end
                finished()
            end)
        end
        local blocks = view.blocks or {}
        if #blocks > 1 or (#blocks == 1 and blocks[1].block_id ~= popup.block) then
            for _, block in ipairs(blocks) do
                if block.block_id == popup.block then
                    cleanup("block.close", hs.json.encode({ block_id = popup.block }))
                    return
                end
            end
            finished()
            return
        end
        -- Rex disables the AX close button. Its close action can consult the
        -- key window, so issue it before returning focus, only for our popup.
        local focused = hs.window.focusedWindow()
        if #blocks == 1 and focused and focused:id() == popup.window:id() and M.showingPopup(popup) then
            run(rex, { "-C", popup.client, "do", "-s", popup.id, "-b", popup.block, "client.window.close" },
                function(exit, _, stderr)
                    if exit ~= 0 then notify("Cannot close Rex window: " .. stderr) end
                    cleanup("session.destroy")
                end)
        else
            cleanup("session.destroy")
        end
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
