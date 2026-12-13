local Servers = { hosts = {} }
local rex = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
local script = os.getenv("HOME") .. "/.config/rex/picker.lua"
local log = hs.logger.new("rex-picker")
local retryMin, retryMax = 1, 30

-- A task callback can split a JSON line or deliver several at once.
local function stream(host, mode, receive, finished)
    local args = { "--autostart=false", "do", script }
    if host.remote then table.insert(args, "--server=" .. host.label) end
    if mode == "select" then
        table.insert(args, "--client=" .. host.client)
        table.insert(args, "select=true")
    else
        table.insert(args, "--all")
        if not host.remote then table.insert(args, "discover=true") end
    end
    local pending = ""
    local function read(task, stdout, stderr)
        if not task or host.stopped then return false end
        if stderr:find("Error:") then log.e(stderr) end
        pending = pending .. stdout
        while true do
            local newline = pending:find("\n", 1, true)
            if not newline then break end
            local line = pending:sub(1, newline - 1)
            pending = pending:sub(newline + 1)
            receive(hs.json.decode(line))
        end
        return true
    end
    return hs.task.new(rex, finished, read, args):start()
end

-- hs.alert sizes itself to the longest line, including Rex's full error text.
local function showError(message)
    log.e(message)
    message = message:gsub("^session%.close_window:%s*", "Could not close tab:\n")
    message = message:gsub("^session%.destroy:%s*", "Could not close session:\n")
    local lines = {}
    for line in message:gmatch("[^\n]+") do
        local part = line
        while #lines < 4 and utf8.len(part) > 48 do
            local prefix = part:sub(1, utf8.offset(part, 49) - 1)
            local split = prefix:match("^.*%s()") or #prefix + 1
            table.insert(lines, part:sub(1, split - 1))
            part = part:sub(split)
        end
        table.insert(lines, part)
        if #lines > 4 then break end
    end
    local summary = table.concat(lines, "\n", 1, math.min(4, #lines))
    if #lines > 4 then summary = summary .. "\nSee Hammerspoon Console for details" end
    hs.alert.show(summary, { textSize = 16 }, 5)
end

local function writer(host)
    return stream(host, "select", function(reply)
        host.waiting = false
        if reply.error then showError(reply.error) end
    end, function()
        host.writer = nil
        if host.waiting then
            host.waiting = false
            hs.alert.show("Cannot reach Rex on " .. host.label)
        end
    end)
end

local function connect(host)
    if host.retry then host.retry:stop(); host.retry = nil end
    if host.client and not host.writer then host.writer = writer(host) end
    if host.reader then return end
    host.reader = stream(host, "watch", function(message)
        host.live, host.delay = true, nil
        if message.client then
            host.label, host.client = message.client, message.client
            host.writer = writer(host)
            for _, name in ipairs(message.hosts) do
                local other = { id = name, label = name, client = message.client, remote = true }
                table.insert(Servers.hosts, other)
                connect(other)
            end
        else
            host.children = message.sessions
        end
        Servers.changed()
    end, function()
        if host.writer and not host.stopped then host.writer:closeInput() end
        host.reader, host.live = nil, false
        if host.stopped then return end
        if not host.remote and host == Servers.hosts[1] then
            Servers.stop()
        else
            -- Keep the last tree visible and reconnect in the background.
            host.delay = math.min((host.delay or retryMin / 2) * 2, retryMax)
            host.retry = hs.timer.doAfter(host.delay, function()
                host.retry = nil
                if not host.stopped then connect(host) end
            end)
        end
        Servers.changed()
    end)
end

-- nil once the current connection has published, else why the tree is stale.
function Servers.status(host)
    if host.live then return nil end
    return host.reader and "loading" or "offline"
end

function Servers.start(changed)
    Servers.changed = changed
    if #Servers.hosts == 0 then Servers.hosts[1] = { id = "local", label = "local" } end
    for _, host in ipairs(Servers.hosts) do connect(host) end
end

local function send(host, target)
    if not host.writer then
        hs.alert.show("Cannot reach Rex on " .. host.label)
        return false
    end
    host.waiting = true
    host.writer:setInput(hs.json.encode(target) .. "\n")
    return true
end

function Servers.select(row)
    send(row.host, row.target)
end

function Servers.closeTarget(row)
    if not row.host.live then return false end
    if row.kind == "session" then
        return send(row.host, { close_session = true, session_id = row.target.session_id, revision = row.revision })
    elseif row.kind == "tab" then
        return send(row.host, { close_tab = true, session_id = row.target.session_id, window_id = row.target.window_id })
    end
    return false
end

function Servers.stop()
    for _, host in ipairs(Servers.hosts) do
        host.stopped = true
        if host.retry then host.retry:stop() end
        if host.reader then host.reader:terminate() end
        if host.writer then host.writer:closeInput() end
    end
    Servers.hosts = {}
end

return Servers
