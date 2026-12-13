-- Rift owns workspace/window definitions; Hammerspoon owns the custom automation.
-- hs.task captures its loading Lua state for late stream callbacks. Load native
-- extensions on the main thread before any queued coroutine can first use them.
require("hs.task")
require("hs.timer")
require("hs.json")
require("hs.fs")
require("hs.logger")
require("hs.window")
local NativeFocus = require("rift.native-focus")
require("hs.eventtap")
require("hs.screen")
require("hs.screen.watcher")
require("hs.spaces.watcher")
require("hs.caffeinate.watcher")
local History = require("rift.history")
local Indicator = require("rift.indicator")
local Picker = require("rift.picker")
local M = {}
local log = hs.logger.new("rift", "info")
local home = os.getenv("HOME")
local cacheFile = home .. "/.cache/rift-windows.json"
local cache = hs.fs.attributes(cacheFile) and hs.json.read(cacheFile)
if hs.fs.attributes(cacheFile) and type(cache) ~= "table" then
    error("Cannot read Rift window history: " .. cacheFile)
end
cache = cache or {}

local function executable(name)
    for _, directory in ipairs({ "/opt/homebrew/bin/", "/usr/local/bin/", "/usr/bin/" }) do
        local path = directory .. name
        if hs.fs.attributes(path, "mode") == "file" then return path end
    end
    error("Executable not found: " .. name)
end

local riftCli = executable("rift-cli")
local running = false
local generation = 0
local jobs, tasks, timers = {}, {}, {}
local current, history, stream, servers
local focusWatch
local singleDisplay, centerTarget, centerTask, centerTimeout
local inputGuards = {}
local focusIntent, closeRevision = 0, 0
local workspaceSnapshots = {}
local heartbeat, recoveryTimer, recoveryQueued, wakeWatcher
local expiry, expiryQueued, persistTimer, cacheDirty
local indicator, indicatorPending, screenWatcher, screenLayout, spaceWatcher, picker, border
local lastError
local workspaceRevision = 0
local workspaceRevisions = {} -- History queries are independent across native Spaces.
local pump, requestRecovery

local function now() return hs.timer.absoluteTime() / 1e9 end

local function persist()
    if persistTimer then persistTimer:stop(); persistTimer = nil end
    if not cacheDirty then return end
    hs.fs.mkdir(home .. "/.cache")
    local temporary = cacheFile .. ".tmp"
    local file = assert(io.open(temporary, "w"))
    local ok, err = file:write(hs.json.encode(cache), "\n")
    local closed, closeError = file:close()
    assert(ok, err)
    assert(closed, closeError)
    assert(os.rename(temporary, cacheFile))
    cacheDirty = false
end

local function schedulePersist()
    cacheDirty = true
    if persistTimer then return end
    -- Bound the delay even during continuous focus changes, rather than
    -- restarting the timer indefinitely. Memory always has the latest history.
    persistTimer = hs.timer.doAfter(0.5, function()
        persistTimer = nil
        local ok, err = pcall(persist)
        if not ok then lastError = tostring(err); log.e(lastError) end
    end)
end

local function save(workspace, key, window)
    cache[workspace] = cache[workspace] or {}
    local previous = cache[workspace][key]
    if (not previous and not window) or (previous and window
        and History.sameId(previous.id, window.id)
        and previous.window_server_id == window.window_server_id) then return end
    cache[workspace][key] = window and {
        id = window.id, window_server_id = window.window_server_id,
    } or nil
    schedulePersist()
end

local function resume(thread, ...)
    if not running or current ~= thread then return end
    local ok, err = coroutine.resume(thread, ...)
    if not ok then
        lastError = tostring(err)
        log.e(lastError)
    end
    if not ok or coroutine.status(thread) == "dead" then
        current = nil
        pump()
    end
end

pump = function()
    if not running or current or #jobs == 0 then return end
    current = coroutine.create(table.remove(jobs, 1))
    resume(current)
end

local function enqueue(fn)
    if not running then return end
    table.insert(jobs, fn)
    pump()
end

-- Await child processes without blocking Hammerspoon's UI/IPC thread. All actions
-- and stream events share this queue so focus history observes the original order.
local function run(path, args, allowFailure, timeout)
    local thread = coroutine.running()
    local task, watchdog
    local completed, cleaned, timedOut = false, false, false
    local outputFile = os.tmpname()
    local ok, errorFile = pcall(os.tmpname)
    if not ok then os.remove(outputFile); error(errorFile) end
    local function cleanup()
        if cleaned then return end
        cleaned = true
        for _, file in ipairs({ outputFile, errorFile }) do
            local removed, err = os.remove(file)
            if not removed then log.w("Cannot remove task output: " .. tostring(err)) end
        end
    end
    local function readOutput(file)
        local handle = assert(io.open(file, "rb"))
        local data, err = handle:read("*a")
        local closed, closeError = handle:close()
        assert(data, err)
        assert(closed, closeError)
        return data
    end
    local function finish(code)
        if completed then return end
        completed = true
        if watchdog then watchdog:stop(); timers[watchdog] = nil end
        if task then tasks[task] = nil end
        local captured, stdout, stderr = pcall(function()
            return readOutput(outputFile), readOutput(errorFile)
        end)
        cleanup()
        if not captured then code, stderr, stdout = -1, tostring(stdout), "" end
        if timedOut then stderr = "Command timed out: " .. path end
        -- Leave the native callback before resuming the action coroutine.
        local settled
        settled = hs.timer.doAfter(0, function()
            timers[settled] = nil
            resume(thread, code, stdout, stderr)
        end)
        timers[settled] = true
    end
    -- hs.task may deliver streamed bytes after its exit callback (even after a
    -- zero-delay timer). Files give us complete output at exit without filling
    -- an undrained pipe on large workspace queries. exec preserves termination
    -- and exit status; positional arguments avoid shell interpolation.
    local command = { "-c", 'out=$1; err=$2; shift 2; exec "$@" >"$out" 2>"$err"',
        "rift-task", outputFile, errorFile, path }
    for _, argument in ipairs(args) do table.insert(command, argument) end
    local created
    created, task = pcall(hs.task.new, "/bin/sh", finish, command)
    if not created then cleanup(); error(task) end
    if not task then cleanup(); error("Cannot create task: " .. path) end
    tasks[task] = cleanup
    if not task:start() then
        tasks[task] = nil
        cleanup()
        error("Cannot start task: " .. path)
    end
    if timeout ~= false then
        watchdog = hs.timer.doAfter(timeout or 3, function()
            timedOut = true
            task:terminate()
            finish(-1)
        end)
        timers[watchdog] = true
    end
    local code, stdout, stderr = coroutine.yield()
    if code ~= 0 and not allowFailure then
        error(string.format("%s %s: %s (exit %s)", path, table.concat(args, " "), stderr, code))
    end
    return stdout, code
end

local function sleep(seconds)
    local thread = coroutine.running()
    local timer
    timer = hs.timer.doAfter(seconds, function()
        timers[timer] = nil
        resume(thread)
    end)
    timers[timer] = true
    coroutine.yield()
end

local function cli(args) return run(riftCli, args) end

local function query(kind, space)
    local revision = workspaceRevision
    local args = { "query", kind }
    if space then table.insert(args, "--space-id"); table.insert(args, tostring(space)) end
    local output = cli(args)
    local value = hs.json.decode(output)
    local shape = kind == "layout" and "^%s*{" or "^%s*%["
    local emptyLayout = kind == "layout" and value == nil and output:match("^%s*null%s*$")
    assert((type(value) == "table" and output:match(shape)) or emptyLayout,
        "Invalid Rift response for query " .. kind .. ": " .. output)
    if kind == "workspaces" and revision == workspaceRevision then
        for _, workspace in ipairs(value) do
            workspaceSnapshots[workspace.id] = {
                windows = workspace.windows, active = workspace.is_active, revision = revision,
            }
            -- Blacklisted apps may receive native focus without a Rift focus
            -- event. Bind their native observations to confirmed membership too.
            for _, window in ipairs(workspace.windows) do
                local record = focusWatch and focusWatch.current
                if record and record.id and record.id == window.window_server_id and record.pid == window.id.pid then
                    record.window, record.workspace = window, workspace.id
                end
            end
        end
    end
    return value
end

-- Only workspace entries with an actual deadline need a wakeup. A pending
-- entry waiting for native focus (deadline=nil) must not turn into polling.
local function scheduleExpiry()
    if expiry then expiry:stop(); expiry = nil end
    if not running or not history or expiryQueued then return end
    local deadline
    for _, pending in pairs(history.pending) do
        if pending.deadline then deadline = math.min(deadline or math.huge, pending.deadline) end
    end
    if not deadline then return end
    local controller, token = history, generation
    expiry = hs.timer.doAfter(math.max(0, deadline - now()), function()
        expiry = nil
        local pending = {}
        expiryQueued = pending
        enqueue(function()
            if token ~= generation or history ~= controller then return end
            local ok, err = pcall(function()
                controller:expire(function(space)
                    local revision = workspaceRevisions[space]
                    local workspaces = query("workspaces", space)
                    return revision == workspaceRevisions[space] and workspaces or {}
                end)
            end)
            if expiryQueued == pending then expiryQueued = nil end
            if not ok then error(err) end
            scheduleExpiry()
        end)
    end)
end

function M.refreshIndicator()
    if not running or not stream then return end
    if indicatorPending then indicatorPending.dirty = true; return end
    local pending, token = {}, generation
    indicatorPending = pending
    enqueue(function()
        if token ~= generation then return end
        local function refresh()
            local displays = query("displays")
            table.sort(displays, function(a, b)
                local left, right = a.frame.origin, b.frame.origin
                if left.x ~= right.x then return left.x < right.x end
                if left.y ~= right.y then return left.y < right.y end
                return a.uuid < b.uuid
            end)
            local entries = {}
            for _, display in ipairs(displays) do
                if display.space then
                    for _, workspace in ipairs(query("workspace-layout", display.space)) do
                        if workspace.is_active then
                            table.insert(entries, {
                                uuid = display.uuid, name = display.name,
                                workspace = workspace.name, mode = workspace.layout_mode,
                            })
                            break
                        end
                    end
                end
            end
            if token == generation and stream and not pending.dirty then indicator:update(entries) end
        end
        -- A transient CLI/JSON failure must not remove the last valid icon.
        -- Retry once; newer events already request their own fresh snapshot.
        local ok, err
        for attempt = 1, 2 do
            pending.dirty = false
            ok, err = pcall(refresh)
            if ok or token ~= generation or pending.dirty then break end
        end
        if indicatorPending == pending then indicatorPending = nil end
        if token ~= generation then return end
        if pending.dirty then M.refreshIndicator() end
        if not ok then error(err) end
    end)
end

local function context(space)
    -- Keep membership and active workspace in one snapshot across async queries.
    for _, workspace in ipairs(query("workspaces", space)) do
        if workspace.is_active then return workspace.windows, workspace.id end
    end
    return {}, "default"
end

local function nativeFocused(windows)
    local native = hs.window.focusedWindow()
    if not native then return nil, false end
    local app = native:application()
    for _, window in ipairs(windows) do
        if app and window.window_server_id == native:id() and window.id.pid == app:pid() then
            return window, true
        end
    end
    return nil, true -- Native focus outside this workspace is still real focus.
end

local function nativeWindow(window)
    local app = hs.application.applicationForPID(window.id.pid)
    local native = app and window.window_server_id and app:getWindow(window.window_server_id)
    assert(native and app:pid() == window.id.pid, "Rift window is no longer available")
    return native, app
end

local function focusedId()
    local window = hs.window.focusedWindow()
    return window and window:id()
end

local function frontmostPid()
    local app = hs.application.frontmostApplication()
    return app and app:pid()
end

local function floatOrder(windows, target)
    local members = {}
    for _, window in ipairs(windows) do
        if window.window_server_id then members[window.window_server_id] = window end
    end
    -- WindowServer lists visible windows front to back. Ignore other workspaces
    -- and leave hidden/minimized windows out of both repair and verification.
    local misplaced, front, targetOnTop = {}, nil, nil
    local seenTile = false
    for _, id in ipairs(hs.window._orderedwinids()) do
        local window = members[id]
        if window then
            front = front or id
            if id == target.window_server_id then
                targetOnTop = front == id
            elseif not window.is_floating then
                seenTile = true
            elseif seenTile then
                table.insert(misplaced, window)
            end
        end
    end
    return targetOnTop, misplaced
end

local function stackFloats(windows, target)
    local failures = {}
    local function attempt(fn)
        local ok, err = pcall(fn)
        if not ok then table.insert(failures, tostring(err)) end
    end
    local targetOnTop, misplaced = floatOrder(windows, target)
    if targetOnTop == nil then return failures end -- Wait for the target to appear.
    -- Raise back to front to preserve the relative order of the displaced floats.
    for i = #misplaced, 1, -1 do
        local window = misplaced[i]
        attempt(function()
            local native = nativeWindow(window)
            assert(native:raise(), "Cannot raise Rift window " .. tostring(window.window_server_id))
        end)
    end
    -- AXRaise can change the main window within an app, or leave an inactive
    -- app below the target. Repair focus and stacking independently.
    if #misplaced > 0 then targetOnTop = floatOrder(windows, target) end
    if targetOnTop ~= nil then
        local lostFocus = focusedId() ~= target.window_server_id
        if lostFocus or not targetOnTop then
            attempt(function()
                local native = nativeWindow(target)
                if lostFocus then assert(native:becomeMain(), "Cannot restore Rift focus target") end
                if not targetOnTop then assert(native:raise(), "Cannot raise Rift focus target") end
            end)
        end
    end
    return failures
end

local function floatsAboveTiles(windows, target)
    local targetOnTop, misplaced = floatOrder(windows, target)
    return targetOnTop and #misplaced == 0
end

local function watchInput()
    local cancelled = false
    local types = hs.eventtap.event.types
    local guard = hs.eventtap.new({ types.keyDown, types.leftMouseDown,
        types.rightMouseDown, types.otherMouseDown }, function()
        cancelled = true
        return false
    end):start()
    if not guard:isEnabled() then
        guard:stop()
        log.w("Cannot monitor input; skipping automatic focus restoration")
        return nil
    end
    inputGuards[guard] = true
    return guard, function() return not cancelled end
end

local function stopWatchingInput(guard)
    guard:stop()
    inputGuards[guard] = nil
end

local function activateWindow(native, app)
    -- Unlike hs.window:focus(), this has no delayed Finder becomeMain callback
    -- which could steal focus back after the user moves on.
    assert(native:becomeMain(), "Cannot make Rift window main")
    assert(app:setFrontmost(false), "Cannot activate Rift window application")
    assert(native:raise(), "Cannot raise Rift focus target")
end

local function focusWindow(window, afterFocus, expectedWorkspace, valid, space)
    local revision, initial, initialApp = workspaceRevision, focusedId(), frontmostPid()
    local windows, workspace = context(space)
    -- Queries yield to the event stream. Never apply an old action after a switch
    -- or after the user/app has selected a different native window.
    if revision ~= workspaceRevision or focusedId() ~= initial or frontmostPid() ~= initialApp
        or (valid and not valid())
        or (expectedWorkspace and workspace ~= expectedWorkspace) then return false end
    local available = History.find(windows, window)
    if not available then return false, "unavailable" end
    if available.is_floating ~= window.is_floating then return false end
    local native, app = nativeWindow(window)
    local id = native:id()
    if initial ~= id then activateWindow(native, app) end
    local deadline = now() + 1
    local timeoutError = (afterFocus and "Floating window order did not settle for Rift window "
        or "Native focus did not reach Rift window ") .. tostring(window.window_server_id)
    local stacked, verified, reached = false, false, false
    local function stackAndRefresh(activeWindows)
        if afterFocus(activeWindows) == false then return false end
        if revision ~= workspaceRevision or (valid and not valid())
            or focusedId() ~= id or frontmostPid() ~= window.id.pid then return false end
        return true
    end
    while true do
        if revision ~= workspaceRevision or (valid and not valid()) then return false end
        local actual = focusedId()
        if actual == id then
            reached = true
            -- Each batch stays synchronous, but its success is checked against
            -- WindowServer order after yielding, not AXRaise's return value.
            if afterFocus and not stacked then
                stacked = stackAndRefresh(windows)
            end
            if focusedId() ~= id then return false end
            local activeWindows, activeWorkspace = context(space)
            if revision ~= workspaceRevision or workspace ~= activeWorkspace
                or (valid and not valid()) then return false end
            local member = History.find(activeWindows, window)
            if not member then return false, "unavailable" end
            local observed = nativeFocused(activeWindows)
            if member.is_floating ~= window.is_floating or not observed
                or not History.sameId(observed.id, window.id) then return false end
            if not afterFocus then return true end
            if now() >= deadline then error(timeoutError) end
            if stacked and floatsAboveTiles(activeWindows, member) then
                -- Require a second observation after another event-loop turn
                -- and fresh membership query to catch deferred activation raises.
                if verified then return true end
                verified = true
            else
                verified = false
                stacked = stackAndRefresh(activeWindows)
                if focusedId() ~= id then return false end
            end
            windows = activeWindows
        elseif reached or (actual and actual ~= initial) then
            return false
        end
        if now() >= deadline then error(timeoutError) end
        sleep(0.02)
    end
end

local function focus(window, afterFocus, expectedWorkspace, valid, space)
    local intent = focusIntent
    local guard, inputValid
    if afterFocus then
        guard, inputValid = watchInput()
        if not guard then return false end
    end
    local function currentIntent()
        return intent == focusIntent and (not valid or valid())
            and (not inputValid or inputValid())
    end
    -- Always remove the temporary input listener, including cancellation/error
    -- paths which yield through native tasks before returning here.
    local ok, selected, reason = pcall(focusWindow, window, afterFocus, expectedWorkspace, currentIntent, space)
    if guard then stopWatchingInput(guard) end
    if not ok then error(selected, 0) end
    return selected, reason
end

local function cachedWindow(windows, workspace, key, predicate)
    local window = History.find(windows, (cache[workspace] or {})[key])
    if window and predicate(window) then return window end
end

local function observeNativeFocus(record)
    if border then border:scheduleRefresh() end
    if not record or not record.id then return end
    for workspace, snapshot in pairs(workspaceSnapshots) do
        for _, window in ipairs(snapshot.windows) do
            if window.window_server_id == record.id and window.id.pid == record.pid then
                record.window, record.workspace = window, workspace
            end
        end
    end
end

local function restoreAfterClose(source)
    if border then border:scheduleRefresh() end
    if not history then return end
    local closed = history:takeClosed(source.id, source.pid)
    if not closed and source.window then
        closed = { window = source.window, workspace = source.workspace }
    end
    if not closed then return end
    local snapshot = workspaceSnapshots[closed.workspace]
    if not snapshot or not snapshot.active or snapshot.revision ~= workspaceRevision then return end
    closeRevision = closeRevision + 1
    local token, controller, revision = generation, history, workspaceRevision
    local intent, closing = focusIntent, closeRevision
    -- Observe only while this close is pending; never inspect/store input.
    local guard, inputValid = watchInput()
    if not guard then return end
    local function valid()
        return inputValid() and token == generation and revision == workspaceRevision
            and intent == focusIntent and closing == closeRevision
    end
    local function availableWindows(windows)
        local available = {}
        for _, window in ipairs(windows) do
            -- Rift can still list the confirmed dead source for several events.
            if not History.sameId(window.id, closed.window.id) then
                local found, candidate = pcall(nativeWindow, window)
                if found and candidate:isVisible() and not candidate:isMinimized() then
                    table.insert(available, window)
                end
            end
        end
        return available
    end
    -- Keep the pre-handoff target while automatic successor events settle.
    local target = controller:closeTarget(closed, availableWindows(snapshot.windows))
    if not target then stopWatchingInput(guard); return end
    -- Do the first native handoff right in the destruction callback. Do not put
    -- a sleep, CLI round trip, or the existing job backlog in front of it.
    local handedOff, handoffError = pcall(function()
        local windows = availableWindows(snapshot.windows)
        if not valid() then return end
        local nativeTarget, app = nativeWindow(target)
        assert(nativeTarget:becomeMain(), "Cannot make close fallback main")
        assert(app:setFrontmost(false), "Cannot activate close fallback")
        assert(nativeTarget:raise(), "Cannot raise close fallback")
        if target.is_floating then stackFloats(windows, target) end
    end)
    if not handedOff then log.w("Immediate close handoff: " .. tostring(handoffError)) end
    local deadline = now() + 1
    enqueue(function()
        local ok, err = pcall(function()
            -- macOS/Rift may deliver their automatic successor after our first
            -- handoff (including Finder's ID 0 -> tile). This is still the same
            -- close operation, unless actual input/navigation supersedes it.
            while valid() do
                local windows, workspace = context()
                if not valid() or workspace ~= closed.workspace then return end
                if now() >= deadline then error("Close focus did not settle on " .. closed.workspace) end
                local available = availableWindows(windows)
                local member = History.find(available, target)
                if not member then return end
                target = member
                local removed = not History.find(windows, closed.window)
                local failures = {}
                local selected = controller.focus(target, target.is_floating and function(activeWindows)
                    -- Verification may still query the dead source. Never try
                    -- to raise it while Rift catches up with AX destruction.
                    failures = stackFloats(availableWindows(activeWindows), target)
                    return #failures == 0
                end or nil, workspace, valid)
                if #failures > 0 then error("Cannot raise close fallback:\n" .. table.concat(failures, "\n")) end
                if selected and removed then
                    controller:remember(workspace, target)
                    return
                end
                -- A native automatic fallback can interrupt focus verification.
                -- Retry only this confirmed close, with fresh membership.
                if not valid() then return end
                if now() >= deadline then error("Close focus did not settle on " .. closed.workspace) end
                sleep(0.02)
            end
        end)
        stopWatchingInput(guard)
        if not ok then error(err) end
    end)
end

-- Center after the selected window arrives at Rift's first destination.
-- Without WindowServer notifications, preserve the original early fallback.
local function centerSelectedColumn()
    local target = centerTarget
    if not singleDisplay or not target or target.waiting or target.handled or centerTask or not stream then return end
    target.centering = true
    local task
    task = hs.task.new(riftCli, function(code, _, stderr)
        if centerTask ~= task then return end
        centerTask = nil
        centerTimeout:stop(); centerTimeout = nil
        if code ~= 0 then
            target.handled, target.centering = false, false
            if centerTarget == target and border then border:cancelPlacement() end
            log.w("Early centering failed (" .. code .. "): " .. stderr)
        end
        if centerTarget ~= target then centerSelectedColumn() end
    end, { "execute", "layout", "center-selection" })
    if not task or not task:start() then
        target.centering = false
        if border then border:cancelPlacement() end
        log.w("Cannot start centering")
        return
    end
    target.handled, centerTask = true, task
    centerTimeout = hs.timer.doAfter(3, function() task:terminate() end)
end

local function observeLayout(event)
    -- CenterSelection has no display argument; keep the focus-based fallback
    -- when the event may have come from a different display than the command.
    if not singleDisplay then return end
    local layout = event.layout
    local selected = layout and layout.selected_window
    local previous = centerTarget
    centerTarget = nil
    if not selected or layout.mode ~= "scrolling" or not layout.is_active_workspace then
        if border then border:cancelPlacement() end
        return
    end
    for _, id in ipairs(layout.floating_windows) do
        if History.sameId(id, layout.focused_window) then
            if border then border:cancelPlacement() end
            return
        end
    end
    local root = layout.container_tree
    for _, column in ipairs(root.children) do
        for _, window in ipairs(column.children) do
            if History.sameId(window.window_id, selected) then
                if window.is_fullscreen or window.is_fullscreen_within_gaps then
                    if border then border:cancelPlacement() end
                    return
                end
                local tile, frame = root.frame, column.frame
                local needsCenter = frame.size.width < tile.size.width and math.abs(frame.origin.x
                    + frame.size.width / 2 - tile.origin.x - tile.size.width / 2) > 1
                local same = previous and previous.index == layout.workspace_id and History.sameId(previous.id, selected)
                if same and ((needsCenter and (previous.waiting or previous.centering))
                    or (not needsCenter and previous.final)) then
                    centerTarget = previous
                    return
                end
                local id
                for _, snapshot in pairs(workspaceSnapshots) do
                    local member = History.find(snapshot.windows, { id = selected })
                    if member then id = member.window_server_id; break end
                end
                local target = { index = layout.workspace_id, id = selected, final = not needsCenter,
                    handled = not needsCenter }
                centerTarget = target
                if border and id and border.events.ready then
                    local geometry = window.frame
                    local rect = { x = geometry.origin.x, y = geometry.origin.y,
                        w = geometry.size.width, h = geometry.size.height }
                    target.waiting = needsCenter
                    local landed
                    if needsCenter then
                        landed = function()
                            if centerTarget ~= target then return end
                            target.waiting = false
                            centerSelectedColumn()
                        end
                    end
                    border:expectPlacement(id, rect, landed)
                else
                    if border then border:cancelPlacement() end
                    if needsCenter then centerSelectedColumn() end
                end
                return
            end
        end
    end
    if border then border:cancelPlacement() end
end

local function disconnect()
    generation = generation + 1
    centerTarget = nil
    if border then border:cancelPlacement() end
    if centerTimeout then centerTimeout:stop(); centerTimeout = nil end
    if centerTask then
        local task = centerTask
        centerTask = nil
        task:terminate()
    end
    if expiry then expiry:stop(); expiry = nil end
    expiryQueued = nil
    if picker then picker:cancel("rift-disconnect") end
    indicatorPending = nil
    if indicator then indicator:clear() end
    if stream then stream:terminate(); stream = nil end
    for guard in pairs(inputGuards) do guard:stop() end
    inputGuards = {}
    workspaceSnapshots = {}
    history, servers = nil, nil
end

local function connect(pids)
    disconnect()
    servers = pids
    history = History.new(cache, save, focus, now, stackFloats, nativeFocused)
    local token, buffered = generation, ""
    stream = hs.task.new(riftCli, function(code, _, stderr)
        if token ~= generation then return end
        stream = nil
        indicator:clear()
        if picker then picker:cancel("rift-stream-ended") end
        if running then
            log.w("Rift event stream ended (" .. code .. "): " .. stderr)
            requestRecovery()
        end
    end, function(_, stdout, stderr)
        if not running or token ~= generation then return false end
        if stderr ~= "" then log.w(stderr) end
        buffered = buffered .. stdout
        while true do
            local newline = buffered:find("\n", 1, true)
            if not newline then break end
            local line = buffered:sub(1, newline - 1)
            buffered = buffered:sub(newline + 1)
            local event = hs.json.decode(line)
            if type(event) == "table" then
                -- Observe switches immediately, not after a yielding focus action.
                if event.type == "workspace_changed" then
                    if picker then picker:cancel("rift-workspace-changed") end
                    history:workspaceChanged(event)
                    workspaceRevision = workspaceRevision + 1
                    workspaceRevisions[event.space_id] = (workspaceRevisions[event.space_id] or 0) + 1
                    centerTarget = nil
                    if border then border:cancelPlacement() end
                elseif event.type == "layout_changed" then
                    observeLayout(event)
                end
                if event.type == "workspace_changed" or event.type == "layout_changed" then
                    M.refreshIndicator()
                end
                if event.type == "workspace_changed" or event.type == "focused_window_changed"
                    or event.type == "windows_changed" or event.type == "layout_changed" then
                    focusWatch:schedule()
                    enqueue(function()
                        if token ~= generation then return end
                        local ok, err = pcall(function()
                            local revision = workspaceRevisions[event.space_id]
                            local workspaces = query("workspaces", event.space_id)
                            if revision == workspaceRevisions[event.space_id] then
                                history:handle(event, workspaces)
                                scheduleExpiry()
                                -- Rift can restore focus after a close without revealing its column.
                                -- Ignore layout_changed so centering cannot trigger itself.
                                if event.type ~= "layout_changed" then
                                    for _, workspace in ipairs(workspaces) do
                                        if workspace.is_focused and workspace.layout_mode == "scrolling" then
                                            local window = nativeFocused(workspace.windows)
                                            local early = singleDisplay and centerTarget
                                            local handled = early and (early.waiting or early.centering
                                                or (event.type ~= "windows_changed" and early.handled))
                                                and early.index == workspace.index and window and History.sameId(early.id, window.id)
                                            if window and not window.is_floating and not handled then
                                                cli({ "execute", "layout", "center-selection" })
                                            end
                                            break
                                        end
                                    end
                                end
                            end
                        end)
                        if not ok then disconnect(); error(err) end
                    end)
                end
            else
                log.e("Invalid Rift event: " .. line)
            end
        end
        return true
    end, { "subscribe", "mach", "*" })
    assert(stream and stream:start(), "Cannot subscribe to Rift events")
    M.refreshIndicator()
    local layout = query("layout")
    if layout then history:seed(layout.space_id, query("workspaces", layout.space_id)) end
    focusWatch:schedule()
end

local function checkServer()
    local pids, code = run("/usr/bin/pgrep", { "-a", "-x", "rift" }, true)
    if code == 1 then disconnect(); return end
    assert(code == 0, "Cannot check Rift process")
    -- Mach subscriptions can remain alive after their Rift server dies.
    if not stream or pids ~= servers then
        local ok, err = pcall(connect, pids)
        if not ok then disconnect(); error(err) end
    end
end

-- Coalesce display/wake notifications and never build a recovery backlog if
-- an action or a slow CLI command already occupies the queue.
requestRecovery = function()
    if not running then return end
    if recoveryQueued then recoveryQueued.dirty = true; return end
    if recoveryTimer then recoveryTimer:stop() end
    recoveryTimer = hs.timer.doAfter(0.3, function()
        recoveryTimer = nil
        local pending = {}
        recoveryQueued = pending
        enqueue(function()
            local ok, err = pcall(function()
                checkServer()
                M.refreshIndicator()
            end)
            if recoveryQueued == pending then recoveryQueued = nil end
            if pending.dirty then requestRecovery() end
            if not ok then error(err) end
        end)
    end)
end

-- Alt+Tab uses the same direct focus path as named and numbered shortcuts.
-- Fall back to Rift's "last" until a previous workspace has been observed.
function M.switchWorkspace(selector)
    focusIntent = focusIntent + 1
    assert(selector == nil or type(selector) == "number" or type(selector) == "string",
        "Unsupported workspace selector")
    enqueue(function()
        local revision, initial = workspaceRevision, focusedId()
        local workspaces = query("workspaces")
        if revision ~= workspaceRevision or focusedId() ~= initial then return end
        local source, destination
        for _, workspace in ipairs(workspaces) do
            if workspace.is_active then source = workspace end
            if (type(selector) == "number" and workspace.index == selector)
                or (type(selector) == "string" and workspace.name == selector) then
                destination = workspace
            end
        end
        if not source or (selector ~= nil and not destination) then return end
        local controller = history or History.new(cache, save, focus, now, stackFloats, nativeFocused)
        if selector == nil then destination = controller:previousWorkspace(source, workspaces) end
        controller:remember(source.id, nativeFocused(source.windows))
        -- Save references before the switch, not after automatic entry can record
        -- Rift's incoming tile. Snapshot every workspace for the unknown "last".
        local remembered = {}
        for workspace, state in pairs(cache) do remembered[workspace] = state.last_focused end
        local args = { "execute", "workspace", "last" }
        if destination then
            args = { "execute", "workspace", "switch", tostring(destination.index) }
            -- Native activation lets Rift enter on the float instead of raising a
            -- tile first. Rift's window focus command only works locally.
            local target = History.find(destination.windows, remembered[destination.id])
            if target and target.is_floating and destination.id ~= source.id then
                local intent = focusIntent
                local ok = pcall(function() activateWindow(nativeWindow(target)) end)
                if ok then
                    local _, active = context()
                    -- Normal workspace entry handles stacking. Only fall back to
                    -- an explicit switch if Rift didn't follow the activation.
                    if active ~= source.id or revision ~= workspaceRevision or intent ~= focusIntent then return end
                    local currentId = focusedId()
                    if currentId ~= initial and currentId ~= target.window_server_id then return end
                end
            end
        end
        cli(args)
        local switchedRevision = workspaceRevision
        -- Multiple observed transitions mean newer workspace intent.
        if switchedRevision > revision + 1 then return end
        local windows, workspace = context()
        -- Rift's own entry focus arrives after CLI completion. It is expected
        -- during this query; focus() establishes cancellation from that entry.
        if switchedRevision ~= workspaceRevision then return end
        if workspace == source.id or (destination and workspace ~= destination.id) then return end
        local target = History.find(windows, remembered[workspace])
        if not target then return end
        controller:selectGroup(workspace, target, target.is_floating)
    end)
end

function M.toggleAllFloating()
    focusIntent = focusIntent + 1
    enqueue(function()
        local revision, initial = workspaceRevision, focusedId()
        local windows, workspace = context()
        if revision ~= workspaceRevision or focusedId() ~= initial then return end
        local window = nativeFocused(windows)
        local wasFloating = window and window.is_floating == true
        if not window then wasFloating = (cache[workspace] or {}).floats_up == true end
        local controller = history or History.new(cache, save, focus, now, stackFloats, nativeFocused)
        controller:remember(workspace, window)
        local predicate = function(w) return (w.is_floating == true) ~= wasFloating end
        local target = controller:recentWindow(workspace, windows, predicate)
            or cachedWindow(windows, workspace,
                wasFloating and "last_tiled" or "last_floating", predicate)
        if not target then
            for _, candidate in ipairs(windows) do
                if predicate(candidate) then target = candidate end
            end
        end
        if not target then return end
        if not controller:selectGroup(workspace, target, not wasFloating) then return end
        -- Commit explicit group intent only after verified native focus.
        -- Generic focus events (including workspace entry) never change it.
        cache[workspace] = cache[workspace] or {}
        if cache[workspace].floats_up ~= (not wasFloating) then
            cache[workspace].floats_up = not wasFloating
            schedulePersist()
        end
    end)
end

-- Move the specific native window, never whichever one happens to have focus
-- when the CLI runs. Parking preserves the session and its running programs.
local returnTo = {}
local function summonWindow(target, resolve, uninterrupted, popupSize)
    local origin = focusedId()
    local here, stash
    local floatingPids = {}
    for _, workspace in ipairs(query("workspaces")) do
        if workspace.is_active then here = workspace end
        if workspace.name == "stash" then stash = workspace end
        for _, window in ipairs(workspace.windows) do
            if window.is_floating and window.window_server_id then
                floatingPids[window.window_server_id] = window.id.pid
            end
        end
    end
    assert(here and stash, "Reload Rift to enable the stash workspace")
    assert(here.id ~= stash.id, "Leave the stash workspace before summoning")
    if not uninterrupted() or focusedId() ~= origin then return end
    local previous = nativeFocused(here.windows)
    local screen = hs.screen.mainScreen()
    local native, configure = resolve(target, run, sleep, uninterrupted, floatingPids)
    local id = assert(native:id(), "Rex window closed")
    local pid = native:application():pid()
    if not uninterrupted() then return end
    if native:isMinimized() then native:unminimize(); sleep(0.2) end

    -- AX registration and floating-state changes can precede Rift's snapshot.
    local function locate(waitForFloat)
        local deadline = now() + 1
        repeat
            for _, workspace in ipairs(query("workspaces")) do
                for _, window in ipairs(workspace.windows) do
                    if window.window_server_id == id and window.id.pid == pid
                        and (not waitForFloat or window.is_floating) then
                        -- Only a newly created window may be converted from tiled to floating.
                        assert(configure or window.is_floating, "Rex window is no longer floating")
                        return window, workspace
                    end
                end
            end
            sleep(0.02)
        until not uninterrupted() or now() >= deadline
        if waitForFloat then error("Rift did not float Rex window " .. id, 0) end
        error("Rift cannot find Rex window " .. id, 0)
    end
    local window, source = locate()
    if not uninterrupted() then return end
    local function move(to)
        cli({ "execute", "workspace", "move-window", tostring(to.index), tostring(window.id.idx) })
    end
    if origin == id and source.id == here.id and window.is_floating then
        if focusedId() ~= id then return end
        move(stash)
        local back = returnTo[target]
        returnTo[target] = nil
        if back and uninterrupted() then focus(back, nil, here.id, uninterrupted) end
        return
    end
    if origin ~= id and not popupSize then returnTo[target] = previous end
    if source.id ~= here.id then
        move(here)
        window, source = locate()
        assert(window and source.id == here.id, "Cannot bring the Rex window here")
    end
    -- toggle-float is focus-only. Focus can drift while Rift lays out a new
    -- window, so reacquire that ID and wait for macOS and Rift to agree.
    local function ensureFocus()
        local deadline = now() + 1
        while uninterrupted() and source.id == here.id and source.is_active do
            if focusedId() == id and window.is_focused then return true end
            if now() >= deadline then error("Rift did not focus Rex window " .. id, 0) end
            if focusedId() ~= id then native:focus() end
            sleep(0.02)
            window, source = locate()
        end
        return false
    end
    if not ensureFocus() then return end
    if not window.is_floating then
        cli({ "execute", "window", "toggle-float" })
        window, source = locate(true)
    end
    if not uninterrupted() then return end
    local frame = screen:frame()
    local w = popupSize and math.min(popupSize.w, frame.w) or 0.8 * frame.w
    local h = popupSize and math.min(popupSize.h, frame.h) or 0.85 * frame.h
    if popupSize then
        -- Rex enforces a minimum height. Center the actual frame it accepted.
        native:setSize({ w = w, h = h }, 0)
        local actual = native:frame()
        w, h = actual.w, actual.h
    end
    native:setFrame({ x = frame.x + (frame.w - w) / 2, y = frame.y + (frame.h - h) / 2,
        w = w, h = h }, 0)
    if configure then configure(ensureFocus) end
    return native
end

function M.summon(target, resolve, popupSize, finished)
    focusIntent = focusIntent + 1
    enqueue(function()
        local guard, uninterrupted = watchInput()
        if not guard then
            if finished then finished("Cannot monitor input") end
            return
        end
        local ok, result = pcall(summonWindow, target, resolve, uninterrupted, popupSize)
        stopWatchingInput(guard)
        if finished then
            if ok then finished(nil, result) else finished(result) end
        elseif not ok then
            log.e(tostring(result))
            hs.alert.show("Cannot summon " .. target .. ": " .. tostring(result):sub(1, 100))
        end
    end)
end

-- Unlike a summon toggle, completing an edit must never bring a window back
-- or move whichever other window happens to be focused.
function M.parkPopup(native, stillEditor, finished)
    enqueue(function()
        local _, err = pcall(function()
            local workspaces = query("workspaces")
            if not stillEditor() then return end
            local id, pid = native:id(), native:application():pid()
            local stash, target
            for _, workspace in ipairs(workspaces) do
                if workspace.name == "stash" then stash = workspace.index end
                for _, window in ipairs(workspace.windows) do
                    if window.window_server_id == id and window.id.pid == pid and window.is_floating then
                        if workspace.name == "stash" then return end
                        target = window.id.idx
                    end
                end
            end
            assert(stash and target, "Cannot locate floating editor or stash")
            cli({ "execute", "workspace", "move-window", tostring(stash), tostring(target) })
        end)
        finished(err)
    end)
end

function M.toggleFinder()
    focusIntent = focusIntent + 1
    enqueue(function()
        local windows, workspace = context()
        local window = nativeFocused(windows)
        local function nonFinder(w) return w.bundle_id ~= "com.apple.finder" end
        if window and not nonFinder(window) then
            local target = cachedWindow(windows, workspace, "last_non_finder", nonFinder)
            if not target then
                for _, candidate in ipairs(windows) do
                    if nonFinder(candidate) then target = candidate; break end
                end
            end
            if target then focus(target, nil, workspace) end
            return
        end
        if window then save(workspace, "last_non_finder", window) end
        local found = false
        for _, candidate in ipairs(windows) do
            if not nonFinder(candidate) then
                found = true
                -- One closed Finder window must not prevent visiting the remaining ones.
                local ok, focused, reason = pcall(focus, candidate, nil, workspace)
                -- A vanished member is skippable; new focus/workspace intent is not.
                if ok and not focused and reason ~= "unavailable" then return end
                if ok and focused and not candidate.is_floating then
                    pcall(cli, { "execute", "window", "toggle-float" })
                end
            end
        end
        if not found then
            run("/usr/bin/osascript", {
                "-e", 'tell application "Finder" to make new Finder window',
                "-e", 'tell application "Finder" to activate',
            }, false, false) -- First-run Automation consent must not be killed by the CLI timeout.
        end
    end)
end

function M.layoutPreserveFocus(operation)
    focusIntent = focusIntent + 1
    assert(operation == "toggle-stack" or operation == "toggle-orientation", "Unsupported layout operation")
    enqueue(function()
        local windows, workspace = context()
        local previous = nativeFocused(windows)
        cli({ "execute", "layout", operation })
        if not previous then return end
        sleep(0.05)
        local currentWindows, currentWorkspace = context()
        if currentWorkspace ~= workspace then return end
        local window = History.find(currentWindows, previous)
        if window then focus(window, nil, workspace) end
    end)
end

function M.toggleFloat()
    focusIntent = focusIntent + 1
    enqueue(function()
        cli({ "execute", "window", "toggle-float" })
    end)
end

local function pickerWorkspaces(skipSpace)
    local workspaces, spaces = {}, {}
    for _, display in ipairs(query("displays")) do
        local space = display.space
        if space and space ~= skipSpace and not spaces[space] then
            spaces[space] = true
            for _, workspace in ipairs(query("workspaces", space)) do
                workspace.display = display
                table.insert(workspaces, workspace)
            end
        end
    end
    return workspaces
end

local function pickerActive(workspaces)
    local active
    for _, workspace in ipairs(workspaces) do
        if workspace.is_focused then return workspace end
        if workspace.is_active and not active then active = workspace end
    end
    return active
end

local function pickerEligible(window, allWindows)
    return window and (not allWindows or not window.externally_managed)
end

local function requestPicker(allWindows, done)
    focusIntent = focusIntent + 1
    local intent, revision, token = focusIntent, workspaceRevision, generation
    local initial, initialApp = focusedId(), frontmostPid()
    enqueue(function()
        local ok, snapshot, reason = pcall(function()
            if not stream then return nil, "rift-not-connected" end
            local active = pickerActive(query("workspaces"))
            if not active and not allWindows then return nil, "no-active-workspace" end
            local workspaces
            if allWindows then
                local activeId = active and active.id
                workspaces, active = pickerWorkspaces(), nil
                for _, workspace in ipairs(workspaces) do
                    if workspace.id == activeId then active = workspace; break end
                end
                -- In per-display mode, different displays can have the same indices.
                table.sort(workspaces, function(a, b)
                    if a.index ~= b.index then return a.index < b.index end
                    return a.display.space < b.display.space
                end)
            end
            if intent ~= focusIntent then return nil, "new-focus-intent" end
            if revision ~= workspaceRevision then return nil, "workspace-changed-during-query" end
            if token ~= generation then return nil, "rift-reconnected-during-query" end
            if focusedId() ~= initial or frontmostPid() ~= initialApp then return nil, "focus-changed-during-query" end
            local entries, seen, icons = {}, {}, {}
            local function add(window, workspace)
                if not pickerEligible(window, allWindows) or seen[window.window_server_id] then return end
                local available = pcall(nativeWindow, window)
                if not available then return end
                seen[window.window_server_id] = true
                local bundle = window.bundle_id
                if bundle and icons[bundle] == nil then
                    icons[bundle] = hs.image.imageFromAppBundle(bundle) or false
                end
                table.insert(entries, { window = window, icon = icons[bundle] or nil,
                    workspaceName = allWindows and workspace.name or nil,
                    display = allWindows and workspace.display or nil })
            end
            local function addWorkspace(workspace, focused)
                add(focused, workspace)
                for _, record in ipairs(history and history.recent[workspace.id] or {}) do
                    add(History.find(workspace.windows, record.window), workspace)
                end
                for _, window in ipairs(workspace.windows) do add(window, workspace) end
            end
            local focused = active and nativeFocused(active.windows)
            if active then addWorkspace(active, focused) end
            if allWindows then
                for _, workspace in ipairs(workspaces) do
                    if workspace ~= active then addWorkspace(workspace, History.focused(workspace.windows)) end
                end
            end
            return { entries = entries, workspace = active and active.id, name = active and active.name,
                allWindows = allWindows, firstIsFocused = focused ~= nil and (not allWindows
                    or (#entries > 0 and entries[1].window == focused)),
                intent = intent, revision = revision, generation = token, initial = initial, initialApp = initialApp }
        end)
        done(ok and snapshot or nil, not ok and "snapshot-query-error" or reason)
        if not ok then error(snapshot) end
    end)
end

local function pickerMember(workspaces, window, allWindows, workspaceId, activeOnly)
    for _, workspace in ipairs(workspaces) do
        if (not workspaceId or workspace.id == workspaceId) and (not activeOnly or workspace.is_active) then
            local member = History.find(workspace.windows, window)
            if pickerEligible(member, allWindows) then return workspace, member end
        end
    end
end

local function selectPicker(entry, snapshot)
    if not running or not stream then return end
    local guard, inputValid = watchInput()
    if not guard then return end
    local revision = snapshot.revision
    local function currentIntent()
        return stream and inputValid() and snapshot.intent == focusIntent and snapshot.generation == generation
    end
    local function valid() return currentIntent() and revision == workspaceRevision end
    local function stillAtOrigin()
        return valid() and focusedId() == snapshot.initial and frontmostPid() == snapshot.initialApp
    end
    enqueue(function()
        local ok, err = pcall(function()
            if not stillAtOrigin() then return end
            local window, allWindows, display = entry.window, snapshot.allWindows, entry.display
            local space = display and display.space
            local workspaces = query("workspaces", space)
            local workspace, member = pickerMember(workspaces, window, allWindows,
                not allWindows and snapshot.workspace or nil, not allWindows)
            if allWindows and not member and stillAtOrigin() then
                -- Check the other displays only if the window left its original Space.
                workspaces = pickerWorkspaces(space)
                workspace, member = pickerMember(workspaces, window, allWindows)
                if workspace then
                    display = workspace.display
                    space = display.space
                end
            end
            if not member or not stillAtOrigin() then return end
            if not workspace.is_active then
                local destination = workspace.id
                local function onTargetDisplay(commandWorkspaces)
                    local active = pickerActive(commandWorkspaces)
                    if not active then return false end
                    if active.display_uuid then return active.display_uuid == display.uuid end
                    for _, candidate in ipairs(workspaces) do
                        if candidate.id == active.id and (not candidate.display or candidate.display == display) then
                            return true
                        end
                    end
                    return false
                end
                local commandWorkspaces = query("workspaces")
                if not stillAtOrigin() or not pcall(nativeWindow, member) then return end
                if not onTargetDisplay(commandWorkspaces) then
                    -- Workspace indices can be display-local. Confirm Rift's command context after focusing it.
                    cli({ "execute", "display", "focus", "--uuid", display.uuid })
                    if not currentIntent() then return end
                    commandWorkspaces = query("workspaces")
                    if not currentIntent() or not onTargetDisplay(commandWorkspaces) then return end
                end
                workspace, member = pickerMember(commandWorkspaces, window, allWindows, destination)
                if not member or not pcall(nativeWindow, member) then return end
                if not workspace.is_active then
                    cli({ "execute", "workspace", "switch", tostring(workspace.index) })
                    -- The active destination and fresh membership matter, not the number or timing of events.
                    local deadline = now() + 1
                    while currentIntent() do
                        local scoped = query("workspaces", space)
                        if not currentIntent() then return end
                        workspace, member = pickerMember(scoped, window, allWindows, destination)
                        if not member or workspace.is_active then break end
                        if now() >= deadline then return end
                        sleep(0.02)
                    end
                    if not currentIntent() or not member then return end
                end
                revision = workspaceRevision
            end
            local native
            if allWindows then
                local available
                available, native = pcall(nativeWindow, member)
                if not available then return end
            else
                native = nativeWindow(member)
            end
            if native:isMinimized() then native:unminimize() end
            if history then history:selectGroup(workspace.id, member, member.is_floating, valid, space) end
        end)
        stopWatchingInput(guard)
        if not ok then error(err) end
    end)
end

-- Display identity, resolution, and usable area (menu bar and Dock).
local function currentScreenLayout()
    local screens = {}
    for _, screen in ipairs(hs.screen.allScreens()) do
        table.insert(screens, screen:getUUID() .. " " .. screen:fullFrame().string .. " " .. screen:frame().string)
    end
    table.sort(screens)
    return table.concat(screens, "\n"), #screens == 1
end

function M.start()
    if running then return end
    indicator = Indicator.new()
    picker = Picker.new(requestPicker, selectPicker)
    running = true
    picker:start()
    -- The outline is optional. Its own helper or canvas can fail without
    -- disabling workspace navigation or the Rex summon queue.
    local ok, err = pcall(function()
        border = require("rift.border").new()
        border:start()
    end)
    if not ok then
        log.e("Border disabled: " .. tostring(err))
        if border then pcall(border.delete, border); border = nil end
    end
    focusWatch = NativeFocus.new(observeNativeFocus, restoreAfterClose, function()
        if border then border:geometryChanged() end
    end)
    focusWatch:schedule()
    local function displayChanged(reason)
        picker:cancel(reason)
        focusWatch:schedule()
        requestRecovery()
    end
    screenLayout, singleDisplay = currentScreenLayout()
    screenWatcher = hs.screen.watcher.new(function()
        local layout, isSingleDisplay = currentScreenLayout()
        if layout == screenLayout then
            log.i("Ignored screen notification without a layout change")
            return
        end
        screenLayout, singleDisplay = layout, isSingleDisplay
        centerTarget = nil
        if border then border:cancelPlacement() end
        displayChanged("screen-changed")
    end):start()
    spaceWatcher = hs.spaces.watcher.new(function()
        centerTarget = nil
        if border then border:cancelPlacement() end
        displayChanged("macos-space-changed")
    end):start()
    wakeWatcher = hs.caffeinate.watcher.new(function(event)
        if event == hs.caffeinate.watcher.systemDidWake
            or event == hs.caffeinate.watcher.screensDidWake then displayChanged("wake") end
    end):start()
    enqueue(checkServer)
    -- Mach subscriptions can outlive Rift. Keep a slow safety check, while
    -- stream/display events handle normal updates.
    heartbeat = hs.timer.doEvery(60, requestRecovery)
end

function M.stop()
    running = false
    if focusWatch then focusWatch:stop(); focusWatch = nil end
    if picker then picker:stop(); picker = nil end
    if border then border:delete(); border = nil end
    disconnect()
    if screenWatcher then screenWatcher:stop(); screenWatcher = nil end
    screenLayout = nil
    if spaceWatcher then spaceWatcher:stop(); spaceWatcher = nil end
    if wakeWatcher then wakeWatcher:stop(); wakeWatcher = nil end
    if indicator then indicator:delete(); indicator = nil end
    if heartbeat then heartbeat:stop(); heartbeat = nil end
    if recoveryTimer then recoveryTimer:stop(); recoveryTimer = nil end
    recoveryQueued = nil
    for timer in pairs(timers) do timer:stop() end
    for task, cleanup in pairs(tasks) do task:terminate(); cleanup() end
    jobs, tasks, timers = {}, {}, {}
    current, expiryQueued = nil, nil
    persist() -- Flush any coalesced history before shutdown/reload.
end

function M.status()
    return {
        running = running, connected = stream ~= nil, queued = #jobs,
        busy = current ~= nil, lastError = lastError,
        indicator = indicator and indicator:status(), picker = picker and picker:status(),
        border = border and border:status(),
    }
end

return M
