local ax = require("hs.axuielement")
local eventtap = require("hs.eventtap")
local hotkey = require("hs.hotkey")
local mouse = require("hs.mouse")
local styledtext = require("hs.styledtext")
local AX = require("nav.ax")
local Overlay = require("nav.overlay")
local Session = require("nav.session")
local Safari = require("nav.safari")

local M = {}
local session, hintKey, searchKey
local alphabet = "asdfjklghqwertuiopzxcvbnm"
local hintLimit = 400
local color = { red = 1, green = 0.83, blue = 0.37, alpha = 1 }
local ink = { white = 0.10, alpha = 1 }
local roles = {
    AXButton = true, AXLink = true, AXTextField = true, AXTextArea = true, AXSearchField = true,
    AXCheckBox = true, AXRadioButton = true, AXPopUpButton = true, AXMenuButton = true,
    AXMenuBarItem = true, AXMenuItem = true, AXMenuItemButton = true, AXComboBox = true,
    AXRow = true, AXTab = true, AXDisclosureTriangle = true, AXSlider = true,
    AXIncrementor = true, AXSwitch = true,
}
local textAttributes = { "AXTitle", "AXDescription", "AXValue", "AXPlaceholderValue", "AXHelp" }
local windowButtons = { "AXCloseButton", "AXMinimizeButton", "AXZoomButton" }
local predicate = "AXUIElementsForSearchPredicate"
local webKeys = {
    "AXButtonSearchKey", "AXCheckBoxSearchKey", "AXControlSearchKey", "AXGraphicSearchKey",
    "AXLinkSearchKey", "AXRadioGroupSearchKey", "AXTextFieldSearchKey",
}

local function lower(text)
    if not text:find("[\128-\255]") then return text:lower() end
    return styledtext.new(text):lower():getString()
end

local function accessibleText(element)
    local parts = {}
    for _, attribute in ipairs(textAttributes) do
        local value = element:attributeValue(attribute)
        if type(value) == "string" or type(value) == "number" then parts[#parts + 1] = value end
    end
    return lower(table.concat(parts, "\n"))
end

local function actionable(element, role)
    if roles[role] then return true end
    for _, action in ipairs(element:actionNames() or {}) do
        if action == "AXPress" then return true end
    end
    return false
end

local function webResults(element, checkpoint)
    local supported = false
    for _, attribute in ipairs(element:parameterizedAttributeNames() or {}) do
        if attribute == predicate then supported = true; break end
    end
    if not supported then return end
    local parameters = { AXDirection = "AXDirectionNext", AXImmediateDescendantsOnly = false,
        AXResultsLimit = -1, AXVisibleOnly = true, AXSearchKey = webKeys }
    checkpoint()
    local result = element:parameterizedAttributeValue(predicate, parameters)
    if result and #result > 0 then return result end
    -- Some Chromium versions only accept a single key per request.
    local combined = {}
    for _, key in ipairs(webKeys) do
        checkpoint()
        parameters.AXSearchKey = key
        for _, match in ipairs(element:parameterizedAttributeValue(predicate, parameters) or {}) do
            combined[#combined + 1] = match
        end
    end
    if #combined > 0 then return combined end
    -- An empty/failed predicate shouldn't prevent exposing the ordinary AX tree.
end

local function clipWebParents(web, viewport, checkpoint)
    local cache = {}
    local function clip(parent, depth)
        if not parent or parent == web or depth == 64 then return viewport end
        for _, entry in ipairs(cache) do
            if parent == entry.element then return entry.frame end
        end
        checkpoint()
        local frame = AX.frame(parent)
        -- Stop beyond the web root, including providers that omit AXParent.
        local ancestor = parent:attributeValue("AXParent")
        local result = clip(ancestor, depth + 1)
        if result and frame then result = AX.intersection(frame, result) end
        table.insert(cache, 1, { element = parent, frame = result })
        if #cache > 24 then cache[#cache] = nil end
        return result
    end
    return function(parent) return clip(parent, 0) end
end

function M.scan(context, search, checkpoint)
    local targets, seen = {}, {}
    local function add(element, frame, display, menuItem)
        local key = ("%.1f:%.1f:%.1f:%.1f"):format(frame.x, frame.y, frame.w, frame.h)
        if seen[key] or element:attributeValue("AXEnabled") == false then return end
        seen[key] = true
        targets[#targets + 1] = { frame = frame, display = display,
            text = search and accessibleText(element) or nil, outline = search, menuItem = menuItem }
    end
    local menu = context.appAX:attributeValue("AXMenuBar")
    for _, element in ipairs(menu and menu:attributeValue("AXChildren") or {}) do
        checkpoint()
        local frame = AX.frame(element)
        local visible, display
        if frame then visible, display = AX.visible(frame, context.displays) end
        if visible then add(element, visible, display, true) end
        if #targets >= hintLimit then return targets end
    end
    if context.window then
        local window = ax.windowElement(context.window)
        local bounds = context.window:frame()
        -- Some apps expose standard window buttons by attribute but omit them from the child tree.
        for _, attribute in ipairs(windowButtons) do
            checkpoint()
            local button = window:attributeValue(attribute)
            if not button and attribute == "AXZoomButton" then button = window:attributeValue("AXFullScreenButton") end
            local frame = button and AX.frame(button)
            local part = frame and AX.intersection(frame, bounds)
            if part then
                local visible, display = AX.visible(part, context.displays)
                if visible then add(button, visible, display) end
            end
            if #targets >= hintLimit then return targets end
        end
    end
    local webViewport
    AX.walk(context, function(element, role, frame, display, viewport, hasFrame)
        if hasFrame and actionable(element, role) then add(element, frame, display) end
        if #targets >= hintLimit then return "stop" end
        if role ~= "AXWebArea" then return end
        webViewport = webViewport or viewport
        local results = webResults(element, checkpoint)
        if not results then return end
        local parentClip = clipWebParents(element, viewport, checkpoint)
        for _, match in ipairs(results) do
            checkpoint()
            local matchRole = match:attributeValue("AXRole")
            if actionable(match, matchRole) then
                local matchFrame = AX.frame(match)
                local parents = matchFrame and parentClip(match:attributeValue("AXParent"))
                local part = parents and AX.intersection(matchFrame, parents)
                if part then
                    local visible, matchDisplay = AX.visible(part, context.displays)
                    if visible then add(match, visible, matchDisplay) end
                end
                if #targets >= hintLimit then return "stop" end
            end
        end
        return false -- The predicate already found the visible controls in this subtree.
    end, checkpoint)
    return targets, webViewport
end

local function labelTargets(targets)
    -- Expanding a leaf removes its prefix from use, so no label is another's prefix.
    local queue, first = { "" }, 1
    while #queue - first + 1 < #targets or first == 1 do
        local prefix = queue[first]
        first = first + 1
        for ch in alphabet:gmatch(".") do queue[#queue + 1] = prefix .. ch end
    end
    for i, target in ipairs(targets) do target.label = queue[first + i - 1] end
end

local function redraw(state)
    local matches, query = {}, lower(state.input)
    for _, item in ipairs(state.targets or {}) do
        if (state.search and item.text:find(query, 1, true))
            or (not state.search and item.label:sub(1, #query) == query) then
            matches[#matches + 1] = item
        end
    end
    state.matches = matches
    state.selected = #matches > 0 and 1 or nil
    local prompt = state.search and { display = state.display, text = "Search: " .. state.input
        .. (not state.targets and "  (scanning…)" or not state.selected and "  (no matches)" or "") } or nil
    state.prompt = prompt
    state.overlay:draw(matches, state.search and state.selected or nil, prompt)
end

local function click(state, target, flags)
    local frame = target.frame
    local point = { x = frame.x + frame.w / 2, y = frame.y + frame.h / 2 }
    state:close()
    mouse.absolutePosition(point)
    if flags.ctrl then return end
    local event = eventtap.event
    local right = flags.shift
    local down = right and event.types.rightMouseDown or event.types.leftMouseDown
    local up = right and event.types.rightMouseUp or event.types.leftMouseUp
    local mods = flags.cmd and { "cmd" } or {}
    for count = 1, (flags.alt and not right and 2 or 1) do
        event.newMouseEvent(down, point, mods):setProperty(event.properties.mouseEventClickState, count):post()
        event.newMouseEvent(up, point, mods):setProperty(event.properties.mouseEventClickState, count):post()
    end
end

local function editQuery(state, text)
    if text then state.input = state.input .. text
    else state.input = state.input:sub(1, (utf8.offset(state.input, -1) or 1) - 1) end
    redraw(state)
end

local function chooseHint(state, ch, flags)
    for _, item in ipairs(state.matches) do
        if item.label == state.input .. ch then click(state, item, flags); return end
    end
    editQuery(state, ch)
end

local function cycleMatch(state, shift)
    if not state.selected then return end
    state.selected = (state.selected - 1 + (shift and -1 or 1)) % #state.matches + 1
    state.overlay:draw(state.matches, state.selected, state.prompt)
end

local function chooseMatch(state, flags)
    if state.selected then click(state, state.matches[state.selected], flags) end
end

local function keyDown(state, key, event, flags)
    if not state.search and not state.targets then return false end
    if key == "delete" then
        if state.search and (flags.cmd or flags.ctrl or flags.fn) then return false end
        state:defer(editQuery)
    elseif state.search then
        if key == "tab" then
            if flags.cmd or flags.ctrl or flags.alt or flags.fn then return false end
            state:defer(cycleMatch, flags.shift)
        elseif key == "return" or key == "padenter" then
            state:defer(chooseMatch, flags)
        else
            if flags.cmd or flags.ctrl or flags.fn then return false end
            local text = event:getCharacters()
            if not text or text == "" or text:find("%c") or key == "forwarddelete" then return false end
            -- Function/navigation keys can be encoded as private-use Unicode characters.
            local code = utf8.codepoint(text)
            if code and code >= 0xF700 and code <= 0xF8FF then return false end
            state:defer(editQuery, text)
        end
    else
        local ch = (event:getCharacters(true) or ""):lower()
        if #ch ~= 1 or not alphabet:find(ch, 1, true) then return false end
        state:defer(chooseHint, ch, flags)
    end
    return true
end

local function activate(search)
    if session and session:isActive() and session.search == search then session:close(); return end
    session = Session.open(keyDown, nil, function(state, context)
        state.search, state.input = search, ""
        local frame = context.window and context.window:frame() or context.displays[1]
        if frame then
            local _, display = AX.visible(frame, context.displays)
            state.display = display
        end
        state.display = state.display or 1
        state.overlay = Overlay.new(context.displays, color, ink)
        if search then redraw(state) end
        -- Run Safari alongside AX, outside the scan coroutine. Assign labels only once.
        local targets, viewport, pointers
        local function show()
            if not targets or not pointers then return end
            if viewport then Safari.append(targets, pointers, viewport, context.displays, hintLimit) end
            if #targets == 0 and not search then state:close(); return end
            state.targets = targets
            labelTargets(targets)
            redraw(state)
        end
        if not search and state.windowId and context.app:bundleID() == "com.apple.Safari" then
            state.onClose = Safari.scan(state.windowId, hintLimit, function(result)
                state:guard(function()
                    if not state:checkFocus() then return end
                    pointers = result
                    show()
                end)
            end)
        else
            pointers = ""
        end
        state:run(function(checkpoint)
            AX.enableWebAccessibility(context.app, context.appAX)
            targets, viewport = M.scan(context, search, checkpoint)
        end, show)
    end)
end

function M.start()
    if hintKey then return end
    hintKey = hotkey.bind({ "ctrl", "cmd" }, "space", function() activate(false) end)
    searchKey = hotkey.bind({ "ctrl", "cmd" }, "/", function() activate(true) end)
end

function M.stop()
    if session then session:close(); session = nil end
    if hintKey then hintKey:delete(); hintKey = nil end
    if searchKey then searchKey:delete(); searchKey = nil end
end

return M
