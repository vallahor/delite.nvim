local config_mod = require("delite.config")
local store_mod = require("delite.store")

local M = {}

local MATCH_WINDOW = 256
local LINE_CHUNK = 64

---@param b integer|nil
---@return boolean
local function is_ascii_space(b)
	return b == 32 or (b ~= nil and b >= 9 and b <= 13)
end

--- Snaps a 1-indexed byte offset forward to a valid UTF-8 character boundary.
---@param s string
---@param idx integer
---@return integer
local function snap_utf8_start(s, idx)
	local len = #s
	while idx <= len do
		local b = s:byte(idx)
		if not b or b < 0x80 or b >= 0xC0 then
			return idx
		end
		idx = idx + 1
	end
	return idx
end

--- Snaps a 1-indexed byte offset backward to the last byte of a complete UTF-8 character.
---@param s string
---@param idx integer
---@return integer
local function snap_utf8_end(s, idx)
	local len = #s
	if idx >= len then
		return len
	end
	-- If the next byte is a UTF-8 continuation byte (0x80..0xBF), move idx back before the start byte.
	local next_b = s:byte(idx + 1)
	if next_b and next_b >= 0x80 and next_b < 0xC0 then
		while idx > 0 do
			local b = s:byte(idx)
			if not b or b < 0x80 or b >= 0xC0 then
				return idx - 1
			end
			idx = idx - 1
		end
	end
	return idx
end

---@param context table
---@return string
local function get_slice(context)
	local slice = context.line.slice
	if slice == nil then
		local start_col, end_col = M.get_range_line(context.line.col, #context.line.text, context.direction)
		slice = context.line.text:sub(start_col, end_col)
		context.line.slice = slice
	end
	return slice
end

--- Runs `match_fn(sub)` on a bounded window at the cursor edge, expanding only if the match touches the window boundary.
---@param line string
---@param col integer
---@param direction string
---@param match_fn fun(sub: string): integer
---@return integer
local function match_in_window(line, col, direction, match_fn)
	local len = #line
	local win = MATCH_WINDOW

	if direction == config_mod.direction.left then
		if col <= 0 then
			return 0
		end
		while true do
			local start_idx = col - win + 1
			local full = false
			if start_idx <= 1 then
				start_idx = 1
				full = true
			else
				start_idx = snap_utf8_start(line, start_idx)
			end
			local sub = line:sub(start_idx, col)
			local count = match_fn(sub)
			if full or count < #sub then
				return count
			end
			win = win * 2
		end
	else
		if col > len then
			return 0
		end
		while true do
			local end_idx = col + win - 1
			local full = false
			if end_idx >= len then
				end_idx = len
				full = true
			else
				end_idx = snap_utf8_end(line, end_idx)
			end
			local sub = line:sub(col, end_idx)
			local count = match_fn(sub)
			if full or count < #sub then
				return count
			end
			win = win * 2
		end
	end
end

---@param line string
---@param pattern string
---@return integer
function M.count_pattern(line, pattern)
	local match = line:match(pattern)
	return (match and #match) or 0
end

---@param line string
---@param regex vim.regex
---@return integer
function M.count_vim_regex(line, regex)
	local s, e = regex:match_str(line)
	if s and e then
		return e - s
	end
	return 0
end

---@param col integer
---@param len integer
---@param direction string
---@return integer, integer
function M.get_range_line(col, len, direction)
	if direction == config_mod.direction.left then
		return 1, col
	end
	return col, len
end

---@param left_row integer
---@param left_col integer
---@param right_row integer
---@param right_col integer
---@param direction string
---@return integer, integer, integer, integer
function M.get_range_lines(left_row, left_col, right_row, right_col, direction)
	if direction == config_mod.direction.left then
		return right_row, right_col, left_row, left_col
	end
	return left_row, left_col, right_row, right_col
end

---@param col integer
---@param len integer
---@param direction string
---@return integer, integer
function M.calc_col(col, len, direction)
	if direction == config_mod.direction.left then
		return col - len, col
	end
	return col - 1, col + len - 1
end

--- Returns the 1-indexed byte end of the UTF-8 character starting at 0-indexed `col0`.
---@param line string
---@param col0 integer
---@return integer
function M.utf8_char_end(line, col0)
	if #line == 0 then
		return 0
	end
	local byte_pos = math.min(col0 + 1, #line)
	local ok, offset = pcall(vim.str_utf_end, line, byte_pos)
	if ok and offset then
		return byte_pos + offset
	end
	return byte_pos
end

--- O(spaces) byte-level space count from `col` in `direction` without full-line scanning.
---@param line string
---@param col integer
---@param direction string
---@return integer
function M.count_spaces_at(line, col, direction)
	local count = 0
	if direction == config_mod.direction.left then
		local i = col
		while i >= 1 and is_ascii_space(line:byte(i)) do
			count = count + 1
			i = i - 1
		end
	else
		local len = #line
		local i = col
		while i <= len and is_ascii_space(line:byte(i)) do
			count = count + 1
			i = i + 1
		end
	end
	return count
end

---@param slice string
---@param col integer
---@param direction string
---@param _compiled? table
---@return string, integer
function M.seek_spaces(slice, col, direction, _compiled)
	local len = #slice
	if direction == config_mod.direction.left then
		local count = M.count_spaces_at(slice, len, direction)
		if count == 0 then
			return slice, col
		end
		return slice:sub(1, len - count), col - count
	else
		local count = M.count_spaces_at(slice, 1, direction)
		if count == 0 then
			return slice, col
		end
		return slice:sub(count + 1), col + count
	end
end

---@param bufnr integer
---@param text string
---@param row integer
---@param col integer
---@param direction string
---@param compiled table
---@return string|nil, integer, integer
function M.eat_empty_lines(bufnr, text, row, col, direction, compiled)
	local rows = vim.api.nvim_buf_line_count(bufnr)
	if
		(direction == config_mod.direction.left and col <= 0 and row <= 0)
		or (direction == config_mod.direction.right and col > #text and row + 1 >= rows)
	then
		return nil, row, col
	end

	local space_count = M.count_spaces_at(text, col, direction)
	if direction == config_mod.direction.left then
		col = col - space_count
		if col > 0 then
			return text:sub(1, col), row, col
		end
	else
		col = col + space_count
		if col <= #text then
			return text:sub(col), row, col
		end
	end

	-- Batched line fetching to avoid 1 API call per empty line.
	if direction == config_mod.direction.right then
		local cur = row + 1
		while cur < rows do
			local chunk_end = math.min(cur + LINE_CHUNK, rows)
			local chunk = vim.api.nvim_buf_get_lines(bufnr, cur, chunk_end, false)
			for i, l in ipairs(chunk) do
				if not l:match("^%s*$") then
					row = cur + i - 1
					local s_count = M.count_spaces_at(l, 1, direction)
					col = 1 + s_count
					return l:sub(col), row, col
				end
			end
			cur = chunk_end
		end
		local last_line = vim.api.nvim_buf_get_lines(bufnr, rows - 1, rows, false)[1] or ""
		return "", rows - 1, #last_line + 1
	else
		local cur = row - 1
		while cur >= 0 do
			local chunk_start = math.max(0, cur - LINE_CHUNK + 1)
			local chunk = vim.api.nvim_buf_get_lines(bufnr, chunk_start, cur + 1, false)
			for i = #chunk, 1, -1 do
				local l = chunk[i]
				if not l:match("^%s*$") then
					row = chunk_start + i - 1
					local s_count = M.count_spaces_at(l, #l, direction)
					col = #l - s_count
					return l:sub(1, col), row, col
				end
			end
			cur = chunk_start - 1
		end
		return "", 0, 0
	end
end

--- Checks if a pair matches at the current context and returns the edit range if matched.
---@param bufnr integer
---@param context table
---@param left string
---@param right string
---@param compiled table
---@return table|nil
function M.match_pair(bufnr, context, left, right, compiled)
	local left_pattern, right_pattern = left, right
	if context.direction == config_mod.direction.right then
		left_pattern, right_pattern = right, left
	end

	local left_count = M.count_pattern(get_slice(context), left_pattern)
	if left_count <= 0 then
		return nil
	end

	if not context.lookup_line.slice then
		local opp = config_mod.opposite[context.direction]
		local lookup_col = context.line.col + config_mod.direction_step[opp]
		local slice, row, col = M.eat_empty_lines(bufnr, context.line.text, context.line.row, lookup_col, opp, compiled)

		if not slice then
			context.lookup_line.valid = false
			return nil
		end

		context.lookup_line.slice = slice
		context.lookup_line.row = row
		context.lookup_line.col = col
	end

	local right_count = M.count_pattern(context.lookup_line.slice, right_pattern)
	if right_count <= 0 then
		return nil
	end

	local left_row, left_col, right_row, right_col = M.get_range_lines(
		context.line.row,
		context.line.col,
		context.lookup_line.row,
		context.lookup_line.col,
		config_mod.opposite[context.direction]
	)

	if context.direction == config_mod.direction.left then
		left_col = left_col - left_count
		right_col = right_col + right_count - 1
	else
		left_col = left_col - right_count
		right_col = right_col + left_count - 1
	end

	return {
		start_row = left_row,
		start_col = left_col,
		end_row = right_row,
		end_col = right_col,
		new_row = left_row,
		new_col = left_col,
	}
end

--- Attempts to extend a matched subword count by one adjacent delimiter when `consume_delimiter` is enabled.
---@param slice string
---@param count integer
---@param direction string
---@param cfg table
---@return integer
local function maybe_consume_delimiter(slice, count, direction, cfg)
	if not cfg.consume_delimiter then
		return count
	end
	local dregex = cfg._compiled.delimiter_regex
	if not dregex then
		return count
	end

	if direction == config_mod.direction.left then
		local before = slice:sub(1, #slice - count)
		if #before > 0 then
			local dlen = M.count_vim_regex(before, dregex.left_bare)
			if dlen > 0 then
				return count + dlen
			end
		end
	else
		local after = slice:sub(count + 1)
		if #after > 0 then
			local dlen = M.count_vim_regex(after, dregex.right_bare)
			if dlen > 0 then
				return count + dlen
			end
		end
	end

	return count
end

---@param slice string
---@param direction string
---@param min_count integer
---@param cfg table
---@return integer
function M.match_default_subword(slice, direction, min_count, cfg)
	local compiled = cfg._compiled

	if compiled.use_custom_defaults and compiled.custom_defaults then
		for _, default in ipairs(compiled.custom_defaults) do
			local count = M.count_pattern(slice, default[direction])
			if count > min_count then
				return maybe_consume_delimiter(slice, count, direction, cfg)
			end
		end
		return 0
	end

	for _, re in ipairs(compiled.vim_defaults[direction]) do
		local count = M.count_vim_regex(slice, re)
		if count > min_count then
			return maybe_consume_delimiter(slice, count, direction, cfg)
		end
	end

	return 0
end

---@param bufnr integer
---@param context table
---@param filetype string
---@param cfg table
---@return table|nil
function M.find_pair_edit(bufnr, context, filetype, cfg)
	local store = store_mod.get()
	local config_filetype = store.filetypes[filetype]
	local compiled = cfg._compiled

	if config_filetype then
		for _, index in ipairs(config_filetype.pairs) do
			if not context.lookup_line.valid then
				break
			end
			local item = store.pairs.ft[index]
			local edit = M.match_pair(bufnr, context, item.pattern.left, item.pattern.right, compiled)
			if edit then
				return edit
			end
		end
	end

	for _, item in ipairs(store.pairs.default) do
		if not context.lookup_line.valid then
			break
		end
		if not store_mod.in_ignore_list(item, filetype) then
			local edit = M.match_pair(bufnr, context, item.pattern.left, item.pattern.right, compiled)
			if edit then
				return edit
			end
		end
	end

	return nil
end

--- Helper to check a list of items (rules, patterns, or pairs) for `find_word_edit`.
---@param bufnr integer
---@param context table
---@param items table
---@param kind "pair"|"pattern"
---@param is_right boolean
---@param filetype? string
---@param compiled table
---@param indexed_store? table
---@return table|nil
local function match_items(bufnr, context, items, kind, is_right, filetype, compiled, indexed_store)
	if #items == 0 then
		return nil
	end

	for _, entry in ipairs(items) do
		if kind == "pair" and not context.lookup_line.valid then
			break
		end

		local item = indexed_store and indexed_store[entry] or entry
		local allowed = not (item.disable_right and is_right)
		if allowed and filetype then
			allowed = not store_mod.in_ignore_list(item, filetype)
		end

		if allowed then
			if kind == "pair" then
				local edit = M.match_pair(bufnr, context, item.pattern.left, item.pattern.right, compiled)
				if edit then
					return edit
				end
			else
				local count = M.count_pattern(get_slice(context), item.pattern[context.direction])
				if count > 0 then
					local start_col, end_col = M.calc_col(context.line.col, count, context.direction)
					return {
						start_row = context.line.row,
						start_col = start_col,
						end_row = context.line.row,
						end_col = end_col,
						new_row = context.line.row,
						new_col = start_col,
					}
				end
			end
		end
	end

	return nil
end

---@param context table
---@param count integer
---@return table
local function make_line_edit(context, count)
	local start_col, end_col = M.calc_col(context.line.col, count, context.direction)
	return {
		start_row = context.line.row,
		start_col = start_col,
		end_row = context.line.row,
		end_col = end_col,
		new_row = context.line.row,
		new_col = start_col,
	}
end

--- Finds the byte edit range for `delete_word` at `(row, col)` in `direction`.
---@param bufnr integer
---@param context table
---@param filetype string
---@param cfg table
---@return table|nil
function M.find_word_edit(bufnr, context, filetype, cfg)
	local store = store_mod.get()
	local config_filetype = store.filetypes[filetype]
	local compiled = cfg._compiled

	local line = context.line.text
	local col = context.line.col
	local direction = context.direction
	local char = line:sub(col, col)
	local is_punctuation = char:match("%p") ~= nil
	local is_right = direction == config_mod.direction.right
	local ignore_right = cfg.disable_right and is_right

	if config_filetype then
		if not ignore_right then
			local edit = match_items(bufnr, context, config_filetype.rules, "pair", is_right, nil, compiled, store.rules.ft)
			if edit then
				return edit
			end
		end

		local edit = match_items(bufnr, context, config_filetype.patterns, "pattern", is_right, nil, compiled, store.patterns.ft)
		if edit then
			return edit
		end

		if not ignore_right and is_punctuation then
			edit = match_items(bufnr, context, config_filetype.pairs, "pair", is_right, nil, compiled, store.pairs.ft)
			if edit then
				return edit
			end
		end
	end

	if not ignore_right then
		local edit = match_items(bufnr, context, store.rules.default, "pair", is_right, filetype, compiled)
		if edit then
			return edit
		end
	end

	do
		local edit = match_items(bufnr, context, store.patterns.default, "pattern", is_right, filetype, compiled)
		if edit then
			return edit
		end
	end

	if not ignore_right and is_punctuation then
		local edit = match_items(bufnr, context, store.pairs.default, "pair", is_right, filetype, compiled)
		if edit then
			return edit
		end
	end

	local is_space = is_ascii_space(line:byte(col))
	local min_count = (is_space and cfg.allow_surrounding_space and 1) or 0

	-- Custom delimiters take precedence over generic punctuation when explicitly configured.
	if compiled.delimiter_regex then
		local dre = compiled.delimiter_regex[direction]
		local dcount = match_in_window(line, col, direction, function(sub)
			return M.count_vim_regex(sub, dre)
		end)
		if dcount > min_count then
			return make_line_edit(context, dcount)
		end
	end

	if is_punctuation or cfg.allow_surrounding_space then
		if cfg.multi_punctuation then
			local mp = compiled.allowed_multi_punctuation[direction]
			local count = match_in_window(line, col, direction, function(sub)
				return M.count_pattern(sub, mp)
			end)
			if count > min_count then
				return make_line_edit(context, count)
			end
		end

		local sp = compiled.seek_punctuation[direction]
		local count = match_in_window(line, col, direction, function(sub)
			return M.count_pattern(sub, sp)
		end)
		if count > 0 then
			return make_line_edit(context, count)
		end
	end

	local subword_count = match_in_window(line, col, direction, function(sub)
		return M.match_default_subword(sub, direction, min_count, cfg)
	end)
	if subword_count > 0 then
		return make_line_edit(context, subword_count)
	end

	local space_count = M.count_spaces_at(line, col, direction)
	if space_count > 0 then
		return make_line_edit(context, space_count)
	end

	return nil
end

--- Reads a single token starting at 1-indexed byte position `pos` within `line[1..limit]`.
---@param line string
---@param pos integer
---@param limit integer
---@param cfg table
---@return integer matched_len, string kind
local function match_token_at(line, pos, limit, cfg)
	local compiled = cfg._compiled

	if is_ascii_space(line:byte(pos)) then
		local count = 1
		local i = pos + 1
		while i <= limit and is_ascii_space(line:byte(i)) do
			count = count + 1
			i = i + 1
		end
		return count, "space"
	end

	local win = MATCH_WINDOW
	while true do
		local end_idx = pos + win - 1
		local full = false
		if end_idx >= limit then
			end_idx = limit
			full = true
		else
			end_idx = snap_utf8_end(line, end_idx)
		end
		local slice = line:sub(pos, end_idx)

		if compiled.delimiter_regex then
			local dlen = M.count_vim_regex(slice, compiled.delimiter_regex.right_bare)
			if dlen > 0 and (full or dlen < #slice) then
				return dlen, "delim"
			end
		end

		local expand = false
		for _, re in ipairs(compiled.token_regexes) do
			local wlen = M.count_vim_regex(slice, re)
			if wlen > 0 then
				if full or wlen < #slice then
					return wlen, "word"
				end
				-- Token touched window boundary; expand window and re-match.
				expand = true
				break
			end
		end

		if expand then
			win = win * 2
		else
			-- Single UTF-8 character fallback (punctuation or symbol).
			local char_end = M.utf8_char_end(line, pos - 1)
			return math.max(1, char_end - (pos - 1)), "punct"
		end
	end
end

--- Tokenizes `line[range_start..range_end]` (1-indexed inclusive) in O(range) time.
---@param line string
---@param range_start integer
---@param range_end integer
---@param cfg table
---@return table[]
local function tokenize_range(line, range_start, range_end, cfg)
	local tokens = {}
	local pos = range_start
	while pos <= range_end do
		local matched_len, kind = match_token_at(line, pos, range_end, cfg)
		table.insert(tokens, {
			start_col = pos - 1,
			end_col = pos - 1 + matched_len,
			kind = kind,
		})
		pos = pos + matched_len
	end
	return tokens
end

--- Tokenizes an entire line into subword/delimiter/space spans in O(N) time.
---@param line string
---@param cfg table
---@return table[]
function M.tokenize_line(line, cfg)
	return tokenize_range(line, 1, #line, cfg)
end

--- Finds a safe local byte range `[r_start, r_end]` (1-indexed inclusive) around 0-indexed `col0`
--- by expanding outward to whitespace boundaries (or at least `MATCH_WINDOW` bytes).
---@param line string
---@param col0 integer
---@param need_left boolean
---@param need_right boolean
---@return integer, integer
local function local_token_window(line, col0, need_left, need_right)
	local len = #line
	local pos = math.max(1, math.min(col0 + 1, len))

	local r_start = pos
	if need_left then
		-- Step back past any non-space word, then past spaces, then one more word so previous token is complete.
		local i = pos
		local limit = math.max(1, pos - MATCH_WINDOW)
		while i > limit and not is_ascii_space(line:byte(i - 1)) do
			i = i - 1
		end
		while i > limit and is_ascii_space(line:byte(i - 1)) do
			i = i - 1
		end
		while i > limit and not is_ascii_space(line:byte(i - 1)) do
			i = i - 1
		end
		r_start = (i <= 1) and 1 or snap_utf8_start(line, i)
	end

	local r_end = pos
	if need_right then
		local i = pos
		local limit = math.min(len, pos + MATCH_WINDOW)
		while i < limit and not is_ascii_space(line:byte(i)) do
			i = i + 1
		end
		while i < limit and is_ascii_space(line:byte(i)) do
			i = i + 1
		end
		while i < limit and not is_ascii_space(line:byte(i)) do
			i = i + 1
		end
		r_end = (i >= len) and len or snap_utf8_end(line, i)
	end

	return r_start, r_end
end

--- O(1) lookup for the next non-space token start after `col0` on `line`.
---@param line string
---@param col0 integer
---@param cfg table
---@return integer|nil
function M.next_subword_col(line, col0, cfg)
	local len = #line
	if len == 0 or col0 >= len then
		return nil
	end
	local r_start, r_end = local_token_window(line, col0, true, true)
	local tokens = tokenize_range(line, r_start, r_end, cfg)
	for _, tok in ipairs(tokens) do
		if tok.start_col > col0 and tok.kind ~= "space" then
			return tok.start_col
		end
	end
	-- If the next non-space token is past the local window, scan forward past spaces directly.
	local pos = r_end + 1
	while pos <= len and is_ascii_space(line:byte(pos)) do
		pos = pos + 1
	end
	if pos <= len then
		return pos - 1
	end
	return nil
end

--- O(1) lookup for the previous non-space token start before `col0` on `line`.
---@param line string
---@param col0 integer
---@param cfg table
---@return integer|nil
function M.prev_subword_col(line, col0, cfg)
	local len = #line
	if len == 0 or col0 <= 0 then
		return nil
	end
	-- Skip any spaces immediately before col0 first so we anchor on the preceding word.
	local anchor = math.min(col0, len)
	while anchor > 1 and is_ascii_space(line:byte(anchor)) do
		anchor = anchor - 1
	end
	local r_start, r_end = local_token_window(line, anchor - 1, true, true)
	local tokens = tokenize_range(line, r_start, r_end, cfg)
	for i = #tokens, 1, -1 do
		local tok = tokens[i]
		if tok.start_col < col0 and tok.kind ~= "space" then
			return tok.start_col
		end
	end
	return nil
end

--- Finds the `[start_col, end_col)` (0-based, end exclusive) of the subword at `col0` in O(1) time.
---@param line string
---@param col0 integer
---@param cfg table
---@param around? boolean
---@return integer|nil, integer|nil
function M.find_subword_bounds(line, col0, cfg, around)
	local len = #line
	if len == 0 then
		return nil, nil
	end

	local r_start, r_end = local_token_window(line, col0, true, true)
	local tokens = tokenize_range(line, r_start, r_end, cfg)
	if #tokens == 0 then
		return nil, nil
	end

	local idx = nil
	for i, tok in ipairs(tokens) do
		if col0 >= tok.start_col and col0 < tok.end_col then
			idx = i
			break
		end
	end
	if not idx then
		idx = #tokens
	end

	-- If cursor is on space/delim/punct, scan forward for the next word token.
	if tokens[idx].kind ~= "word" then
		for i = idx + 1, #tokens do
			if tokens[i].kind == "word" then
				idx = i
				break
			end
		end
	end

	local tok = tokens[idx]
	local start_col = tok.start_col
	local end_col = tok.end_col

	if around then
		local next_tok = tokens[idx + 1]
		local prev_tok = tokens[idx - 1]
		if next_tok and (next_tok.kind == "delim" or next_tok.kind == "space") then
			end_col = next_tok.end_col
		elseif prev_tok and (prev_tok.kind == "delim" or prev_tok.kind == "space") then
			start_col = prev_tok.start_col
		end
	end

	return start_col, end_col
end

return M
