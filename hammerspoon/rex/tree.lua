-- Match each prefix of the query against the path so far. Keep the best
-- ending, not just the first one: "do" in "dev dotfiles" should use "dot".
local function match(query, path)
    local best, previous = { [0] = { score = 0 } }, {}
    for i = 1, #path do
        local letter = path:sub(i, i)
        local boundary = i == 1 or path:sub(i - 1, i - 1):match("[^%w]")
        local ending = {}
        for j = math.min(i, #query), 1, -1 do
            if best[j - 1] and query:sub(j, j) == letter then
                local from = best[j - 1]
                local score = from.score + (boundary and 6 or 1)
                local adjacent = previous[j - 1]
                if adjacent and adjacent.score + 9 > score then
                    score, from = adjacent.score + 9, adjacent
                end
                ending[j] = { score = score, pos = i, prev = from }
                if not best[j] or score > best[j].score then best[j] = ending[j] end
            end
        end
        previous = ending
    end
    return best[#query]
end

local kinds = { "host", "session", "tab", "pane" }

local function highlight(row, hit)
    while hit.pos do
        while hit.pos <= row.offset do row = row.parent end
        row.marks[hit.pos - row.offset] = true
        hit = hit.prev
    end
end

local function contains(tab, current)
    for _, pane in ipairs(tab.children) do
        if pane.id == current then return true end
    end
    return false
end

-- Keep Rex's order, showing the ancestors of hits. Only count a match
-- on the row where it ends, not again on every descendant.
return function(hosts, query, expanded, current, preferred)
    query = query:lower():gsub("%s", "")
    local rows, best, score = {}, nil, -1
    local wanted = preferred
    local function visit(node, depth, parent, path, host)
        local label = node.label
        if node.directory and node.directory ~= label then label = label .. "  (" .. node.directory .. ")" end
        local row = { id = node.id, label = label, kind = kinds[depth], depth = depth,
            parent = parent, host = host, status = node.status, offset = #path, marks = {} }
        path = path .. label:lower()
        if depth == 2 then
            row.target = { session_id = node.id }
            row.tabs, row.revision = node.children, node.revision
        elseif depth == 3 then
            row.target = { session_id = parent.id, window_id = node.id }
            row.panes = node.children
            if not preferred and query == "" and contains(node, current) then wanted = node.id end
        elseif depth == 4 then
            row.target = { session_id = parent.parent.id, window_id = parent.id, block_id = node.id }
        end

        local hit = query ~= "" and match(query, path)
        local direct = hit and hit.pos > row.offset
        local show = query == "" or direct or (parent and parent.showChildren)
        local expand = expanded[node.id]
        -- A session or host match shows its tabs. Pane matches can still open a tab.
        row.showChildren = expand == true or (depth <= 2 and show) or (expanded.all and show)
        row.branch = node.children and #node.children > 0
        local position = #rows + 1
        rows[position] = row
        if row.branch then
            if expand == nil then expand = depth ~= 3 or expanded.all or query ~= "" end
            if expand then
                for _, child in ipairs(node.children) do visit(child, depth + 1, row, path .. " ", host) end
            end
        end
        row.open = #rows > position
        if not show and not row.open and node.id ~= preferred then
            table.remove(rows)
        elseif direct then
            highlight(row, hit)
            if row.target and hit.score > score then best, score = position, hit.score end
        end
    end
    for _, host in ipairs(hosts) do visit(host, 1, nil, "", host) end
    for i, row in ipairs(rows) do
        if row.target then
            if row.id == wanted then return rows, i end
            best = best or i
        end
    end
    return rows, best
end
