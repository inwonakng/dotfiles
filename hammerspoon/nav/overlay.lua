local canvas = require("hs.canvas")

local Overlay = {}
Overlay.__index = Overlay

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

local function badge(elements, x, y, w, text, color, ink)
    elements[#elements + 1] = rectangle({ x = x, y = y, w = w, h = 20 }, color)
    elements[#elements + 1] = {
        type = "text", text = text, textFont = "Menlo-Bold", textSize = 12,
        textColor = ink, textAlignment = "center",
        frame = { x = x + 2, y = y + 2, w = w - 4, h = 18 },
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
            local w = 12 + #item.label * 8
            x, y = math.min(x, display.w - w), math.min(y, display.h - 20)
            local used = occupied[item.display]
            -- Nudge overlapping badges instead of hiding controls with nearby origins.
            for _ = 1, 12 do
                local collision = false
                for _, previous in ipairs(used) do
                    if x < previous.x + previous.w and x + w > previous.x and math.abs(y - previous.y) < 20 then
                        collision = true
                        break
                    end
                end
                if not collision then break end
                if x + w + 3 <= display.w - w then x = x + w + 3
                else x, y = math.min(frame.x - display.x, display.w - w), math.min(y + 21, display.h - 20) end
            end
            used[#used + 1] = { x = x, y = y, w = w }
            badge(layer.labels, x, y, w, item.label, self.color, self.ink)
        end
    end
    if prompt and self.displays[prompt.display] then
        local display = self.displays[prompt.display]
        local w = math.min(display.w, math.max(180, 18 + #prompt.text * 8))
        badge(normal[prompt.display].labels, (display.w - w) / 2, display.h - 64, w, prompt.text, self.color, self.ink)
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
