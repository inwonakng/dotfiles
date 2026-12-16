require("hs.canvas")
require("hs.styledtext")
local Overlay = { blue = { hex = "#8ab4f8" } }

function Overlay.new(frame)
    local canvas = assert(hs.canvas.new(frame))
    canvas:level("overlay"):behaviorAsLabels({ "canJoinAllSpaces", "stationary" })
    return canvas
end

function Overlay.text(value, x, y, w, h, size, color, alignment)
    return {
        type = "text", text = value, textFont = ".AppleSystemUIFont", textSize = size,
        textColor = color or { white = 0.95 }, textAlignment = alignment or "left",
        textLineBreak = "truncateTail", frame = { x = x, y = y, w = w, h = h },
    }
end

function Overlay.pill(canvas, elements, label)
    local bounds = label.frame
    local insetX, insetY = 6, 2
    local styled = hs.styledtext.new(label.text, { font = { name = label.textFont, size = label.textSize } })
    local size = canvas:minimumTextSize(styled)
    local w = math.min(bounds.w, math.max(bounds.h, math.ceil(size.w) + insetX * 2))
    local x = bounds.x
    if label.textAlignment == "right" then
        x = x + bounds.w - w
    elseif label.textAlignment == "center" then
        x = x + (bounds.w - w) / 2
    end
    local radius = bounds.h / 2
    table.insert(elements, { type = "rectangle", action = "fill", fillColor = { white = 0.08, alpha = 0.9 },
        roundedRectRadii = { xRadius = radius, yRadius = radius },
        frame = { x = x, y = bounds.y, w = w, h = bounds.h } })
    label.frame = { x = x + insetX, y = bounds.y + insetY,
        w = w - insetX * 2, h = bounds.h - insetY * 2 }
    table.insert(elements, label)
    return w
end

-- The picker clips its previews between the card background and outline.
function Overlay.card(frame, selected, outline)
    local rect = { type = "rectangle", roundedRectRadii = { xRadius = 8, yRadius = 8 }, frame = frame }
    if outline then
        rect.action = "stroke"
        rect.strokeColor = selected and Overlay.blue or { white = 0.25 }
        rect.strokeWidth = selected and 2 or 1
    else
        rect.action = "fill"
        rect.fillColor = { white = selected and 0.22 or 0.13 }
    end
    return rect
end

local dismiss
function Overlay.notice(message)
    local screen = hs.screen.mainScreen():frame()
    local canvas = Overlay.new({ x = screen.x + (screen.w - 300) / 2, y = screen.y + 24, w = 300, h = 30 })
    local elements = {}
    Overlay.pill(canvas, elements, Overlay.text(message, 0, 0, 300, 28, 13, Overlay.blue, "center"))
    canvas:replaceElements(table.unpack(elements)):show()
    dismiss = hs.timer.doAfter(1.2, function() canvas:delete(); dismiss = nil end)
end

return Overlay
