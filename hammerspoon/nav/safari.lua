local task = require("hs.task")
local timer = require("hs.timer")
local AX = require("nav.ax")
local M = {}

-- Return only rectangle edges, in hundred-thousandths of the viewport for page zoom.
local script = [=[
with timeout of 1 second
    tell application "Safari" to do JavaScript "(() => {
        const frames = [];
        const {width, height, offsetLeft, offsetTop} = visualViewport;
        for (const el of document.querySelectorAll('body *')) {
            const r = el.getBoundingClientRect();
            const l = Math.max(offsetLeft, r.left), t = Math.max(offsetTop, r.top);
            const right = Math.min(offsetLeft + width, r.right), bottom = Math.min(offsetTop + height, r.bottom);
            if (right <= l || bottom <= t || getComputedStyle(el).cursor !== 'pointer') continue;
            // Cursor is inherited. Skip icons and labels inside the same control.
            if (getComputedStyle(el.parentElement).cursor === 'pointer') continue;
            if (el.closest(':disabled, [aria-disabled=true]')) continue;
            const hit = document.elementFromPoint((l + right) / 2, (t + bottom) / 2);
            if (!el.contains(hit) || getComputedStyle(hit).cursor !== 'pointer') continue;
            frames.push([(l - offsetLeft) / width, (t - offsetTop) / height,
                (right - offsetLeft) / width, (bottom - offsetTop) / height]
                .map(n => Math.round(n * 100000)).join(','));
            if (frames.length >= %d) break;
        }
        return frames.join(';');
    })()" in current tab of window id %d
end timeout
]=]

-- Keep Apple Events out of Hammerspoon. Closing a session invalidates late callbacks.
function M.scan(windowId, limit, receive)
    local helper, deadline
    local function cancel()
        if deadline then deadline:stop(); deadline = nil end
        if helper then
            local running = helper
            helper = nil
            running:terminate()
        end
    end
    helper = task.new("/usr/bin/osascript", function(code, output)
        if not helper then return end
        helper = nil
        deadline:stop()
        receive(code == 0 and output or "")
    end, { "-e", script:format(limit, windowId) })
    if not helper or not helper:start() then
        helper = nil
        receive("")
        return
    end
    deadline = timer.doAfter(0.4, function()
        cancel()
        receive("")
    end)
    return cancel
end

-- Reuse a hint if its click already lands inside the pointer control.
local function covered(targets, frame)
    for _, target in ipairs(targets) do
        local f = target.frame
        local x, y = f.x + f.w / 2, f.y + f.h / 2
        if x >= frame.x and x < frame.x + frame.w and y >= frame.y and y < frame.y + frame.h then
            return true
        end
    end
    return false
end

function M.append(targets, output, viewport, displays, limit)
    -- Only accept bounded page coordinates, never arbitrary screen coordinates.
    if #output > limit * 28 then return end
    for row in output:gmatch("[^;\r\n]+") do
        if #targets >= limit then break end
        local x, y, right, bottom = row:match("^(%d+),(%d+),(%d+),(%d+)$")
        if not x or #row > 27 then return end
        x, y, right, bottom = tonumber(x), tonumber(y), tonumber(right), tonumber(bottom)
        if x < right and y < bottom and right <= 100000 and bottom <= 100000 then
            local frame = { x = viewport.x + x * viewport.w / 100000, y = viewport.y + y * viewport.h / 100000,
                w = (right - x) * viewport.w / 100000, h = (bottom - y) * viewport.h / 100000 }
            local visible, display = AX.visible(frame, displays)
            if visible and not covered(targets, visible) then
                targets[#targets + 1] = { frame = visible, display = display }
            end
        end
    end
end

return M
