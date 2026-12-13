-- Headless Neovim test suite for delite.nvim
-- Run with: nvim --headless -u NONE -l tests/run.lua

vim.opt.rtp:prepend(vim.fn.getcwd())

local delite = require("delite")

local passed = 0
local failed = 0
local failures = {}

local function eq(actual, expected, msg)
	if not vim.deep_equal(actual, expected) then
		error(
			string.format(
				"%s\n  expected: %s\n  actual:   %s",
				msg or "assertion failed",
				vim.inspect(expected),
				vim.inspect(actual)
			),
			2
		)
	end
end

local function test(name, fn)
	local ok, err = pcall(fn)
	if ok then
		passed = passed + 1
	else
		failed = failed + 1
		table.insert(failures, { name = name, err = err })
	end
end

--- Helper: sets buffer lines where `|` marks cursor position (0-based byte col).
--- Returns buffer lines after calling `action()` and cursor `{ row, col }`.
local function set_buf_with_cursor(lines_with_cursor, filetype)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_win_set_buf(0, buf)
	vim.bo[buf].filetype = filetype or ""
	vim.bo[buf].modifiable = true
	vim.bo[buf].readonly = false

	local clean_lines = {}
	local cursor_row, cursor_col = 1, 0
	for i, l in ipairs(lines_with_cursor) do
		local bar = l:find("|", 1, true)
		if bar then
			cursor_row = i
			cursor_col = bar - 1
			table.insert(clean_lines, l:sub(1, bar - 1) .. l:sub(bar + 1))
		else
			table.insert(clean_lines, l)
		end
	end

	vim.api.nvim_buf_set_lines(buf, 0, -1, false, clean_lines)
	-- Ensure we can place cursor at end of line (as in Insert mode) using virtualedit or direct set_cursor in insert-like col.
	local line_len = #(clean_lines[cursor_row] or "")
	if cursor_col >= line_len and line_len > 0 then
		vim.o.virtualedit = "onemore"
	else
		vim.o.virtualedit = ""
	end
	vim.api.nvim_win_set_cursor(0, { cursor_row, cursor_col })
	return buf
end

local function get_lines()
	return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end

-- ============================================================================
-- 1. Core previous_word tests
-- ============================================================================

test("previous_word: snake_case, kebab-case, camelCase, PascalCase, digits", function()
	delite.setup()

	local cases = {
		{ "word_word|", "word_" },
		{ "word-word|", "word-" },
		{ "WordWord|", "Word" },
		{ "WordWORD|", "Word" },
		{ "WordWord1|", "Word" },
		{ "WordWord12345|", "WordWord" },
		{ "Word         |", "Word" },
		{ "fooB|", "foo" },
		{ "XMLHttpRequest|", "XMLHttp" },
	}

	for _, c in ipairs(cases) do
		set_buf_with_cursor({ c[1] })
		delite.previous_word()
		eq(get_lines()[1], c[2], "case: " .. c[1])
	end
end)

test("previous_word: allow_surrounding_space", function()
	delite.setup({ allow_surrounding_space = true })

	local cases = {
		{ "word_word |", "word_" },
		{ "WordWord |", "Word" },
		{ "WordWORD |", "Word" },
		{ "WordWord1 |", "Word" },
		{ "WordWord12345 |", "WordWord" },
		{ "=== |", "" },
		{ "!== |", "" },
		{ "...... |", "" },
		{ "---- |", "" },
		{ "))) |", "))" },
	}

	for _, c in ipairs(cases) do
		set_buf_with_cursor({ c[1] })
		delite.previous_word()
		eq(get_lines()[1], c[2], "case: " .. c[1])
	end
end)

-- ============================================================================
-- 2. Core next_word tests
-- ============================================================================

test("next_word: camelCase, ACRONYM, snake_case, digits, spaces", function()
	delite.setup()

	local cases = {
		{ "|word_word", "_word" },
		{ "|word-word", "-word" },
		{ "|WordWord", "Word" },
		{ "|WordWORD", "WORD" },
		{ "|WORDword", "word" },
		{ "|WordWord1", "Word1" },
		{ "|12345Word", "Word" },
		{ "|     Word", "Word" },
	}

	for _, c in ipairs(cases) do
		set_buf_with_cursor({ c[1] })
		delite.next_word()
		eq(get_lines()[1], c[2], "case: " .. c[1])
	end

	delite.setup({ split_acronym = true })
	set_buf_with_cursor({ "|XMLHttpRequest" })
	delite.next_word()
	eq(get_lines()[1], "HttpRequest", "split_acronym: |XMLHttpRequest")
end)
test("next_word: allow_surrounding_space", function()
	delite.setup({ allow_surrounding_space = true })

	local cases = {
		{ "| word_word", "_word" },
		{ "| 12345Word", "Word" },
		{ "| WordWORD", "WORD" },
		{ "| WORDword", "word" },
		{ "| WordWord1", "Word1" },
	}

	for _, c in ipairs(cases) do
		set_buf_with_cursor({ c[1] })
		delite.next_word()
		eq(get_lines()[1], c[2], "case: " .. c[1])
	end
end)

-- ============================================================================
-- 3. UTF-8 support
-- ============================================================================

test("UTF-8 subwords left and right", function()
	delite.setup()

	set_buf_with_cursor({ "SãoPaulo|" })
	delite.previous_word()
	eq(get_lines()[1], "São")
	delite.previous_word()
	eq(get_lines()[1], "")

	set_buf_with_cursor({ "café_leite|" })
	delite.previous_word()
	eq(get_lines()[1], "café_")
	delite.previous_word()
	eq(get_lines()[1], "café")
	delite.previous_word()
	eq(get_lines()[1], "")

	set_buf_with_cursor({ "|SãoPaulo" })
	delite.next_word()
	eq(get_lines()[1], "Paulo")
	delite.next_word()
	eq(get_lines()[1], "")

	set_buf_with_cursor({ "|ação_teste" })
	delite.next_word()
	eq(get_lines()[1], "_teste")
end)

-- ============================================================================
-- 4. Custom delimiters & consume_delimiter
-- ============================================================================

test("custom delimiters with consume_delimiter = true", function()
	delite.setup({
		delimiters = { "_", "-", "/", "::" },
		consume_delimiter = true,
	})

	set_buf_with_cursor({ "foo_bar_baz|" })
	delite.previous_word()
	eq(get_lines()[1], "foo_bar")
	delite.previous_word()
	eq(get_lines()[1], "foo")

	set_buf_with_cursor({ "src/lua/delite|" })
	delite.previous_word()
	eq(get_lines()[1], "src/lua")

	set_buf_with_cursor({ "std::vec::Vec|" })
	delite.previous_word()
	eq(get_lines()[1], "std::vec")

	set_buf_with_cursor({ "|foo_bar_baz" })
	delite.next_word()
	eq(get_lines()[1], "bar_baz")
end)

test("custom delimiters with consume_delimiter = false", function()
	delite.setup({
		delimiters = { "::", "_" },
		consume_delimiter = false,
	})

	set_buf_with_cursor({ "std::vec|" })
	delite.previous_word()
	eq(get_lines()[1], "std::")
	delite.previous_word()
	eq(get_lines()[1], "std")
end)

-- ============================================================================
-- 5. Pairs, rules, patterns & filetype filtering
-- ============================================================================

test("nested pairs deletion", function()
	delite.setup()
	set_buf_with_cursor({ '{([<"\'|\'">])}' })
	delite.previous_word()
	eq(get_lines()[1], '{([<"">])}')
	delite.previous_word()
	eq(get_lines()[1], "{([<>])}")
	delite.previous_word()
	eq(get_lines()[1], "{([])}")
end)

test("multiline pair deletion", function()
	delite.setup()
	delite.insert_default_pairs_priority({ left = "%{", right = "}" })

	set_buf_with_cursor({
		"value_list = [%{|",
		"",
		"}, %{}]",
	})
	delite.previous_word()
	eq(get_lines(), { "value_list = [, %{}]" })
end)

test("insert_rule with filetypes", function()
	delite.setup()
	delite.insert_rule({ left = '~%u"""', right = '"""' }, { filetypes = { "elixir" } })

	set_buf_with_cursor({
		"def render(assigns) do",
		'  ~H"""|',
		"",
		'  """',
		"end",
	}, "elixir")
	delite.previous_word()
	eq(get_lines(), {
		"def render(assigns) do",
		"  ",
		"end",
	})
	-- Should not trigger the elixir rule in another filetype (falls back to default `"` pair)
	set_buf_with_cursor({
		'  ~H"""|',
		'  """',
	}, "lua")
	delite.previous_word()
	eq(get_lines()[1], '  ~H""""')
end)
test("insert_pattern with prefix (hex)", function()
	delite.setup()
	delite.insert_pattern({ pattern = "%x%x%x%x%x%x", prefix = "0x" })

	set_buf_with_cursor({ "0x12ab12|" })
	delite.previous_word()
	eq(get_lines()[1], "0x")
end)

-- ============================================================================
-- 6. Bug-fix regressions
-- ============================================================================

test("setup() is idempotent across multiple calls", function()
	delite.setup()
	delite.setup()
	delite.setup({ allow_surrounding_space = true })

	set_buf_with_cursor({ "WordWord |" })
	delite.previous_word()
	eq(get_lines()[1], "Word")

	set_buf_with_cursor({ "=== |" })
	delite.previous_word()
	eq(get_lines()[1], "")
end)

test("insert_pair / insert_rule / insert_default_pairs_priority guard nil fields without crashing", function()
	delite.setup()
	delite.insert_pair({ left = "(" })
	delite.insert_pair({ right = ")" })
	delite.insert_pair({})
	delite.insert_rule({ left = "a" })
	delite.insert_default_pairs_priority({ left = "a" })
end)

test("insert_pair does not mutate caller config table", function()
	delite.setup()
	local pair_cfg = { left = "%{", right = "}" }
	delite.insert_pair(pair_cfg)
	eq(pair_cfg.left, "%{")
	eq(pair_cfg.right, "}")
end)

test("edit_default_pairs escapes left/right and handles disable_right = false", function()
	delite.setup({ disable_right_default_pairs = true })
	delite.edit_default_pairs("(", { disable_right = false })

	set_buf_with_cursor({ "(|)" })
	delite.next_word()
	eq(get_lines()[1], "")

	delite.edit_default_pairs("(", { left = "((", right = "))" })
	set_buf_with_cursor({ "((|))" })
	delite.previous_word()
	eq(get_lines()[1], "")
end)

test("eat_empty_lines at BOF does not read last line of buffer", function()
	delite.setup()
	set_buf_with_cursor({
		"",
		"",
		"  |hello",
		"last_line_should_stay",
	})
	delite.previous_word()
	-- First previous_word deletes the leading spaces on line 3
	eq(get_lines()[#get_lines()], "last_line_should_stay")
	-- Second previous_word at col 0 deletes empty lines up to BOF without touching last line
	delite.previous_word()
	eq(get_lines(), { "hello", "last_line_should_stay" })
end)

test("eat_empty_lines at EOF with whitespace-only trailing lines does not crash", function()
	delite.setup()
	set_buf_with_cursor({
		"hello|",
		"",
		"   ",
	})
	delite.next_word()
	eq(get_lines(), { "hello" })
end)

test("nomodifiable buffer is a safe no-op", function()
	delite.setup()
	local buf = set_buf_with_cursor({ "hello_world|" })
	vim.bo[buf].modifiable = false

	delite.previous_word()
	delite.next_word()
	delite.join()
	eq(get_lines()[1], "hello_world")
end)

-- ============================================================================
-- 7. Normal mode, count, dot-repeat, join, motions & text-objects
-- ============================================================================

test("normal mode previous_word_normal_mode with count and dot-repeat", function()
	delite.setup()
	set_buf_with_cursor({ "oneTwoThreeFour" })
	vim.o.virtualedit = ""
	vim.api.nvim_win_set_cursor(0, { 1, 14 }) -- on 'r' of Four

	delite.previous_word_normal_mode()
	eq(get_lines()[1], "oneTwoThree")

	-- Dot-repeat should delete "Three"
	vim.cmd("normal! .")
	eq(get_lines()[1], "oneTwo")
end)

test("normal mode next_word_normal_mode", function()
	delite.setup()
	set_buf_with_cursor({ "oneTwoThree" })
	vim.o.virtualedit = ""
	vim.api.nvim_win_set_cursor(0, { 1, 0 })

	delite.next_word_normal_mode()
	eq(get_lines()[1], "TwoThree")

	vim.cmd("normal! .")
	eq(get_lines()[1], "Three")
end)

test("join with default and custom separator", function()
	delite.setup()
	set_buf_with_cursor({
		"hello|",
		"   world",
	})
	delite.join()
	eq(get_lines(), { "hello world" })

	set_buf_with_cursor({
		"a|",
		"  b",
	})
	delite.join({ separator = "-", times = 3 })
	eq(get_lines(), { "a---b" })
end)

test("subword_next and subword_prev motions", function()
	delite.setup({ delimiters = { "_" }, split_acronym = true })
	set_buf_with_cursor({ "XMLHttpRequest_test" })
	vim.o.virtualedit = ""
	vim.api.nvim_win_set_cursor(0, { 1, 0 })
	delite.subword_next()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 3 }) -- 'H' in Http
	delite.subword_next()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 7 }) -- 'R' in Request
	delite.subword_next()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 14 }) -- '_'
	delite.subword_next()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 15 }) -- 't' in test

	delite.subword_prev()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 14 })
	delite.subword_prev()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 7 })
end)

test("subword_inner and subword_around text-objects", function()
	delite.setup({ delimiters = { "_" } })
	set_buf_with_cursor({ "camelCase_word" })
	vim.o.virtualedit = ""
	vim.api.nvim_win_set_cursor(0, { 1, 6 }) -- 'a' in Case

	delite.subword_inner()
	vim.cmd("normal! d")
	eq(get_lines()[1], "camel_word")

	set_buf_with_cursor({ "camelCase_word" })
	vim.o.virtualedit = ""
	vim.api.nvim_win_set_cursor(0, { 1, 6 }) -- 'a' in Case
	delite.subword_around()
	vim.cmd("normal! d")
	eq(get_lines()[1], "camelword")
end)

test("long line and >256-byte token window expansion", function()
	delite.setup({ delimiters = { "_" } })
	local matcher = require("delite.matcher")
	local long_word = "A" .. string.rep("b", 399) -- 400 bytes
	local prefix = string.rep("foo_bar ", 500)
	set_buf_with_cursor({ prefix .. long_word .. "|" })
	delite.previous_word()
	eq(get_lines()[1], prefix)

	set_buf_with_cursor({ "|" .. long_word .. "_tail" })
	delite.next_word()
	eq(get_lines()[1], "_tail")

	-- Tokenization motions & text-object bounds must not truncate >256-byte tokens
	local line = long_word .. "_tail"
	local s, e = matcher.find_subword_bounds(line, 200, delite.config, false)
	eq({ s, e }, { 0, 400 })
	eq(matcher.next_subword_col(line, 0, delite.config), 400)
	eq(matcher.prev_subword_col(line, 400, delite.config), 0)
	eq(matcher.end_subword_col(line, 0, delite.config), 399)
end)

test("find_pair_edit respects disable_right and disable_right_default_pairs", function()
	local matcher = require("delite.matcher")
	delite.setup({ disable_right_default_pairs = true })
	local buf = set_buf_with_cursor({ "(|)" })
	local ctx_right = {
		direction = "right",
		line = { text = "()", slice = nil, row = 0, col = 2 },
		lookup_line = { valid = true },
	}
	eq(matcher.find_pair_edit(buf, ctx_right, "", delite.config), nil)

	local ctx_left = {
		direction = "left",
		line = { text = "()", slice = nil, row = 0, col = 1 },
		lookup_line = { valid = true },
	}
	local left_edit = matcher.find_pair_edit(buf, ctx_left, "", delite.config)
	eq(left_edit ~= nil, true)

	delite.setup({ disable_right = true })
	eq(matcher.find_pair_edit(buf, ctx_right, "", delite.config), nil)
end)

test("UTF-8 cursor landing in previous_word_normal_mode and subword_textobject", function()
	delite.setup({ delimiters = { "_" } })
	set_buf_with_cursor({ "caféBar" })
	vim.o.virtualedit = ""
	vim.api.nvim_win_set_cursor(0, { 1, 7 }) -- 'r' in Bar (caf=3, é=2, B=1, a=1, r=1 -> last byte idx 7)
	delite.previous_word_normal_mode()
	eq(get_lines()[1], "café")
	-- Start byte of 'é' is 3 (0-indexed), not 4 (continuation byte)
	eq(vim.api.nvim_win_get_cursor(0), { 1, 3 })

	set_buf_with_cursor({ "café_leite" })
	vim.api.nvim_win_set_cursor(0, { 1, 1 })
	delite.subword_inner()
	vim.cmd("normal! d")
	eq(get_lines()[1], "_leite")
end)

test("join with count joins multiple lines", function()
	delite.setup()
	set_buf_with_cursor({
		"a|",
		"  b",
		"  c",
		"  d",
	})
	delite.join({ count = 2 })
	eq(get_lines(), { "a b c", "  d" })
end)

test("previous_normal_mode and next_normal_mode support dot-repeat", function()
	delite.setup()
	set_buf_with_cursor({ "(())" })
	vim.o.virtualedit = ""
	vim.api.nvim_win_set_cursor(0, { 1, 1 }) -- inner '('
	delite.previous_normal_mode()
	eq(get_lines()[1], "()")

	set_buf_with_cursor({ "abcd" })
	vim.api.nvim_win_set_cursor(0, { 1, 0 })
	delite.next_normal_mode()
	eq(get_lines()[1], "bcd")
	vim.cmd("normal! .")
	eq(get_lines()[1], "cd")
end)

test("subword_end motion in normal and operator-pending modes", function()
	delite.setup({ delimiters = { "_" }, split_acronym = true })
	set_buf_with_cursor({ "XMLHttpRequest_test" })
	vim.o.virtualedit = ""
	vim.api.nvim_win_set_cursor(0, { 1, 0 })
	delite.subword_end()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 2 }) -- 'L'
	delite.subword_end()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 6 }) -- 'p'
	delite.subword_end()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 13 }) -- 't'
	delite.subword_end()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 14 }) -- '_'
	delite.subword_end()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 18 }) -- 't'

	-- Operator-pending `d` + subword_end is inclusive
	vim.keymap.set("o", "<Plug>(test_se)", delite.subword_end)
	set_buf_with_cursor({ "camelCase" })
	vim.api.nvim_win_set_cursor(0, { 1, 0 })
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("d<Plug>(test_se)", true, false, true), "tx", false)
	eq(get_lines()[1], "Case")
end)

test("subword_next in operator-pending mode at EOF includes last char", function()
	delite.setup()
	vim.keymap.set("o", "<Plug>(test_sn)", delite.subword_next)
	set_buf_with_cursor({ "fooBar" })
	vim.o.virtualedit = ""
	vim.api.nvim_win_set_cursor(0, { 1, 3 }) -- 'B'
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("d<Plug>(test_sn)", true, false, true), "tx", false)
	eq(get_lines()[1], "foo")
end)

test("skip_delimiters option in subword_next, subword_prev, and subword_end", function()
	delite.setup({ delimiters = { "_", "-" }, skip_delimiters = true })
	set_buf_with_cursor({ "foo_bar-baz" })
	vim.o.virtualedit = ""
	vim.api.nvim_win_set_cursor(0, { 1, 0 })

	delite.subword_next()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 4 }) -- 'b' in bar
	delite.subword_next()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 8 }) -- 'b' in baz

	delite.subword_prev()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 4 })
	delite.subword_prev()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 0 })

	delite.subword_end()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 2 }) -- 'o'
	delite.subword_end()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 6 }) -- 'r'
	delite.subword_end()
	eq(vim.api.nvim_win_get_cursor(0), { 1, 10 }) -- 'z'
end)
-- Summary
-- ============================================================================

print(string.format("delite.nvim tests: %d passed, %d failed", passed, failed))
if failed > 0 then
	for _, f in ipairs(failures) do
		print("FAIL: " .. f.name)
		print("  " .. tostring(f.err))
	end
	vim.cmd("cq 1")
end
