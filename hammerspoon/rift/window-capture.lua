-- Client for window-capture.m. Requests are fire-and-forget; each result is
-- delivered as received(id, image or nil) on Hammerspoon's main thread.
require("hs.image")
require("hs.task")
local Capture = {}
Capture.__index = Capture
local script = debug.getinfo(1, "S").source:sub(2):match("^(.*/)") .. "window-capture.sh"
local log = hs.logger.new("rift-capture", "info")

function Capture.new(received)
    return setmetatable({ received = received }, Capture)
end

function Capture:send()
    if not self.ready or self.waiting or not self.wanted then return end
    -- hs.task can replace unwritten stdin. Wait for an acknowledgement before
    -- sending again; only the latest request matters, so older ones are dropped.
    self.task:setInput(self.wanted)
    self.wanted, self.waiting = nil, true
end

-- Replace the helper's queue with these windows; an empty list clears it.
-- Each preview covers a card `height` points tall and at least `minW` wide at
-- the given backing scale, never upscaling.
function Capture:request(ids, minW, height, scale)
    if #ids > 0 and not self.task then self:start() end
    if not self.task then return end
    self.wanted = ("%d %d %g %s\n"):format(minW, height, scale, table.concat(ids, " "))
    self:send()
end

function Capture:start()
    if self.task then return end
    local buffered = ""
    local task
    task = hs.task.new("/bin/sh", function(code, _, stderr)
        if self.task ~= task then return end
        self.task, self.ready, self.waiting, self.wanted = nil, nil, nil, nil
        log.w("Window capture helper exited (" .. code .. "): " .. stderr)
    end, function(_, stdout, stderr)
        if self.task ~= task then return false end
        if stderr and stderr ~= "" then log.w(stderr) end
        buffered = buffered .. (stdout or "")
        while true do
            local endOfLine = buffered:find("\n", 1, true)
            if not endOfLine then break end
            local line = buffered:sub(1, endOfLine - 1)
            buffered = buffered:sub(endOfLine + 1)
            local id, path = line:match("^done (%d+) (.+)$")
            if id then
                local image = hs.image.imageFromPath(path)
                os.remove(path)
                self.received(tonumber(id), image)
            elseif line:match("^failed %d+$") then
                self.received(tonumber(line:match("%d+")), nil)
            elseif line == "ack" then
                self.waiting = nil
                self:send()
            elseif line == "ready" then
                self.ready = true
                self:send()
            end
        end
        return true
    end, { script })
    self.task = task
    if not task or not task:start() then
        self.task = nil
        log.w("Cannot start window capture helper")
    end
end

function Capture:stop()
    if not self.task then return end
    local task = self.task
    self.task, self.ready, self.waiting, self.wanted = nil, nil, nil, nil
    task:terminate()
end

return Capture
