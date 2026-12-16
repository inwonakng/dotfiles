-- A workspace has a focus order and a strip of columns. The first tile in
-- focus order anchors the strip, even when several floats are above it.
local Bsp = require("wm.bsp")
local Workspace = {}
Workspace.__index = Workspace

function Workspace.new(name)
    return setmetatable({ name = name, mode = "scrolling", recent = {}, columns = {} }, Workspace)
end

function Workspace:setMode(mode)
    if mode == "bsp" and not self.bsp then self.bsp = Bsp.new(self.columns) end
    self.mode = mode
end

local function indexOf(list, value)
    for i, item in ipairs(list) do
        if item == value then return i end
    end
end

function Workspace:latest(floating)
    for _, item in ipairs(self.recent) do
        if item.floating == floating then return item end
    end
end

function Workspace:select(item)
    local index = assert(indexOf(self.recent, item))
    table.remove(self.recent, index)
    table.insert(self.recent, 1, item)
end

local function insertColumn(self, index, item, width)
    local column = { item, width = width or 0.8 }
    table.insert(self.columns, index, column)
    item.column = column
end

local function untile(self, item)
    local column = item.column
    table.remove(column, indexOf(column, item))
    if #column == 0 then table.remove(self.columns, indexOf(self.columns, column)) end
    item.column = nil
end

function Workspace:remove(item)
    table.remove(self.recent, indexOf(self.recent, item))
    if item.leaf then self.bsp:remove(item) end
    if item.column then untile(self, item) end
    item.workspace = nil
end

function Workspace:add(item, foreground)
    local width = item.column and item.column.width
    if item.workspace then item.workspace:remove(item) end
    item.workspace = self
    if not item.floating then
        local anchor = self:latest(false)
        local index = anchor and indexOf(self.columns, anchor.column) or 0
        insertColumn(self, index + 1, item, width)
        if self.bsp then self.bsp:add(item, anchor) end
    end
    table.insert(self.recent, foreground and 1 or #self.recent + 1, item)
end

function Workspace:toggleFloat(item)
    item.floating = not item.floating
    item.zoom = nil
    self:add(item, true)
end

function Workspace:neighbor(item, dx, dy, area)
    if item.floating then
        if dy ~= 0 then return self:latest(false) end
        local floats = {}
        for _, candidate in ipairs(self.recent) do
            if candidate.floating then table.insert(floats, candidate) end
        end
        table.sort(floats, function(a, b) return a.id < b.id end)
        if #floats == 1 then return self:latest(false) end
        return floats[(indexOf(floats, item) - 1 + dx) % #floats + 1]
    end
    if self.mode == "bsp" then return self.bsp:neighbor(item, dx, dy, area) end
    local row = indexOf(item.column, item)
    if dy ~= 0 then return item.column[row + dy] or self:latest(true) end
    local column = self.columns[indexOf(self.columns, item.column) + dx]
    if column then return column[math.min(row, #column)] end
end

function Workspace:move(item, dx, dy, area)
    local column = item.column
    if not column then return end
    if self.mode == "bsp" then return self.bsp:move(item, dx, dy, area) end
    if dx == 0 then
        local row = indexOf(column, item)
        if column[row + dy] then column[row], column[row + dy] = column[row + dy], item end
    else
        local i = indexOf(self.columns, column)
        if #column > 1 then
            untile(self, item)
            insertColumn(self, dx < 0 and i or i + 1, item)
        elseif self.columns[i + dx] then
            self.columns[i], self.columns[i + dx] = self.columns[i + dx], column
        end
    end
end

function Workspace:join(item, dx, dy, area)
    if not item.column then return end
    if self.mode == "bsp" then return self.bsp:move(item, dx, dy, area, true) end
    if dx == 0 then return end
    local column = self.columns[indexOf(self.columns, item.column) + dx]
    if not column then return end
    untile(self, item)
    table.insert(column, item)
    item.column = column
end

function Workspace:frames(area)
    local frames, anchor = {}, self:latest(false)
    if not anchor then return frames end
    if anchor.zoom then frames[anchor] = area; return frames end
    if self.mode == "bsp" then return self.bsp:frames(area) end
    local gap, x = 5, 0
    local function width(column) return math.floor(area.w * column.width) end
    for _, column in ipairs(self.columns) do
        if column == anchor.column then break end
        x = x - width(column) - gap
    end
    x = x + area.x + math.floor((area.w - width(anchor.column)) / 2)
    for _, column in ipairs(self.columns) do
        local w = width(column)
        if x + w > area.x and x < area.x + area.w then
            local step = (area.h + gap) / #column
            for row, item in ipairs(column) do
                local y = math.floor((row - 1) * step)
                frames[item] = { x = x, y = area.y + y, w = w, h = math.floor(row * step) - y - gap }
            end
        end
        x = x + w + gap
    end
    return frames
end

return Workspace
