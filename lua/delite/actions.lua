local config_mod = require("delite.config")
local matcher = require("delite.matcher")

local M = {}

local TERMCODES = {
	[config_mod.keys.bs] = vim.api.nvim_replace_termcodes(config_mod.keys.bs, true, false, true),
	[config_mod.keys.del] = vim.api.nvim_replace_termcodes(config_mod.keys.del, true, false, true),
	[config_mod.keys.x] = vim.api.nvim_replace_termcodes(config_mod.keys.x, true, false, true),
}

local function is_ascii_punct(b)
	return b ~= nil
		and (
			(b >= 33 and b <= 47)
			or (b >= 58 and b <= 64)
			or (b >= 91 and b <= 96)
			or (b >= 123 and b <= 126)
		)
end

local function is_modifiable(bufnr)
	return vim.bo[bufnr].modifiable and not vim.bo[bufnr].readonly
end

local function insert_undo(cfg)
	if not cfg.disable_undo and vim.fn.mode() == "i" then
		vim.o.undolevels = vim.o.undolevels
	end
end

---@param bufnr integer
---@param text string
---@param row integer
---@param col integer
---@param direction string
---@param separator string
---@param cfg table
---@return integer, integer
local function consume_spaces_and_lines(bufnr, text, row, col, direction, separator, cfg)
	local line, new_row, new_col = matcher.eat_empty_lines(bufnr, text, row, col, direction, cfg._compiled, false)

	if not line then
		return -1, -1
	end

	local left_row, left_col, right_row, right_col = matcher.get_range_lines(row, col, new_row, new_col, direction)

	if direction == config_mod.direction.right then
		left_col = left_col - 1
		right_col = right_col - 1
	end
	insert_undo(cfg)
	vim.api.nvim_buf_set_text(bufnr, left_row, left_col, right_row, right_col, { separator })

	return left_row, left_col
end

---@param row integer
---@param opts? table
---@param cfg table
function M.join_line(row, opts, cfg)
	local bufnr = vim.api.nvim_get_current_buf()
	if not is_modifiable(bufnr) then
		return
	end

	opts = opts or {}
	local sep = opts.separator or cfg.join_line.separator or ""
	local times = opts.times or cfg.join_line.times or 1
	local count = opts.count or vim.v.count1
	local separator = string.rep(sep, times)

	for _ = 1, count do
		local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]
		if not line then
			break
		end
		local new_row = consume_spaces_and_lines(bufnr, line, row, #line + 1, config_mod.direction.right, separator, cfg)
		if new_row < 0 then
			break
		end
	end
end

---@param row integer
---@param col integer
---@param direction string
---@param cfg table
---@param is_normal? boolean
---@return { [1]: integer, [2]: integer }|nil
function M.delete_word(row, col, direction, cfg, is_normal)
	local bufnr = vim.api.nvim_get_current_buf()
	if not is_modifiable(bufnr) then
		return nil
	end

	local line = vim.api.nvim_get_current_line()
	local context = {
		direction = direction,
		line = {
			text = line,
			slice = nil, -- Computed lazily only when custom rules/patterns need it.
			row = row,
			col = col,
		},
		lookup_line = {
			valid = true,
		},
	}

	if col == 0 or col > #line then
		if cfg.delete_blank_lines_until_non_whitespace then
			local new_row, new_col = consume_spaces_and_lines(bufnr, line, row, col, direction, "", cfg)
			if new_row >= 0 then
				return { new_row, new_col }
			end
			return nil
		elseif not is_normal then
			local key = (direction == config_mod.direction.left and config_mod.keys.bs) or config_mod.keys.del
			vim.api.nvim_feedkeys(TERMCODES[key], "n", false)
		end
		return nil
	end

	local filetype = vim.bo[bufnr].filetype
	local edit = matcher.find_word_edit(bufnr, context, filetype, cfg)
	if edit then
		insert_undo(cfg)
		vim.api.nvim_buf_set_text(bufnr, edit.start_row, edit.start_col, edit.end_row, edit.end_col, {})
		return { edit.new_row, edit.new_col }
	end

	return nil
end

---@param key string
---@param row integer
---@param col integer
---@param direction string
---@param cfg table
function M.delete(key, row, col, direction, cfg)
	local bufnr = vim.api.nvim_get_current_buf()
	if not is_modifiable(bufnr) then
		return
	end

	local line = vim.api.nvim_get_current_line()

	if is_ascii_punct(line:byte(col)) then
		local filetype = vim.bo[bufnr].filetype
		local context = {
			direction = direction,
			line = {
				text = line,
				slice = nil,
				row = row,
				col = col,
			},
			lookup_line = {
				valid = true,
			},
		}

		local edit = matcher.find_pair_edit(bufnr, context, filetype, cfg)
		if edit then
			insert_undo(cfg)
			vim.api.nvim_buf_set_text(bufnr, edit.start_row, edit.start_col, edit.end_row, edit.end_col, {})
			return
		end
	end

	local termcode = TERMCODES[key] or vim.api.nvim_replace_termcodes(key, true, false, true)
	vim.api.nvim_feedkeys(termcode, "n", true)
end

---@param cfg table
---@param direction string
---@param count? integer
local function delete_char_or_pair_normal(cfg, direction, count)
	local bufnr = vim.api.nvim_get_current_buf()
	if not is_modifiable(bufnr) then
		return
	end

	local times = count or 1
	local is_left = direction == config_mod.direction.left
	local filetype = vim.bo[bufnr].filetype

	for _ = 1, times do
		local row, col = unpack(vim.api.nvim_win_get_cursor(0))
		local line = vim.api.nvim_get_current_line()
		if #line == 0 then
			break
		end

		local target_col = is_left and matcher.utf8_char_end(line, col) or (col + 1)
		local deleted = false

		if is_ascii_punct(line:byte(target_col)) then
			local context = {
				direction = direction,
				line = {
					text = line,
					slice = nil,
					row = row - 1,
					col = target_col,
				},
				lookup_line = {
					valid = true,
				},
			}
			local edit = matcher.find_pair_edit(bufnr, context, filetype, cfg)
			if edit then
				vim.api.nvim_buf_set_text(bufnr, edit.start_row, edit.start_col, edit.end_row, edit.end_col, {})
				local updated = vim.api.nvim_buf_get_lines(bufnr, edit.new_row, edit.new_row + 1, false)[1] or ""
				local cur_col = (#updated > 0) and matcher.utf8_char_start(updated, math.min(edit.new_col, #updated - 1)) or 0
				vim.api.nvim_win_set_cursor(0, { edit.new_row + 1, cur_col })
				deleted = true
			end
		end

		if not deleted then
			local char_start = matcher.utf8_char_start(line, col)
			local char_end = matcher.utf8_char_end(line, char_start)
			vim.api.nvim_buf_set_text(bufnr, row - 1, char_start, row - 1, char_end, {})
			local updated = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1] or ""
			local cur_col = (#updated > 0) and matcher.utf8_char_start(updated, math.min(char_start, #updated - 1)) or 0
			vim.api.nvim_win_set_cursor(0, { row, cur_col })
		end
	end
end

---@param cfg table
---@param count? integer
function M.previous_normal(cfg, count)
	delete_char_or_pair_normal(cfg, config_mod.direction.left, count)
end

---@param cfg table
---@param count? integer
function M.next_normal(cfg, count)
	delete_char_or_pair_normal(cfg, config_mod.direction.right, count)
end

---@param cfg table
---@param count? integer
function M.previous_word_normal(cfg, count)
	local times = count or 1
	for _ = 1, times do
		local row, col = unpack(vim.api.nvim_win_get_cursor(0))
		local line = vim.api.nvim_get_current_line()
		local target_col = (col == 0 and 0) or matcher.utf8_char_end(line, col)
		local new_pos = M.delete_word(row - 1, target_col, config_mod.direction.left, cfg, true)

		if new_pos then
			local new_row, new_col = new_pos[1], new_pos[2]
			local updated_line = vim.api.nvim_buf_get_lines(0, new_row, new_row + 1, false)[1] or ""
			if new_col > 0 and #updated_line > 0 then
				local target = matcher.utf8_char_start(updated_line, math.min(new_col - 1, #updated_line - 1))
				vim.api.nvim_win_set_cursor(0, { new_row + 1, target })
			else
				vim.api.nvim_win_set_cursor(0, { new_row + 1, 0 })
			end
		end
	end
end

---@param cfg table
---@param count? integer
function M.next_word_normal(cfg, count)
	local times = count or 1
	for _ = 1, times do
		local row, col = unpack(vim.api.nvim_win_get_cursor(0))
		local line = vim.api.nvim_get_current_line()
		local line_len = #line
		local target_col = col + 1
		if line_len == 0 or matcher.utf8_char_end(line, col) >= line_len then
			target_col = line_len + 1
		end

		local new_pos = M.delete_word(row - 1, target_col, config_mod.direction.right, cfg, true)

		if new_pos then
			local new_row, new_col = new_pos[1], new_pos[2]
			local updated_line = vim.api.nvim_buf_get_lines(0, new_row, new_row + 1, false)[1] or ""
			if new_col >= 0 and new_col < #updated_line then
				vim.api.nvim_win_set_cursor(0, { new_row + 1, matcher.utf8_char_start(updated_line, new_col) })
			elseif #updated_line > 0 then
				vim.api.nvim_win_set_cursor(0, { new_row + 1, matcher.utf8_char_start(updated_line, #updated_line - 1) })
			else
				vim.api.nvim_win_set_cursor(0, { new_row + 1, 0 })
			end
		end
	end
end

--- Moves cursor to the start of the next subword (works in normal, visual, and operator-pending modes).
---@param cfg table
---@param count? integer
function M.subword_next(cfg, count)
	local times = count or vim.v.count1
	local bufnr = vim.api.nvim_get_current_buf()
	local line_count = vim.api.nvim_buf_line_count(bufnr)
	local row, col = unpack(vim.api.nvim_win_get_cursor(0))
	local line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1] or ""
	local hit_eof = false

	for _ = 1, times do
		local next_col = matcher.next_subword_col(line, col, cfg)
		if next_col then
			col = next_col
		elseif row < line_count then
			row = row + 1
			line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1] or ""
			if cfg.skip_delimiters then
				col = matcher.next_subword_col(line, -1, cfg) or 0
			else
				col = matcher.count_spaces_at(line, 1, config_mod.direction.right)
				if col >= #line then
					col = 0
				end
			end
		else
			col = (#line > 0) and matcher.utf8_char_start(line, #line - 1) or 0
			hit_eof = true
			break
		end
	end

	-- In operator-pending mode, make an EOF-clamped motion inclusive so the last character is included.
	if hit_eof and #line > 0 and vim.fn.mode(1):sub(1, 2) == "no" then
		vim.cmd("normal! v")
	end

	vim.api.nvim_win_set_cursor(0, { row, col })
end

--- Moves cursor to the start of the previous subword (works in normal, visual, and operator-pending modes).
---@param cfg table
---@param count? integer
function M.subword_prev(cfg, count)
	local times = count or vim.v.count1
	local bufnr = vim.api.nvim_get_current_buf()
	local row, col = unpack(vim.api.nvim_win_get_cursor(0))
	local line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1] or ""

	for _ = 1, times do
		local prev_col = matcher.prev_subword_col(line, col, cfg)
		if prev_col then
			col = prev_col
		elseif row > 1 then
			row = row - 1
			line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1] or ""
			local last_col = matcher.prev_subword_col(line, #line, cfg)
			col = last_col or 0
		else
			col = 0
			break
		end
	end

	vim.api.nvim_win_set_cursor(0, { row, col })
end

--- Moves cursor to the end of the current or next subword (inclusive in operator-pending mode, like `e`).
---@param cfg table
---@param count? integer
function M.subword_end(cfg, count)
	local times = count or vim.v.count1
	local bufnr = vim.api.nvim_get_current_buf()
	local line_count = vim.api.nvim_buf_line_count(bufnr)
	local row, col = unpack(vim.api.nvim_win_get_cursor(0))
	local line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1] or ""

	for _ = 1, times do
		local end_col = matcher.end_subword_col(line, col, cfg)
		if end_col then
			col = end_col
		elseif row < line_count then
			row = row + 1
			line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1] or ""
			local first_end = matcher.end_subword_col(line, -1, cfg)
			col = first_end or 0
		else
			col = (#line > 0) and matcher.utf8_char_start(line, #line - 1) or 0
			break
		end
	end

	if vim.fn.mode(1):sub(1, 2) == "no" then
		vim.cmd("normal! v")
	end

	vim.api.nvim_win_set_cursor(0, { row, col })
end

---@param cfg table
---@param around? boolean
function M.subword_textobject(cfg, around)
	local row, col = unpack(vim.api.nvim_win_get_cursor(0))
	local line = vim.api.nvim_get_current_line()
	local start_col, end_col = matcher.find_subword_bounds(line, col, cfg, around)
	if not start_col or not end_col or end_col <= start_col then
		return
	end

	local mode = vim.fn.mode()
	if mode ~= "v" and mode ~= "V" and mode ~= "\22" then
		vim.cmd("normal! v")
	end

	vim.api.nvim_win_set_cursor(0, { row, start_col })
	vim.cmd("normal! o")
	-- End of selection in visual mode is inclusive, so point at the start byte of the last UTF-8 char.
	local last_byte = matcher.utf8_char_start(line, end_col - 1)
	vim.api.nvim_win_set_cursor(0, { row, math.max(start_col, last_byte) })
end

return M
