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

---@param b integer|nil
---@return boolean
local function is_ascii_upper(b)
	return b ~= nil and b >= 65 and b <= 90
end

---@param b integer|nil
---@return boolean
local function is_ascii_lower(b)
	return b ~= nil and b >= 97 and b <= 122
end

---@param b integer|nil
---@return boolean
local function is_ascii_digit(b)
	return b ~= nil and b >= 48 and b <= 57
end

---@param b integer|nil
---@return boolean
local function is_ascii_punct(b)
	return b ~= nil
		and (
			(b >= 33 and b <= 47)
			or (b >= 58 and b <= 64)
			or (b >= 91 and b <= 96)
			or (b >= 123 and b <= 126)
		)
end

---@param b integer|nil
---@return boolean
local function is_non_ascii(b)
	return b ~= nil and b >= 0x80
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

--- Snaps a 0-indexed byte offset backward to the start byte of its UTF-8 character.
---@param line string
---@param col0 integer
---@return integer
function M.utf8_char_start(line, col0)
	if #line == 0 or col0 <= 0 then
		return 0
	end
	local c = math.min(col0, #line - 1)
	while c > 0 do
		local b = line:byte(c + 1)
		if not b or b < 0x80 or b >= 0xC0 then
			break
		end
		c = c - 1
	end
	return c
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

---@param line string
---@return boolean
local function is_blank_line(line)
	local len = #line
	if len == 0 then
		return true
	end
	return M.count_spaces_at(line, 1, config_mod.direction.right) == len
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
---@param compiled? table
---@param need_slice? boolean
---@return string|nil, integer, integer
function M.eat_empty_lines(bufnr, text, row, col, direction, compiled, need_slice)
	local want_slice = need_slice ~= false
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
			return want_slice and text:sub(1, col) or text, row, col
		end
	else
		col = col + space_count
		if col <= #text then
			return want_slice and text:sub(col) or text, row, col
		end
	end

	-- Batched line fetching to avoid 1 API call per empty line.
	if direction == config_mod.direction.right then
		local cur = row + 1
		while cur < rows do
			local chunk_end = math.min(cur + LINE_CHUNK, rows)
			local chunk = vim.api.nvim_buf_get_lines(bufnr, cur, chunk_end, false)
			for i, l in ipairs(chunk) do
				if not is_blank_line(l) then
					row = cur + i - 1
					local s_count = M.count_spaces_at(l, 1, direction)
					col = 1 + s_count
					return want_slice and l:sub(col) or l, row, col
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
				if not is_blank_line(l) then
					row = chunk_start + i - 1
					local s_count = M.count_spaces_at(l, #l, direction)
					col = #l - s_count
					return want_slice and l:sub(1, col) or l, row, col
				end
			end
			cur = chunk_start - 1
		end
		return "", 0, 0
	end
end

--- Populates `context.lookup_line` (raw line + position, without slicing the whole line).
---@param bufnr integer
---@param context table
---@param compiled? table
---@return boolean
local function ensure_lookup_line(bufnr, context, compiled)
	if context.lookup_line.text ~= nil then
		return true
	end
	if not context.lookup_line.valid then
		return false
	end

	local opp = config_mod.opposite[context.direction]
	local lookup_col = context.line.col + config_mod.direction_step[opp]
	local target_line, row, col = M.eat_empty_lines(bufnr, context.line.text, context.line.row, lookup_col, opp, compiled, false)

	if not target_line then
		context.lookup_line.valid = false
		return false
	end

	context.lookup_line.text = target_line
	context.lookup_line.row = row
	context.lookup_line.col = col
	return true
end

---@param context table
---@return string
local function get_lookup_slice(context)
	local slice = context.lookup_line.slice
	if slice == nil then
		local opp = config_mod.opposite[context.direction]
		local ltext = context.lookup_line.text
		local lcol = context.lookup_line.col
		if opp == config_mod.direction.left then
			slice = ltext:sub(1, lcol)
		else
			slice = ltext:sub(lcol)
		end
		context.lookup_line.slice = slice
	end
	return slice
end

---@param context table
---@param left_count integer
---@param right_count integer
---@return table
local function build_pair_edit(context, left_count, right_count)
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

---@param text string
---@param col integer
---@param literal string
---@param direction string
---@return boolean
local function matches_literal_at(text, col, literal, direction)
	local llen = #literal
	if llen == 0 then
		return false
	end
	if direction == config_mod.direction.left then
		if col < llen then
			return false
		end
		if llen == 1 then
			return text:byte(col) == literal:byte(1)
		end
		return text:sub(col - llen + 1, col) == literal
	else
		if col + llen - 1 > #text then
			return false
		end
		if llen == 1 then
			return text:byte(col) == literal:byte(1)
		end
		return text:sub(col, col + llen - 1) == literal
	end
end

--- O(|pair|) literal pair matcher without full-line slicing or Lua pattern matching.
---@param bufnr integer
---@param context table
---@param raw_left string
---@param raw_right string
---@param compiled? table
---@return table|nil
function M.match_pair_literal(bufnr, context, raw_left, raw_right, compiled)
	local cur_lit, opp_lit = raw_left, raw_right
	if context.direction == config_mod.direction.right then
		cur_lit, opp_lit = raw_right, raw_left
	end

	if not matches_literal_at(context.line.text, context.line.col, cur_lit, context.direction) then
		return nil
	end

	if not ensure_lookup_line(bufnr, context, compiled) then
		return nil
	end

	local opp = config_mod.opposite[context.direction]
	if not matches_literal_at(context.lookup_line.text, context.lookup_line.col, opp_lit, opp) then
		return nil
	end

	return build_pair_edit(context, #cur_lit, #opp_lit)
end

--- Checks if a pattern-based pair/rule matches at the current context and returns the edit range if matched.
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

	if not ensure_lookup_line(bufnr, context, compiled) then
		return nil
	end

	local right_count = M.count_pattern(get_lookup_slice(context), right_pattern)
	if right_count <= 0 then
		return nil
	end

	return build_pair_edit(context, left_count, right_count)
end

--- Matches a literal delimiter ending at 1-indexed `col` (left) or starting at 1-indexed `pos` (right).
---@param line string
---@param col integer
---@param dlist string[]
---@return integer
local function match_delim_left_bare(line, col, dlist)
	if col < 1 then
		return 0
	end
	local b = line:byte(col)
	for _, d in ipairs(dlist) do
		local dlen = #d
		if dlen == 1 then
			if b == d:byte(1) then
				return 1
			end
		elseif col >= dlen and line:sub(col - dlen + 1, col) == d then
			return dlen
		end
	end
	return 0
end

---@param line string
---@param pos integer
---@param limit integer
---@param dlist string[]
---@return integer
local function match_delim_right_bare(line, pos, limit, dlist)
	if pos > limit then
		return 0
	end
	local b = line:byte(pos)
	for _, d in ipairs(dlist) do
		local dlen = #d
		if dlen == 1 then
			if b == d:byte(1) then
				return 1
			end
		elseif pos + dlen - 1 <= limit and line:sub(pos, pos + dlen - 1) == d then
			return dlen
		end
	end
	return 0
end

---@param line string
---@param col integer
---@param direction string
---@param cfg table
---@return integer
local function match_delimiter_at(line, col, direction, cfg)
	local dlist = cfg._compiled.delimiters_list
	if not dlist then
		return 0
	end

	if direction == config_mod.direction.left then
		local space_len = 0
		local pos = col
		if cfg.allow_surrounding_space and pos >= 1 and is_ascii_space(line:byte(pos)) then
			space_len = 1
			pos = pos - 1
		end
		local dlen = match_delim_left_bare(line, pos, dlist)
		if dlen > 0 then
			return dlen + space_len
		end
	else
		local len = #line
		local space_len = 0
		local pos = col
		if cfg.allow_surrounding_space and pos <= len and is_ascii_space(line:byte(pos)) then
			space_len = 1
			pos = pos + 1
		end
		local dlen = match_delim_right_bare(line, pos, len, dlist)
		if dlen > 0 then
			return dlen + space_len
		end
	end

	return 0
end

--- Attempts to extend a matched subword count by one adjacent delimiter when `consume_delimiter` is enabled.
---@param line string
---@param col integer
---@param count integer
---@param direction string
---@param cfg table
---@return integer
local function maybe_consume_delimiter_at(line, col, count, direction, cfg)
	if not cfg.consume_delimiter then
		return count
	end
	local dlist = cfg._compiled.delimiters_list
	if not dlist then
		return count
	end

	if direction == config_mod.direction.left then
		local dlen = match_delim_left_bare(line, col - count, dlist)
		if dlen > 0 then
			return count + dlen
		end
	else
		local dlen = match_delim_right_bare(line, col + count, #line, dlist)
		if dlen > 0 then
			return count + dlen
		end
	end

	return count
end

---@param slice string
---@param count integer
---@param direction string
---@param cfg table
---@return integer
local function maybe_consume_delimiter(slice, count, direction, cfg)
	if not cfg.consume_delimiter then
		return count
	end
	local dlist = cfg._compiled.delimiters_list
	if not dlist then
		return count
	end

	if direction == config_mod.direction.left then
		local dlen = match_delim_left_bare(slice, #slice - count, dlist)
		if dlen > 0 then
			return count + dlen
		end
	else
		local dlen = match_delim_right_bare(slice, count + 1, #slice, dlist)
		if dlen > 0 then
			return count + dlen
		end
	end

	return count
end

--- Fast pure-Lua ASCII subword scanner going right from 1-indexed `pos` within `line[1..limit]`.
--- Returns matched length (>= 0), or `nil` if a non-ASCII byte is encountered (caller falls back to `vim.regex`).
---@param line string
---@param pos integer
---@param limit integer
---@param split_acronym boolean
---@return integer|nil
local function match_ascii_token_right(line, pos, limit, split_acronym)
	if pos > limit then
		return 0
	end
	local b = line:byte(pos)
	if is_non_ascii(b) then
		return nil
	end

	if is_ascii_digit(b) then
		local i = pos + 1
		while i <= limit and is_ascii_digit(line:byte(i)) do
			i = i + 1
		end
		if i <= limit and is_non_ascii(line:byte(i)) then
			return nil
		end
		return i - pos
	end

	if is_ascii_upper(b) then
		local i = pos + 1
		while i <= limit and is_ascii_upper(line:byte(i)) do
			i = i + 1
		end
		local next_b = (i <= limit) and line:byte(i) or nil
		if is_non_ascii(next_b) then
			return nil
		end
		local u_len = i - pos
		if u_len >= 2 then
			if split_acronym and is_ascii_lower(next_b) then
				return u_len - 1
			end
			return u_len
		end
		-- Single uppercase letter: check for `[A-Z][a-z]+[0-9]?`
		if is_ascii_lower(next_b) then
			local j = i + 1
			while j <= limit and is_ascii_lower(line:byte(j)) do
				j = j + 1
			end
			if j <= limit and is_non_ascii(line:byte(j)) then
				return nil
			end
			if j <= limit and is_ascii_digit(line:byte(j)) then
				j = j + 1
				if j <= limit and is_non_ascii(line:byte(j)) then
					return nil
				end
			end
			return j - pos
		end
		return 1
	end

	if is_ascii_lower(b) then
		local j = pos + 1
		while j <= limit and is_ascii_lower(line:byte(j)) do
			j = j + 1
		end
		if j <= limit and is_non_ascii(line:byte(j)) then
			return nil
		end
		if j <= limit and is_ascii_digit(line:byte(j)) then
			j = j + 1
			if j <= limit and is_non_ascii(line:byte(j)) then
				return nil
			end
		end
		return j - pos
	end

	return 0
end

--- Fast pure-Lua ASCII subword scanner going left ending at 1-indexed `col`.
--- Returns matched length (>= 0), or `nil` if a non-ASCII byte is encountered.
---@param line string
---@param col integer
---@param allow_space boolean
---@return integer|nil
local function match_ascii_subword_left(line, col, allow_space)
	local space_len = 0
	local end_pos = col
	if allow_space and end_pos >= 1 and is_ascii_space(line:byte(end_pos)) then
		space_len = 1
		end_pos = end_pos - 1
	end
	if end_pos < 1 then
		return 0
	end

	local b = line:byte(end_pos)
	if is_non_ascii(b) then
		return nil
	end

	if is_ascii_digit(b) then
		local i = end_pos - 1
		while i >= 1 and is_ascii_digit(line:byte(i)) do
			i = i - 1
		end
		if i >= 1 and is_non_ascii(line:byte(i)) then
			return nil
		end
		local d_len = end_pos - i
		if d_len >= 2 then
			return d_len + space_len
		end
		-- Single digit: check if preceded by `[A-Z]?[a-z]+`
		if i >= 1 and is_ascii_lower(line:byte(i)) then
			local j = i - 1
			while j >= 1 and is_ascii_lower(line:byte(j)) do
				j = j - 1
			end
			if j >= 1 and is_ascii_upper(line:byte(j)) then
				j = j - 1
			end
			if j >= 1 and is_non_ascii(line:byte(j)) then
				return nil
			end
			return (end_pos - j) + space_len
		end
		return 1 + space_len
	end

	if is_ascii_upper(b) then
		local i = end_pos - 1
		while i >= 1 and is_ascii_upper(line:byte(i)) do
			i = i - 1
		end
		if i >= 1 and is_non_ascii(line:byte(i)) then
			return nil
		end
		return (end_pos - i) + space_len
	end

	if is_ascii_lower(b) then
		local i = end_pos - 1
		while i >= 1 and is_ascii_lower(line:byte(i)) do
			i = i - 1
		end
		if i >= 1 and is_ascii_upper(line:byte(i)) then
			i = i - 1
		end
		if i >= 1 and is_non_ascii(line:byte(i)) then
			return nil
		end
		return (end_pos - i) + space_len
	end

	return 0
end

---@param line string
---@param col integer
---@param allow_space boolean
---@param split_acronym boolean
---@return integer|nil
local function match_ascii_subword_right(line, col, allow_space, split_acronym)
	local len = #line
	local space_len = 0
	local pos = col
	if allow_space and pos <= len and is_ascii_space(line:byte(pos)) then
		space_len = 1
		pos = pos + 1
	end
	if pos > len then
		return 0
	end
	local wlen = match_ascii_token_right(line, pos, len, split_acronym)
	if wlen == nil then
		return nil
	end
	if wlen == 0 then
		return 0
	end
	return wlen + space_len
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
	local is_right = context.direction == config_mod.direction.right
	if cfg.disable_right and is_right then
		return nil
	end

	local store = store_mod.get()
	local config_filetype = store.filetypes[filetype]
	local compiled = cfg._compiled

	if config_filetype then
		for _, index in ipairs(config_filetype.pairs) do
			if not context.lookup_line.valid then
				break
			end
			local item = store.pairs.ft[index]
			if not (item.disable_right and is_right) then
				local edit
				if item.raw then
					edit = M.match_pair_literal(bufnr, context, item.raw.left, item.raw.right, compiled)
				else
					edit = M.match_pair(bufnr, context, item.pattern.left, item.pattern.right, compiled)
				end
				if edit then
					return edit
				end
			end
		end
	end

	for _, item in ipairs(store.pairs.default) do
		if not context.lookup_line.valid then
			break
		end
		if not (item.disable_right and is_right) and not store_mod.in_ignore_list(item, filetype) then
			local edit
			if item.raw then
				edit = M.match_pair_literal(bufnr, context, item.raw.left, item.raw.right, compiled)
			else
				edit = M.match_pair(bufnr, context, item.pattern.left, item.pattern.right, compiled)
			end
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
				local edit
				if item.raw then
					edit = M.match_pair_literal(bufnr, context, item.raw.left, item.raw.right, compiled)
				else
					edit = M.match_pair(bufnr, context, item.pattern.left, item.pattern.right, compiled)
				end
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
	local cur_byte = line:byte(col)
	local is_punctuation = is_ascii_punct(cur_byte)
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

	local is_space = is_ascii_space(cur_byte)
	local min_count = (is_space and cfg.allow_surrounding_space and 1) or 0

	-- Custom delimiters take precedence over generic punctuation when explicitly configured.
	if compiled.delimiters_list then
		local dcount = match_delimiter_at(line, col, direction, cfg)
		if dcount > min_count then
			return make_line_edit(context, dcount)
		end
	end

	-- Fast byte-level punctuation check (avoids running regexes on normal word chars).
	local punct_pos = col
	local punct_space = 0
	local check_punct = is_punctuation
	if not check_punct and is_space and cfg.allow_surrounding_space then
		local adj = is_right and (col + 1) or (col - 1)
		if adj >= 1 and adj <= #line and is_ascii_punct(line:byte(adj)) then
			check_punct = true
			punct_pos = adj
			punct_space = 1
		end
	end

	if check_punct then
		if cfg.multi_punctuation then
			local allowed = compiled.allowed_multi_punctuation_bytes[direction]
			local count = 0
			if is_right then
				local len = #line
				local i = punct_pos
				while i <= len and allowed[line:byte(i)] do
					count = count + 1
					i = i + 1
				end
			else
				local i = punct_pos
				while i >= 1 and allowed[line:byte(i)] do
					count = count + 1
					i = i - 1
				end
			end
			if count > 0 then
				return make_line_edit(context, count + punct_space)
			end
		end
		return make_line_edit(context, 1 + punct_space)
	end

	-- Fast pure-Lua ASCII subword path; falls back to vim.regex only for UTF-8 or custom defaults.
	if not compiled.use_custom_defaults then
		local ascii_count
		if is_right then
			ascii_count = match_ascii_subword_right(line, col, cfg.allow_surrounding_space, cfg.split_acronym)
		else
			ascii_count = match_ascii_subword_left(line, col, cfg.allow_surrounding_space)
		end
		if ascii_count ~= nil then
			if ascii_count > min_count then
				ascii_count = maybe_consume_delimiter_at(line, col, ascii_count, direction, cfg)
				return make_line_edit(context, ascii_count)
			end
			-- Definite non-match on ASCII (e.g. spaces); skip regex fallback.
			local space_count = M.count_spaces_at(line, col, direction)
			if space_count > 0 then
				return make_line_edit(context, space_count)
			end
			return nil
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

	if compiled.delimiters_list then
		local dlen = match_delim_right_bare(line, pos, limit, compiled.delimiters_list)
		if dlen > 0 then
			return dlen, "delim"
		end
	end

	-- Fast ASCII path (zero allocations, zero vim.regex calls).
	local ascii_len = match_ascii_token_right(line, pos, limit, cfg.split_acronym)
	if ascii_len ~= nil then
		if ascii_len > 0 then
			return ascii_len, "word"
		end
		return 1, "punct"
	end

	-- UTF-8 fallback via vim.regex in a bounded window.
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

---@param tok table
---@param cfg table
---@return boolean
local function is_navigable(tok, cfg)
	if tok.kind == "space" then
		return false
	end
	if cfg.skip_delimiters and tok.kind == "delim" then
		return false
	end
	return true
end

--- Finds a safe local byte range `[r_start, r_end]` (1-indexed inclusive) around 0-indexed `col0`
--- by expanding outward to whitespace boundaries within `win` bytes.
---@param line string
---@param col0 integer
---@param need_left boolean
---@param need_right boolean
---@param win? integer
---@return integer r_start, integer r_end, boolean hit_left_cap, boolean hit_right_cap
local function local_token_window(line, col0, need_left, need_right, win)
	local len = #line
	local pos = math.max(1, math.min(col0 + 1, len))
	local window = win or MATCH_WINDOW

	local r_start = pos
	local hit_left_cap = false
	if need_left then
		local i = pos
		local limit = math.max(1, pos - window)
		while i > limit and not is_ascii_space(line:byte(i - 1)) do
			i = i - 1
		end
		while i > limit and is_ascii_space(line:byte(i - 1)) do
			i = i - 1
		end
		while i > limit and not is_ascii_space(line:byte(i - 1)) do
			i = i - 1
		end
		if i == limit and i > 1 and not is_ascii_space(line:byte(i - 1)) then
			hit_left_cap = true
		end
		r_start = (i <= 1) and 1 or snap_utf8_start(line, i)
	end

	local r_end = pos
	local hit_right_cap = false
	if need_right then
		local i = pos
		local limit = math.min(len, pos + window)
		while i < limit and not is_ascii_space(line:byte(i)) do
			i = i + 1
		end
		while i < limit and is_ascii_space(line:byte(i)) do
			i = i + 1
		end
		while i < limit and not is_ascii_space(line:byte(i)) do
			i = i + 1
		end
		if i == limit and i < len and not is_ascii_space(line:byte(i + 1)) then
			hit_right_cap = true
		end
		r_end = (i >= len) and len or snap_utf8_end(line, i)
	end

	return r_start, r_end, hit_left_cap, hit_right_cap
end

--- O(1) lookup for the next navigable token start after `col0` on `line`, expanding window if a token exceeds `MATCH_WINDOW`.
---@param line string
---@param col0 integer
---@param cfg table
---@return integer|nil
function M.next_subword_col(line, col0, cfg)
	local len = #line
	if len == 0 or col0 >= len then
		return nil
	end

	local win = MATCH_WINDOW
	while true do
		local r_start, r_end, hit_left_cap, hit_right_cap = local_token_window(line, col0, true, true, win)
		local tokens = tokenize_range(line, r_start, r_end, cfg)
		for i, tok in ipairs(tokens) do
			if tok.start_col > col0 and is_navigable(tok, cfg) then
				-- If the token started at a clamped left edge or touches a clamped right edge, re-check with a larger window.
				if not (hit_left_cap and i == 1) then
					return tok.start_col
				end
			end
		end
		if hit_right_cap or hit_left_cap then
			win = win * 2
		else
			-- Next navigable token is past the whitespace after r_end; jump to first non-space and tokenize there.
			local pos = r_end + 1
			while pos <= len and is_ascii_space(line:byte(pos)) do
				pos = pos + 1
			end
			if pos > len then
				return nil
			end
			if not cfg.skip_delimiters then
				return pos - 1
			end
			-- With skip_delimiters, advance col0 past the spaces and check the token at `pos - 1`.
			col0 = pos - 2
			win = MATCH_WINDOW
		end
	end
end

--- O(1) lookup for the previous navigable token start before `col0` on `line`, expanding window if a token exceeds `MATCH_WINDOW`.
---@param line string
---@param col0 integer
---@param cfg table
---@return integer|nil
function M.prev_subword_col(line, col0, cfg)
	local len = #line
	if len == 0 or col0 <= 0 then
		return nil
	end

	local anchor = math.min(col0, len)
	while anchor > 1 and is_ascii_space(line:byte(anchor)) do
		anchor = anchor - 1
	end

	local win = MATCH_WINDOW
	while true do
		local r_start, r_end, hit_left_cap, _ = local_token_window(line, anchor - 1, true, true, win)
		local tokens = tokenize_range(line, r_start, r_end, cfg)
		for i = #tokens, 1, -1 do
			local tok = tokens[i]
			if tok.start_col < col0 and is_navigable(tok, cfg) then
				if hit_left_cap and i == 1 then
					break
				end
				return tok.start_col
			end
		end
		if hit_left_cap then
			win = win * 2
		elseif r_start > 1 then
			-- All tokens in window were skipped (e.g. delimiters); step back before r_start.
			anchor = r_start - 1
			while anchor > 1 and is_ascii_space(line:byte(anchor)) do
				anchor = anchor - 1
			end
			if anchor <= 1 and is_ascii_space(line:byte(1)) then
				return nil
			end
			win = MATCH_WINDOW
		else
			return nil
		end
	end
end

--- O(1) lookup for the end (start byte of last character) of the current or next navigable subword on `line`.
---@param line string
---@param col0 integer
---@param cfg table
---@return integer|nil
function M.end_subword_col(line, col0, cfg)
	local len = #line
	if len == 0 or col0 >= len then
		return nil
	end

	local win = MATCH_WINDOW
	while true do
		local r_start, r_end, hit_left_cap, hit_right_cap = local_token_window(line, col0, true, true, win)
		local tokens = tokenize_range(line, r_start, r_end, cfg)
		for i, tok in ipairs(tokens) do
			if is_navigable(tok, cfg) then
				local tok_last = M.utf8_char_start(line, tok.end_col - 1)
				if tok_last > col0 then
					if hit_right_cap and i == #tokens then
						break
					end
					return tok_last
				end
			end
		end
		if hit_right_cap or hit_left_cap then
			win = win * 2
		else
			local pos = r_end + 1
			while pos <= len and is_ascii_space(line:byte(pos)) do
				pos = pos + 1
			end
			if pos > len then
				return nil
			end
			col0 = pos - 2
			win = MATCH_WINDOW
		end
	end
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

	local win = MATCH_WINDOW
	while true do
		local r_start, r_end, hit_left_cap, hit_right_cap = local_token_window(line, col0, true, true, win)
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

		-- If the selected token (or its `around` neighbor) touches a clamped boundary, expand the window.
		local need_expand = (hit_left_cap and idx <= 2) or (hit_right_cap and idx >= #tokens - 1)
		if need_expand then
			win = win * 2
		else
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
	end
end

return M
