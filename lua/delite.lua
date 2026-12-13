local config_mod = require("delite.config")
local store_mod = require("delite.store")
local matcher = require("delite.matcher")
local actions = require("delite.actions")

local M = {}

M.config = config_mod.build()

local last_repeat_fn = nil

_G.__delite_operatorfunc = function()
	if last_repeat_fn then
		last_repeat_fn(vim.v.count1)
	end
end

local function run_repeatable(fn)
	local count = vim.v.count1
	last_repeat_fn = fn
	vim.go.operatorfunc = "v:lua.__delite_operatorfunc"
	vim.cmd("silent! normal! " .. count .. "g@l")
end

---@param config? table
M.setup = function(config)
	store_mod.reset()
	M.config = config_mod.build(config)

	if M.config.default_pairs then
		for _, pair in ipairs(M.config.default_pairs) do
			M.insert_pair({
				left = pair.left,
				right = pair.right,
				disable_right = pair.disable_right or M.config.disable_right_default_pairs or false,
			}, { filetypes = pair.filetypes, not_filetypes = pair.not_filetypes })
		end
	end
end

---@param config { left: string, right: string, disable_right?: boolean }
---@param opts? { filetypes?: string[], not_filetypes?: string[] }
M.insert_pair = function(config, opts)
	store_mod.insert_pair(config, opts)
end

---@param config { left: string, right: string, disable_right?: boolean }
---@param opts? { not_filetypes?: string[] }
M.insert_default_pairs_priority = function(config, opts)
	store_mod.insert_default_pairs_priority(config, opts)
end

---@param config { left: string, right: string, disable_right?: boolean }
---@param opts? { filetypes?: string[], not_filetypes?: string[] }
M.insert_rule = function(config, opts)
	store_mod.insert_rule(config, opts)
end

---@param config { pattern: string, prefix?: string, suffix?: string, disable_right?: boolean }
---@param opts? { filetypes?: string[], not_filetypes?: string[] }
M.insert_pattern = function(config, opts)
	store_mod.insert_pattern(config, opts)
end

---@param pattern string
---@param config { left?: string, right?: string, disable_right?: boolean, not_filetypes?: string[] }
M.edit_default_pairs = function(pattern, config)
	store_mod.edit_default_pairs(pattern, config)
end

---@param pattern string
M.remove_pattern_from_default_pairs = function(pattern)
	store_mod.remove_pattern_from_default_pairs(pattern)
end

M.previous_word = function()
	local row, col = unpack(vim.api.nvim_win_get_cursor(0))
	actions.delete_word(row - 1, col, config_mod.direction.left, M.config, false)
end

M.next_word = function()
	local row, col = unpack(vim.api.nvim_win_get_cursor(0))
	actions.delete_word(row - 1, col + 1, config_mod.direction.right, M.config, false)
end

M.previous = function()
	local row, col = unpack(vim.api.nvim_win_get_cursor(0))
	actions.delete(config_mod.keys.bs, row - 1, col, config_mod.direction.left, M.config)
end

M.next = function()
	local row, col = unpack(vim.api.nvim_win_get_cursor(0))
	actions.delete(config_mod.keys.del, row - 1, col + 1, config_mod.direction.right, M.config)
end

local function repeat_previous_word_normal(count)
	actions.previous_word_normal(M.config, count)
end

local function repeat_next_word_normal(count)
	actions.next_word_normal(M.config, count)
end

M.previous_word_normal_mode = function()
	run_repeatable(repeat_previous_word_normal)
end

M.next_word_normal_mode = function()
	run_repeatable(repeat_next_word_normal)
end

M.previous_normal_mode = function()
	local row, col = unpack(vim.api.nvim_win_get_cursor(0))
	local line = vim.api.nvim_get_current_line()
	actions.delete(config_mod.keys.x, row - 1, matcher.utf8_char_end(line, col), config_mod.direction.left, M.config)
end

M.next_normal_mode = function()
	local row, col = unpack(vim.api.nvim_win_get_cursor(0))
	actions.delete(config_mod.keys.x, row - 1, col + 1, config_mod.direction.right, M.config)
end

M.join = function(opts)
	local row, _ = unpack(vim.api.nvim_win_get_cursor(0))
	actions.join_line(row - 1, opts, M.config)
end

M.subword_next = function()
	actions.subword_next(M.config)
end

M.subword_prev = function()
	actions.subword_prev(M.config)
end

M.subword_inner = function()
	actions.subword_textobject(M.config, false)
end

M.subword_around = function()
	actions.subword_textobject(M.config, true)
end

return M
