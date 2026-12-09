local application = require("hs.application")
local ax = require("hs.axuielement")
local screen = require("hs.screen")
local window = require("hs.window")

local M = {}

local electronApps = {
    ["md.obsidian"] = true,
    ["com.tinyspeck.slackmacgap"] = true,
    ["com.microsoft.VSCode"] = true,
    ["com.microsoft.VSCodeInsiders"] = true,
}

function M.enableWebAccessibility(app, appAX)
    local id = app:bundleID() or ""
    if electronApps[id] or id:match("^com%.google%.Chrome") then
        if appAX:attributeValue("AXManualAccessibility") ~= true then
            -- Unlike AXEnhancedUserInterface, this does not change window movement.
            appAX:setAttributeValue("AXManualAccessibility", true)
        end
    end
end

function M.focus()
    local app = application.frontmostApplication()
    if not app then return end
    local focused = window.focusedWindow()
    if focused and focused:pid() ~= app:pid() then focused = nil end
    return app, focused
end

function M.displays()
    local displays = {}
    for _, item in ipairs(screen.allScreens()) do
        displays[#displays + 1] = item:fullFrame()
    end
    return displays
end

function M.intersection(a, b)
    local x, y = math.max(a.x, b.x), math.max(a.y, b.y)
    local w = math.min(a.x + a.w, b.x + b.w) - x
    local h = math.min(a.y + a.h, b.y + b.h) - y
    if w > 0 and h > 0 then return { x = x, y = y, w = w, h = h } end
end

function M.visible(frame, displays)
    local best, display, area = nil, nil, 0
    for i, bounds in ipairs(displays) do
        local part = M.intersection(frame, bounds)
        if part and part.w * part.h > area then
            best, display, area = part, i, part.w * part.h
        end
    end
    return best, display
end

function M.frame(element)
    -- AXFrame is one round trip on the apps that expose it; allAttributeValues
    -- also fetches expensive unrelated attributes (children, text, etc.).
    local frame = element:attributeValue("AXFrame")
    if frame then return frame end
    local position = element:attributeValue("AXPosition")
    local size = position and element:attributeValue("AXSize")
    if size then return { x = position.x, y = position.y, w = size.w, h = size.h } end
end

local function children(element, role)
    if role == "AXTable" or role == "AXOutline" then
        local rows = element:attributeValue("AXVisibleRows")
        if rows then return rows end
    end
    return element:attributeValue("AXVisibleChildren") or element:attributeValue("AXChildren") or {}
end

function M.walk(context, visit, checkpoint)
    if not context.window then return end
    local root = ax.windowElement(context.window)
    local function walk(element, inherited)
        checkpoint()
        local role = element:attributeValue("AXRole")
        if not role then return end
        local frame = M.frame(element)
        local clip = inherited
        if frame then
            clip = M.intersection(inherited, frame)
            if not clip then return end
        end
        local visible, display = M.visible(clip, context.displays)
        if not visible then return end
        local descend = visit(element, role, visible, display, clip, frame ~= nil)
        if descend == "stop" then return true end
        if descend == false then return end
        for _, child in ipairs(children(element, role)) do
            if walk(child, clip) then return true end
        end
    end
    walk(root, context.window:frame())
end

return M
