local canvas = require("hs.canvas")

local Overlay = {}
Overlay.__index = Overlay
local badgeHeight = 16
local badgeGap = 3

function Overlay.new(displays, color, ink)
    return setmetatable({ displays = displays, color = color, ink = ink, layers = {}, menuLayers = {} }, Overlay)
end

local function rectangle(frame, color, border)
    return {
        type = "rectangle", frame = frame, action = border and "stroke" or "fill",
        strokeColor = color, strokeWidth = border, fillColor = color,
        roundedRectRadii = { xRadius = 4, yRadius = 4 },
    }
end

local function badge(elements, frame, text, size, color, ink)
    elements[#elements + 1] = rectangle(frame, color)
    elements[#elements + 1] = {
        type = "text", text = text, textFont = "Menlo-Bold", textSize = size,
        textColor = ink, textAlignment = "center",
        frame = { x = frame.x + 2, y = frame.y + 2, w = frame.w - 4, h = frame.h - 2 },
    }
end

local function badgeFrame(x, y, frame, display, w, used)
    local right, bottom = display.w - w, display.h - badgeHeight
    local center = x + (frame.w - w) / 2
    local below, above = y + frame.h + badgeGap, y - badgeHeight - badgeGap
    local function at(px, py)
        return { x = math.max(0, math.min(px, right)), y = math.max(0, math.min(py, bottom)), w = w, h = badgeHeight }
    end
    local function fits(candidate)
        for _, previous in ipairs(used) do
            if candidate.x < previous.x + previous.w and candidate.x + w > previous.x
                and math.abs(candidate.y - previous.y) < badgeHeight then return false end
        end
        return true
    end
    -- Try both adjacent edges before moving away from the control.
    local step = math.min(8, w / 2)
    local stride = badgeHeight + badgeGap
    for _, offset in ipairs({ 0, stride }) do
        for _, dx in ipairs({ 0, -step, step, -w - badgeGap, w + badgeGap }) do
            for _, row in ipairs({ below + offset, above - offset }) do
                if row >= 0 and row <= bottom then
                    local candidate = at(center + dx, row)
                    if fits(candidate) then return candidate end
                end
            end
        end
    end
    return at(center, below <= bottom and below or above)
end

local function connector(layer, color, badge, x, y, frame)
    local below = badge.y >= y + frame.h
    local edge = below and y + frame.h or y
    local near = below and badge.y or badge.y + badge.h
    local mid = x + frame.w / 2
    if math.abs(near - edge) <= badgeGap and mid >= badge.x and mid <= badge.x + badge.w then return end
    if not below and near > y then return end -- A full-height target has no outside edge available.
    layer.outlines[#layer.outlines + 1] = {
        type = "segments", action = "stroke", strokeColor = color, strokeWidth = 1,
        coordinates = { { x = mid, y = edge }, { x = badge.x + badge.w / 2, y = near } },
    }
end

local function drawLayer(layers, index, display, elements, labels, level)
    for _, item in ipairs(labels) do elements[#elements + 1] = item end
    local layer = layers[index]
    if #elements > 0 then
        if not layer then
            layer = assert(canvas.new(display))
            layers[index] = layer
            layer:level(level):behaviorAsLabels({ "canJoinAllSpaces", "transient", "ignoresCycle" })
                :clickActivating(false):canvasMouseEvents(false, false, false, false)
        end
        layer:replaceElements(elements):show()
    elseif layer then
        layer:hide()
    end
end

function Overlay:draw(items, selected, prompt)
    local normal, menu, occupied = {}, {}, {}
    for i in ipairs(self.displays) do
        normal[i], menu[i], occupied[i] = { outlines = {}, labels = {} }, { outlines = {}, labels = {} }, {}
    end
    for i, item in ipairs(items) do
        local display = self.displays[item.display]
        local layer = (item.menuItem and menu or normal)[item.display]
        local frame = item.frame
        local x, y = frame.x - display.x, frame.y - display.y
        if item.outline or i == selected then
            local width = i == selected and 3 or 1.5
            if frame.w > width and frame.h > width then
                local visual = layer.outlines
                visual[#visual + 1] = rectangle({ x = x + width / 2, y = y + width / 2,
                    w = frame.w - width, h = frame.h - width }, self.color, width)
            end
        end
        if item.label then
            local w = math.min(display.w, 8 + #item.label * 7)
            local used = occupied[item.display]
            local placement = badgeFrame(x, y, frame, display, w, used)
            used[#used + 1] = placement
            connector(layer, self.color, placement, x, y, frame)
            badge(layer.labels, placement, item.label, 11, self.color, self.ink)
        end
    end
    if prompt and self.displays[prompt.display] then
        local display = self.displays[prompt.display]
        local w = math.min(display.w, math.max(180, 18 + #prompt.text * 8))
        badge(normal[prompt.display].labels, { x = (display.w - w) / 2, y = display.h - 64, w = w, h = 20 },
            prompt.text, 12, self.color, self.ink)
    end
    for i, display in ipairs(self.displays) do
        drawLayer(self.layers, i, display, normal[i].outlines, normal[i].labels, canvas.windowLevels.floating - 1)
        -- Elevate only menu-bar hints, not ordinary window overlays.
        drawLayer(self.menuLayers, i, display, menu[i].outlines, menu[i].labels, canvas.windowLevels.mainMenu + 1)
    end
end

function Overlay:delete()
    for _, layer in pairs(self.layers) do layer:delete() end
    for _, layer in pairs(self.menuLayers) do layer:delete() end
    self.layers, self.menuLayers = {}, {}
end

return Overlay
