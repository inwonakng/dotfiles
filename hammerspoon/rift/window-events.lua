require("hs.task")
local Events = {}
Events.__index = Events
local script = debug.getinfo(1, "S").source:sub(2):match("^(.*/)") .. "window-events.sh"
local log = hs.logger.new("rift-frames", "info")

function Events.new(changed)
    return setmetatable({ changed = changed, frames = {}, first = 0, second = 0 }, Events)
end

function Events:send()
    if not self.ready or self.waiting then return end
    local command = string.format("%d %d\n", self.first, self.second)
    if command == self.sent then return end
    -- hs.task can replace unwritten stdin. Wait for an acknowledgement before
    -- sending again; intermediate subscriptions are deliberately dropped.
    self.sent, self.waiting = command, true
    self.task:setInput(command)
end

function Events:watch(first, second)
    first, second = first or 0, second or 0
    if first == second then second = 0 end
    if self.first == first and self.second == second then return end
    self.first, self.second = first, second
    for id in pairs(self.frames) do
        if id ~= first and id ~= second then self.frames[id] = nil end
    end
    self:send()
end

function Events:start()
    local buffered = ""
    self.task = assert(hs.task.new("/bin/sh", function(code, _, stderr)
        if not self.task then return end
        self.task, self.ready, self.waiting, self.sent = nil, nil, nil, nil
        self.frames = {}
        log.w("WindowServer watcher exited (" .. code .. "): " .. stderr)
        self.changed(nil)
    end, function(task, stdout)
        if not task or not self.task then return false end
        buffered = buffered .. stdout
        while true do
            local endOfLine = buffered:find("\n", 1, true)
            if not endOfLine then break end
            local line = buffered:sub(1, endOfLine - 1)
            buffered = buffered:sub(endOfLine + 1)
            if line == "ready" then
                self.ready = true
                self:send()
                self.changed(nil)
            elseif line == "watched" then
                self.waiting = nil
                self:send()
            else
                local id, x, y, w, h = line:match("^frame (%d+) (%S+) (%S+) (%S+) (%S+)$")
                id = tonumber(id or line:match("^gone (%d+)$"))
                if id and (id == self.first or id == self.second) then
                    self.frames[id] = x and { x = tonumber(x), y = tonumber(y), w = tonumber(w), h = tonumber(h) } or nil
                    self.changed(id)
                end
            end
        end
        return true
    end, { script }))
    if not self.task:start() then
        self.task = nil
        log.w("Cannot start WindowServer watcher")
    end
end

function Events:stop()
    if not self.task then return end
    local task = self.task
    self.task, self.ready = nil, nil
    task:terminate()
end

return Events
