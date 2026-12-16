-- A workspace has a focus order and a strip of columns. The first tile in
-- focus order anchors the strip, even when several floats are above it.
local Bsp = require("wm.bsp")
local config = require("wm.config")
local Workspace = {}
Workspace.__index = Workspace

function Workspace.new(name)
    local options = config.workspaces.overrides[name] or {}
    local scrolling = config.layout.scrolling
    local width = options.width or scrolling.width
    assert(width >= scrolling.minWidth and width <= scrolling.maxWidth, "Invalid width for workspace " .. name)
    local space = setmetatable({ name = name, defaultWidth = width, recent = {}, columns = {} }, Workspace)
    local mode = options.layout or config.layout.default
    assert(mode == "scrolling" or mode == "bsp", "Invalid layout for workspace " .. name)
    space:setMode(mode)
    return space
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

-- Keep the complete order for restoration. Navigate and lay out only the
-- live subset without detaching hidden or minimized windows from their slots.
function Workspace:available(list)
    local result = {}
    for _, item in ipairs(list or self.recent) do
        if not item.inactive then table.insert(result, item) end
    end
    return result
end

function Workspace:latest(floating)
    for _, item in ipairs(self.recent) do
        if not item.inactive and (floating == nil or item.floating == floating) then return item end
    end
end

function Workspace:select(item)
    local index = assert(indexOf(self.recent, item))
    table.remove(self.recent, index)
    table.insert(self.recent, 1, item)
end

local function insertColumn(self, index, item, width)
    local column = { item, width = width or self.defaultWidth }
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

local function adjacent(self, column, dx)
    local index = indexOf(self.columns, column) + dx
    while self.columns[index] do
        local candidate = self.columns[index]
        if #self:available(candidate) > 0 then return candidate, index end
        index = index + dx
    end
end

function Workspace:neighbor(item, dx, dy, area)
    if item.floating then
        if dy ~= 0 then return self:latest(false) end
        local floats = {}
        for _, candidate in ipairs(self:available()) do
            if candidate.floating then table.insert(floats, candidate) end
        end
        table.sort(floats, function(a, b) return a.id < b.id end)
        if #floats == 1 then return self:latest(false) end
        return floats[(indexOf(floats, item) - 1 + dx) % #floats + 1]
    end
    if self.mode == "bsp" then return self.bsp:neighbor(item, dx, dy, area) end
    local rows = self:available(item.column)
    local row = indexOf(rows, item)
    if dy ~= 0 then return rows[row + dy] or self:latest(true) end
    local column = adjacent(self, item.column, dx)
    if not column then return end
    local others = self:available(column)
    return others[math.min(row, #others)]
end

-- Focus, move, join and extract don't always have the same destinations.
function Workspace:directions(item, dx, dy, area)
    local other = self:neighbor(item, dx, dy, area)
    local actions = { focus = other ~= nil }
    if not item.column then return actions end
    if self.mode == "bsp" then
        actions.move = other ~= nil or Bsp.canStepOut(item, dx)
        actions.join = other ~= nil
        actions.extract = self.bsp:canExtract(item, dx, dy)
    else
        actions.move = (other and not other.floating) or (dx ~= 0 and #item.column > 1)
        actions.join = dx ~= 0 and other ~= nil
    end
    return actions
end

function Workspace:move(item, dx, dy, area)
    local column = item.column
    if not column then return end
    if self.mode == "bsp" then return self.bsp:move(item, dx, dy, area) end
    if dx == 0 then
        local other = self:neighbor(item, dx, dy)
        if not other or other.floating then return end
        local row, target = indexOf(column, item), indexOf(column, other)
        column[row], column[target] = other, item
    else
        local i = indexOf(self.columns, column)
        if #column > 1 then
            untile(self, item)
            insertColumn(self, dx < 0 and i or i + 1, item)
        else
            local other, target = adjacent(self, column, dx)
            if other then self.columns[i], self.columns[target] = other, column end
        end
    end
end

function Workspace:join(item, dx, dy, area)
    if not item.column then return end
    if self.mode == "bsp" then return self.bsp:join(item, dx, dy, area) end
    if dx == 0 then return end
    local column = adjacent(self, item.column, dx)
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
    local gap = config.layout.gap
    local visible, offset, x = {}, 0, 0
    for _, column in ipairs(self.columns) do
        local rows = self:available(column)
        if #rows > 0 then
            -- Keep the preferred width for future resizes. A stack only shrinks
            -- as far as its widest visible row allows.
            local preferred = math.floor(area.w * column.width)
            local step = (area.h + gap) / #rows
            rows.width = 0
            for row, item in ipairs(rows) do
                local y = math.floor((row - 1) * step)
                local h = math.floor(row * step) - y - gap
                local fit = item.scrollFit
                local w = preferred
                if fit and (fit.target.w ~= preferred or fit.target.h ~= h) then
                    item.scrollFit, fit = nil, nil
                end
                if fit then
                    w = fit.size.w
                    y = y + math.floor((h - fit.size.h) / 2)
                    h = fit.size.h
                end
                rows.width = math.max(rows.width, w)
                rows[row] = { item = item, y = area.y + y, w = w, h = h }
            end
            if column == anchor.column then x = area.x + math.floor((area.w - rows.width) / 2) - offset end
            offset = offset + rows.width + gap
            table.insert(visible, rows)
        end
    end
    for _, column in ipairs(visible) do
        local w = column.width
        if x + w > area.x and x < area.x + area.w then
            for _, row in ipairs(column) do
                local left = x + math.floor((w - row.w) / 2)
                if x < area.x then left = x + w - row.w
                elseif x + w > area.x + area.w then left = x end
                frames[row.item] = { x = left, y = row.y, w = row.w, h = row.h }
            end
        end
        x = x + w + gap
    end
    return frames
end

return Workspace
