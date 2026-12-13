-- Rift owns workspace focus; remember only observations confirmed by native focus.
local History = {}
History.__index = History

function History.sameId(a, b)
    return a ~= nil and b ~= nil and a.pid == b.pid and a.idx == b.idx
end

function History.find(windows, ref)
    if not ref then return nil end
    for _, window in ipairs(windows) do
        if History.sameId(window.id, ref.id)
            and (not ref.window_server_id or window.window_server_id == ref.window_server_id) then
            return window
        end
    end
end

function History.focused(windows)
    for _, window in ipairs(windows) do
        if window.is_focused then return window end
    end
end

function History.new(cache, save, focus, now, stackFloats, nativeFocused)
    return setmetatable({
        cache = cache, save = save, focus = focus, now = now,
        stackFloats = stackFloats, nativeFocused = nativeFocused,
        active = {}, previous = {}, pending = {}, recent = {},
    }, History)
end

function History:remember(workspace, window)
    if not window then return end
    self.save(workspace, "last_focused", window)
    self.save(workspace, window.is_floating and "last_floating" or "last_tiled", window)
    local recent = self.recent[workspace] or {}
    self.recent[workspace] = recent
    for _, records in pairs(self.recent) do
        for index = #records, 1, -1 do
            if History.sameId(records[index].window.id, window.id) then table.remove(records, index) end
        end
    end
    table.insert(recent, 1, { window = window })
end

function History:recentWindow(workspace, windows, predicate)
    -- Use current membership and floating state, not the state at focus time.
    -- Leave vanished records for the native destruction callback to consume.
    for _, record in ipairs(self.recent[workspace] or {}) do
        local window = History.find(windows, record.window)
        if window and predicate(window) then return window end
    end
end

-- Consume the pre-close observation, even if macOS has already selected another
-- window.
function History:takeClosed(id, pid)
    local closed
    for workspace, recent in pairs(self.recent) do
        for index = #recent, 1, -1 do
            local record = recent[index]
            if record.window.window_server_id == id and record.window.id.pid == pid then
                record.workspace = workspace
                closed = closed or record
                table.remove(recent, index)
            end
        end
    end
    return closed
end

function History:closeTarget(closed, windows)
    local recent = self.recent[closed.workspace] or {}
    -- Reconcile history against current membership, including moves and retiling.
    for index = #recent, 1, -1 do
        if not History.find(windows, recent[index].window) then table.remove(recent, index) end
    end
    -- Focus order wins, regardless of whether a window is floating or tiled.
    if recent[1] then return History.find(windows, recent[1].window) end
    local state = self.cache[closed.workspace] or {}
    return History.find(windows, state.last_focused)
end

function History:seed(space, workspaces)
    for _, workspace in ipairs(workspaces) do
        if workspace.is_active then
            self.active[space] = workspace.id
            self:remember(workspace.id, self.nativeFocused(workspace.windows))
        end
    end
end

local function eventWorkspace(event)
    local identity = event.workspace_id
    return string.format("VirtualWorkspaceId(%dv%d)", identity.idx, identity.version)
end

-- Observe transitions before queued focus queries can skip a short-lived visit.
function History:workspaceChanged(event)
    local space, incoming = event.space_id, eventWorkspace(event)
    if self.active[space] ~= incoming then
        self.previous[space] = self.active[space]
        self.active[space] = incoming
    end
end

function History:previousWorkspace(source, workspaces)
    for space, active in pairs(self.active) do
        if active == source.id then
            for _, workspace in ipairs(workspaces) do
                if workspace.id == self.previous[space] then return workspace end
            end
        end
    end
end

function History:selectGroup(workspace, target, up, valid, space)
    local failures = {}
    local selected = self.focus(target, up and function(windows)
        failures = self.stackFloats(windows, target)
        return #failures == 0
    end or nil, workspace, valid, space)
    if selected then self:remember(workspace, target) end
    if #failures > 0 then error("Cannot raise Rift floats:\n" .. table.concat(failures, "\n"), 0) end
    return selected
end

function History:enter(space, workspace)
    local window, hasFocus = self.nativeFocused(workspace.windows)
    if not window then return false, hasFocus end
    self.pending[space] = nil
    -- Keep the incoming target (including moved-window-follow), but use the
    -- same cancellable, verified stacking operation as an explicit float toggle.
    if window.is_floating then
        return self:selectGroup(workspace.id, window, true), true
    end
    local observed = self.nativeFocused(workspace.windows)
    local selected = observed ~= nil and History.sameId(observed.id, window.id)
    if selected then self:remember(workspace.id, window) end
    return selected, true
end

function History:handle(event, workspaces)
    -- Floating can change without a focus event. Refresh live records without
    -- dropping a vanished window before its native destruction callback arrives.
    for _, workspace in ipairs(workspaces) do
        for _, record in ipairs(self.recent[workspace.id] or {}) do
            record.window = History.find(workspace.windows, record.window) or record.window
        end
    end
    if event.type ~= "workspace_changed" and event.type ~= "focused_window_changed" then return end
    local space = event.space_id
    local workspaceId = eventWorkspace(event)
    local workspace
    for _, candidate in ipairs(workspaces) do
        if candidate.id == workspaceId and candidate.is_active then workspace = candidate; break end
    end
    if not workspace then return end

    if event.type == "workspace_changed" then
        self.pending[space] = { workspace = workspaceId, deadline = self.now() + 0.2 }
        self:enter(space, workspace)
        return
    end

    self.active[space] = self.active[space] or workspaceId
    if self.active[space] ~= workspaceId then return end
    local window = self.nativeFocused(workspace.windows)
    -- Queued events can arrive after native focus has already moved on. Do not
    -- let an intermediate observation replace the last genuinely used float.
    if not window or not History.sameId(window.id, event.window_id) then return end
    if self.pending[space] then
        self:enter(space, workspace)
    else
        self:remember(workspaceId, window)
    end
end

function History:expire(query)
    for space, pending in pairs(self.pending) do
        if pending.deadline and self.now() >= pending.deadline then
            local workspace
            for _, candidate in ipairs(query(space)) do
                if candidate.id == pending.workspace and candidate.is_active then
                    workspace = candidate
                    break
                end
            end
            self.pending[space] = nil
            if workspace then
                local entered, hasFocus = self:enter(space, workspace)
                if not entered and hasFocus then
                    -- Outgoing/unmanaged native focus is not permission to take
                    -- focus. Keep waiting for a real entry event without polling.
                    pending.deadline = nil
                    self.pending[space] = pending
                elseif not entered then
                    -- Only an entry with no actual incoming focus may use history.
                    local state = self.cache[workspace.id] or {}
                    local target = History.find(workspace.windows, state.last_focused)
                    if target then self:selectGroup(workspace.id, target, target.is_floating) end
                end
            end
        end
    end
end

return History
