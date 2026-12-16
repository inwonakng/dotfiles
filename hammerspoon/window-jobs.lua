-- Serialized nonblocking subprocesses shared by the two window controllers.
require("hs.task")
require("hs.timer")
local M = {}
local log, running, current, pump, onError
local jobs, tasks, timers = {}, {}, {}

function M.start(logger, report)
    log, onError, running = logger, report, true
end

local function resume(thread, ...)
    if not running or current ~= thread then return end
    local ok, err = coroutine.resume(thread, ...)
    if not ok then
        log.e(tostring(err))
        if onError then onError(tostring(err)) end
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

function M.enqueue(fn)
    if not running then return end
    table.insert(jobs, fn)
    pump()
end

-- Await child processes without blocking Hammerspoon's UI/IPC thread.
function M.run(path, args, allowFailure, timeout)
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
        "window-task", outputFile, errorFile, path }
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

function M.sleep(seconds)
    local thread = coroutine.running()
    local timer
    timer = hs.timer.doAfter(seconds, function()
        timers[timer] = nil
        resume(thread)
    end)
    timers[timer] = true
    coroutine.yield()
end

function M.stop()
    running = false
    for timer in pairs(timers) do timer:stop() end
    for task, cleanup in pairs(tasks) do task:terminate(); cleanup() end
    jobs, tasks, timers = {}, {}, {}
    current = nil
end

function M.queued() return #jobs end
function M.busy() return current ~= nil end

return M
