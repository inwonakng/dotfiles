local M = {}

local CACHE_TTL_MS = 30000
local account_query

local function get_account_query()
	if account_query then
		return account_query
	end
	local ok, query = pcall(vim.treesitter.query.parse, "ledger", "(posting (account) @account)")
	if ok then
		account_query = query
	end
	return account_query
end

local function empty_response()
	return {
		items = {},
		is_incomplete_forward = false,
		is_incomplete_backward = false,
	}
end

local function root_journal_path()
	local path = vim.env.LEDGER_FILE
	if not path or path == "" then
		path = "~/.hledger.journal"
	end
	path = vim.fn.expand(path)
	return vim.uv.fs_realpath(path) or vim.fs.normalize(path)
end

local function read_file(path)
	local ok, lines = pcall(vim.fn.readfile, path, "b")
	if not ok then
		return nil
	end
	return table.concat(lines, "\n")
end

local function parse_aliases(text)
	local aliases = {}
	if not text then
		return aliases
	end

	for line in text:gmatch("[^\n]+") do
		local name, target = line:match("^%s*alias%s+([^=]-)%s*=%s*(.-)%s*$")
		if name and target and name ~= "" and target ~= "" and name:sub(1, 1) ~= "/" then
			aliases[name] = target
		end
	end
	return aliases
end

local function parse_accounts(text)
	local accounts = {}
	if not text or text == "" then
		return accounts
	end

	local query = get_account_query()
	if not query then
		return accounts
	end
	local ok, parser = pcall(vim.treesitter.get_string_parser, text, "ledger")
	if not ok then
		return accounts
	end
	local trees = parser:parse()
	if not trees or not trees[1] then
		return accounts
	end

	for id, node in query:iter_captures(trees[1]:root(), text, 0, -1) do
		if query.captures[id] == "account" then
			local account = vim.trim(vim.treesitter.get_node_text(node, text))
			if account ~= "" then
				accounts[account] = true
			end
		end
	end
	return accounts
end

local function description_start(line)
	local date = "%d%d%d%d[-/.]%d%d?[-/.]%d%d?"
	local start_index = line:match("^" .. date .. "=" .. date .. "%s+()")
		or line:match("^" .. date .. "%s+()")
	if not start_index then
		return nil
	end
	start_index = start_index + #(line:sub(start_index):match("^[*!]%s*") or "")
	start_index = start_index + #(line:sub(start_index):match("^%([^)]*%)%s*") or "")
	return start_index
end

local function parse_payees(text, payees, state)
	for line in (text or ""):gmatch("[^\n]+") do
		local start_index = description_start(line)
		if start_index then
			local payee = vim.trim(line:sub(start_index):match("^[^;|]*"))
			if payee ~= "" then
				state.order = state.order + 1
				payees[payee] = state.order
			end
		end
	end
end

-- Tags live in `;` comments as comma-separated `name:value` pairs; any text
-- before the last word of a segment is free-form comment text.
local function comment_tags(comment)
	local tags = {}
	for segment in (comment .. ","):gmatch("([^,]*),") do
		local name, value = segment:match("^.-([^%s:]+):(.*)$")
		if name then
			table.insert(tags, { name = name, value = vim.trim(value) })
		end
	end
	return tags
end

local function collect_tags(text, tags, state)
	local in_comment_block = false
	for line in (text or ""):gmatch("[^\n]+") do
		if in_comment_block then
			in_comment_block = not line:match("^end%s+comment")
		elseif line:match("^comment%s*$") then
			in_comment_block = true
		elseif not line:match("^[;#*%%]") then
			local semicolon = line:find(";", 1, true)
			for _, tag in ipairs(semicolon and comment_tags(line:sub(semicolon + 1)) or {}) do
				state.order = state.order + 1
				local entry = tags[tag.name] or { count = 0, values = {} }
				tags[tag.name] = entry
				entry.count = entry.count + 1
				if tag.value ~= "" then
					-- Files are read in include order, so a later occurrence is more recent.
					entry.values[tag.value] = state.order
				end
			end
		end
	end
end

local function tag_candidates(tags, accounts, aliases)
	-- A commented-out posting such as `; AR:Linh:...` parses as a tag named after
	-- the account root, so those names are not offered.
	local account_roots = {}
	for account in pairs(accounts) do
		account_roots[account:match("^[^:]+")] = true
	end
	for name in pairs(aliases) do
		account_roots[name] = true
	end

	local names = {}
	local values = {}
	for name, entry in pairs(tags) do
		if not account_roots[name] then
			table.insert(names, { label = name, count = entry.count })
		end
		local list = {}
		for value, order in pairs(entry.values) do
			table.insert(list, { label = value, order = order })
		end
		table.sort(list, function(a, b)
			return a.order > b.order
		end)
		for rank, candidate in ipairs(list) do
			candidate.sort_text = ("%06d"):format(rank)
			candidate.detail = name
		end
		values[name] = list
	end
	table.sort(names, function(a, b)
		if a.count ~= b.count then
			return a.count > b.count
		end
		return a.label < b.label
	end)
	for rank, candidate in ipairs(names) do
		candidate.sort_text = ("%06d"):format(rank)
		candidate.detail = ("tag (%d)"):format(candidate.count)
	end
	return { names = names, values = values }
end

local function discovered_files(stdout, root_path)
	local files = {}
	local seen = {}

	local function add(path)
		if not path or path == "" then
			return
		end
		local resolved = vim.uv.fs_realpath(path) or vim.fs.normalize(path)
		if not seen[resolved] then
			seen[resolved] = true
			table.insert(files, resolved)
		end
	end

	add(root_path)
	for _, path in ipairs(vim.split(stdout or "", "\n", { plain = true, trimempty = true })) do
		add(path)
	end
	return files
end

local function alias_expansion(account, aliases)
	local matched_name
	for name in pairs(aliases) do
		if account == name or vim.startswith(account, name .. ":") then
			if not matched_name or #name > #matched_name then
				matched_name = name
			end
		end
	end
	if not matched_name then
		return nil
	end
	return aliases[matched_name] .. account:sub(#matched_name + 1)
end

local function build_candidates(root_path, stdout)
	local aliases = parse_aliases(read_file(root_path))
	local accounts = {}
	local payees = {}
	local tags = {}
	local tag_state = { order = 0 }
	local payee_state = { order = 0 }

	for _, path in ipairs(discovered_files(stdout, root_path)) do
		local text = read_file(path)
		collect_tags(text, tags, tag_state)
		parse_payees(text, payees, payee_state)
		for account in pairs(parse_accounts(text)) do
			accounts[account] = true
		end
	end

	local tag_list = tag_candidates(tags, accounts, aliases)

	local components = {}
	for account in pairs(accounts) do
		for component in account:gmatch("[^:]+") do
			components[component] = true
		end
	end

	local candidates = {}
	for name, target in pairs(aliases) do
		table.insert(candidates, {
			label = name,
			detail = "alias → " .. target,
			sort_text = "0" .. name,
		})
		accounts[name] = nil
	end
	for account in pairs(accounts) do
		local expansion = alias_expansion(account, aliases)
		table.insert(candidates, {
			label = account,
			detail = expansion and ("alias → " .. expansion) or nil,
			sort_text = "1" .. account,
			account_path = ":" .. vim.fn.tolower(account),
		})
	end

	for component in pairs(components) do
		table.insert(candidates, {
			label = component,
			component = true,
			sort_text = "2" .. component,
		})
	end

	table.sort(candidates, function(a, b)
		return a.sort_text < b.sort_text
	end)
	local payee_candidates = {}
	for payee, order in pairs(payees) do
		table.insert(payee_candidates, { label = payee, detail = "payee", order = order })
	end
	table.sort(payee_candidates, function(a, b)
		return a.order > b.order
	end)
	for rank, candidate in ipairs(payee_candidates) do
		candidate.sort_text = ("%06d"):format(rank)
	end
	return { accounts = candidates, payees = payee_candidates, tags = tag_list }
end

local function payee_matches_words(label, completed_words)
	if #completed_words == 0 then
		return true
	end

	local index = 1
	for word in vim.fn.tolower(label):gmatch("%S+") do
		if vim.startswith(word, completed_words[index]) then
			index = index + 1
			if index > #completed_words then
				return true
			end
		end
	end
	return false
end

local function payee_range(ctx)
	local start_index = description_start(ctx.line)
	if not start_index or ctx.pos.col < start_index - 1 then
		return nil
	end
	local delimiter = ctx.line:find("[|;]", start_index) or (#ctx.line + 1)
	if ctx.pos.col >= delimiter then
		return nil
	end
	local end_col = math.max(ctx.pos.col, #ctx.line:sub(1, delimiter - 1):gsub("%s+$", ""))
	return {
		payee = {
			start = { line = ctx.pos.row, character = start_index - 1 },
			["end"] = { line = ctx.pos.row, character = end_col },
		},
		payee_suffix = ctx.line:sub(end_col + 1, end_col + 1):match("[|;]") and " " or "",
		payee_completed_text = ctx.line:sub(start_index, ctx.pos.col):match("^(.*%s)"),
	}
end

local function inside_transaction(bufnr, row)
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return false
	end
	for index = row - 1, 0, -1 do
		local line = vim.api.nvim_buf_get_lines(bufnr, index, index + 1, false)[1]
		if not line or line:match("^%s*$") then
			return false
		end
		if not line:match("^%s") then
			return line:match("^%d") ~= nil
		end
	end
	return false
end

local function tag_range(ctx)
	local line = ctx.line
	local col = ctx.pos.col
	local before = line:sub(1, col)
	local semicolon = before:find(";", 1, true)
	if not semicolon then
		return nil
	end
	if line:match("^%s") then
		if not inside_transaction(ctx.bufnr, ctx.pos.row) then
			return nil
		end
	elseif not description_start(line) then
		return nil
	end

	local comment = before:sub(semicolon + 1)
	local segment_offset = comment:match("^.*(),") or 0
	local segment = comment:sub(segment_offset + 1)
	-- 0-based column where the current comma-separated segment starts.
	local segment_col = semicolon + segment_offset
	local after = line:sub(col + 1)

	local name, value_index = segment:match("^.-([^%s:]+):()")
	if name then
		local value_col = segment_col + value_index - 1 + #segment:sub(value_index):match("^%s*")
		local rest = after:match("^[^,]*"):gsub("%s+$", "")
		return {
			tag_name = name,
			tag_value = {
				start = { line = ctx.pos.row, character = value_col },
				["end"] = { line = ctx.pos.row, character = col + #rest },
			},
		}
	end

	local word = segment:match("[^%s]*$")
	local rest = after:match("^[^%s:,]*")
	local end_col = col + #rest
	return {
		tag = {
			start = { line = ctx.pos.row, character = col - #word },
			["end"] = { line = ctx.pos.row, character = end_col },
		},
		tag_suffix = line:sub(end_col + 1, end_col + 1) == ":" and "" or ":",
	}
end

local function account_range(ctx)
	local cursor_col = ctx.pos.col
	if not inside_transaction(ctx.bufnr, ctx.pos.row) then
		return nil
	end
	local before_cursor = ctx.line:sub(1, cursor_col)
	local indentation = before_cursor:match("^(%s+)")
	if not indentation then
		return nil
	end

	local start_index = #indentation + 1
	local marker = before_cursor:sub(start_index, start_index)
	if marker == ";" then
		return nil
	end
	if marker == "*" or marker == "!" then
		start_index = start_index + 1
		while before_cursor:sub(start_index, start_index):match("%s") do
			start_index = start_index + 1
		end
	end
	marker = before_cursor:sub(start_index, start_index)
	if marker == "[" or marker == "(" then
		start_index = start_index + 1
	end

	local account = before_cursor:sub(start_index)
	if account:match("^[%w_-]+:%s")
		or account:find("%s%s")
		or account:find("\t", 1, true)
		or account:find("]", 1, true)
		or account:find(")", 1, true)
	then
		return nil
	end

	local component_offset = account:match("^.*():") or 0
	return {
		account_prefix = component_offset > 0 and (":" .. vim.fn.tolower(account)) or nil,
		account = {
			start = { line = ctx.pos.row, character = start_index - 1 },
			["end"] = { line = ctx.pos.row, character = cursor_col },
		},
		component = {
			start = { line = ctx.pos.row, character = start_index - 1 + component_offset },
			["end"] = { line = ctx.pos.row, character = cursor_col },
		},
	}
end

function M.in_account(ctx)
	return account_range(ctx) ~= nil
end

function M.in_payee(ctx)
	return payee_range(ctx) ~= nil
end

function M.in_tag(ctx)
	return tag_range(ctx) ~= nil
end

local source = {}

function source.new()
	local self = setmetatable({}, { __index = source })
	self.cache = nil
	self.cache_root = nil
	self.cache_time = 0
	self.loading = false
	self.waiters = {}

	local group = vim.api.nvim_create_augroup("HledgerCompletionCache", { clear = true })
	vim.api.nvim_create_autocmd("BufWritePost", {
		group = group,
		pattern = "*",
		callback = function(args)
			if vim.bo[args.buf].filetype == "ledger" then
				self.cache_time = 0
			end
		end,
	})
	return self
end

function source:enabled()
	return vim.bo.filetype == "ledger"
end

function source:get_trigger_characters()
	return { ":" }
end

function source:complete_tags(candidates, range, callback)
	local kinds = require("blink.cmp.types").CompletionItemKind
	local list = range.tag and candidates.tags.names or candidates.tags.values[range.tag_name] or {}
	local items = {}
	for _, candidate in ipairs(list) do
		table.insert(items, {
			label = candidate.label,
			kind = range.tag and kinds.Property or kinds.Value,
			detail = candidate.detail,
			sortText = candidate.sort_text,
			data = { hledger_tag = true },
			textEdit = {
				newText = candidate.label .. (range.tag_suffix or ""),
				range = range.tag or range.tag_value,
			},
		})
	end
	callback({
		items = items,
		is_incomplete_forward = false,
		is_incomplete_backward = false,
	})
end

local function sort_text(candidate, prefix)
	if not prefix or not candidate.account_path then
		return candidate.sort_text
	end
	-- The leading colon anchors the typed path at a component boundary.
	local start = candidate.account_path:find(prefix, 1, true)
	if not start then
		return "11" .. candidate.label
	end
	local _, depth = candidate.account_path:sub(1, start - 1):gsub(":", "")
	return ("10%06d%s"):format(depth, candidate.label)
end

function source:complete(candidates, range, callback)
	if range.tag or range.tag_value then
		return self:complete_tags(candidates, range, callback)
	end
	local kinds = require("blink.cmp.types").CompletionItemKind
	local kind = range.payee and kinds.Text or kinds.Field
	candidates = range.payee and candidates.payees or candidates.accounts
	local items = {}
	local full_labels = {}
	for _, candidate in ipairs(candidates) do
		if not candidate.component then
			full_labels[candidate.label] = true
		end
	end
	local nested = range.account_prefix ~= nil
	local completed_words = {}
	if range.payee_completed_text then
		for word in vim.fn.tolower(range.payee_completed_text):gmatch("%S+") do
			table.insert(completed_words, word)
		end
	end
	for _, candidate in ipairs(candidates) do
		-- At the first level, identical account/component edits need only one entry.
		if (not candidate.component or nested or not full_labels[candidate.label])
			and (not range.payee or payee_matches_words(candidate.label, completed_words))
		then
			table.insert(items, {
				label = candidate.label,
				kind = kind,
				detail = candidate.detail,
				sortText = sort_text(candidate, range.account_prefix),
				score_offset = candidate.component and nested and 3 or 0,
				data = { hledger_component = candidate.component == true },
				textEdit = {
					newText = candidate.label .. (range.payee_suffix or ""),
					range = range.payee or (candidate.component and range.component or range.account),
				},
			})
		end
	end
	callback({
		items = items,
		-- Recompute path ranking and payee filtering as the input changes.
		is_incomplete_forward = nested or range.payee ~= nil,
		is_incomplete_backward = nested or range.payee ~= nil,
	})
end

function source:finish_reload(root_path, stdout)
	local ok, candidates = pcall(build_candidates, root_path, stdout)
	self.cache = ok and candidates or { accounts = {}, payees = {}, tags = { names = {}, values = {} } }
	self.cache_root = root_path
	self.cache_time = vim.uv.now()
	self.loading = false
	if not ok then
		vim.notify("hledger completion: " .. tostring(candidates), vim.log.levels.ERROR)
	end

	local remaining = {}
	for _, waiter in ipairs(self.waiters) do
		if not waiter.cancelled then
			if waiter.root ~= root_path then
				table.insert(remaining, waiter)
			elseif ok then
				self:complete(self.cache, waiter.range, waiter.callback)
			else
				waiter.callback(empty_response())
			end
		end
	end
	self.waiters = remaining
	if remaining[1] then
		self:reload(remaining[1].root)
	end
end

function source:reload(root_path)
	self.loading = true
	if vim.fn.executable("hledger") ~= 1 then
		self:finish_reload(root_path, "")
		return
	end

	vim.system({ "hledger", "files" }, { text = true }, function(result)
		vim.schedule(function()
			self:finish_reload(root_path, result.code == 0 and result.stdout or "")
		end)
	end)
end

function source:get_completions(ctx, callback)
	-- Anything after `;` is a comment, so check tags before accounts.
	local range = tag_range(ctx) or payee_range(ctx) or account_range(ctx)
	if not range then
		callback(empty_response())
		return
	end

	local root_path = root_journal_path()
	local cache_valid = self.cache
		and self.cache_root == root_path
		and vim.uv.now() - self.cache_time < CACHE_TTL_MS
	if cache_valid then
		self:complete(self.cache, range, callback)
		return
	end

	local waiter = { callback = callback, range = range, root = root_path, cancelled = false }
	table.insert(self.waiters, waiter)
	if not self.loading then
		self:reload(root_path)
	end
	return function()
		waiter.cancelled = true
	end
end

M.new = source.new

return M
