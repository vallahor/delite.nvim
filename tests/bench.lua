-- Headless Neovim micro-benchmark for delite.nvim
-- Run with: nvim --headless -u NONE -l tests/bench.lua

vim.opt.rtp:prepend(vim.fn.getcwd())

local delite = require("delite")
local matcher = require("delite.matcher")

local hrtime = vim.uv.hrtime

local function bench(name, iters, fn)
	-- Warmup
	for _ = 1, math.min(5, iters) do
		fn()
	end
	local t0 = hrtime()
	for _ = 1, iters do
		fn()
	end
	local elapsed_ms = (hrtime() - t0) / 1e6
	print(string.format("%-48s %8.3f ms (%d iters, %.4f ms/op)", name, elapsed_ms, iters, elapsed_ms / iters))
end

delite.setup({ delimiters = { "_", "-" }, split_acronym = true })

local short_line = "local someCamelCaseVar_with_snake = XMLHttpRequest + 12345"
local long_line = string.rep("fooBarBaz_qux123 ", 3000) -- ~51 KB line

-- Setup buffer for motion/delete benchmarks
local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_win_set_buf(0, buf)

print("=== delite.nvim benchmark ===")

-- 1. tokenize_line / subword_next on short line
bench("subword_next (short line)", 500, function()
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { short_line })
	vim.api.nvim_win_set_cursor(0, { 1, 0 })
	delite.subword_next()
end)

-- 2. subword_next on 51 KB line (cursor at middle)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { long_line })
local mid_col = math.floor(#long_line / 2)
bench("subword_next (51 KB line, mid)", 10, function()
	vim.api.nvim_win_set_cursor(0, { 1, mid_col })
	delite.subword_next()
end)

-- 3. subword_prev on 51 KB line (cursor at middle)
bench("subword_prev (51 KB line, mid)", 10, function()
	vim.api.nvim_win_set_cursor(0, { 1, mid_col })
	delite.subword_prev()
end)

-- 4. find_subword_bounds on 51 KB line
bench("find_subword_bounds (51 KB line, mid)", 10, function()
	matcher.find_subword_bounds(long_line, mid_col, delite.config, false)
end)

-- 5. find_word_edit left on 51 KB line (cursor at end)
bench("find_word_edit left (51 KB line, end)", 200, function()
	local ctx = {
		direction = "left",
		line = {
			text = long_line,
			slice = long_line,
			row = 0,
			col = #long_line,
		},
		lookup_line = { valid = true },
	}
	matcher.find_word_edit(buf, ctx, "lua", delite.config)
end)

-- 6. eat_empty_lines across 500 blank lines
local blank_lines = { "start" }
for _ = 1, 500 do
	table.insert(blank_lines, "")
end
table.insert(blank_lines, "   end")
vim.api.nvim_buf_set_lines(buf, 0, -1, false, blank_lines)

bench("eat_empty_lines (500 blank lines)", 200, function()
	matcher.eat_empty_lines(buf, "start", 0, 6, "right", delite.config._compiled)
end)

-- 7. find_pair_edit on 51 KB line (literal pair at end)
local pair_line = string.rep("fooBarBaz_qux123 ", 3000) .. "()"
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { pair_line })
bench("find_pair_edit (51 KB line, end)", 200, function()
	local ctx = {
		direction = "left",
		line = {
			text = pair_line,
			slice = nil,
			row = 0,
			col = #pair_line - 1,
		},
		lookup_line = { valid = true },
	}
	matcher.find_pair_edit(buf, ctx, "lua", delite.config)
end)
