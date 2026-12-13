local M = {}

M.direction = {
	left = "left",
	right = "right",
}

M.opposite = {
	left = "right",
	right = "left",
}

M.direction_step = {
	left = -1,
	right = 1,
}

M.keys = {
	bs = "<bs>",
	del = "<del>",
	x = "x",
}

---@param text string
---@return string
function M.escape_pattern(text)
	return (text:gsub("([%p])", "%%%1"))
end

---@param text string
---@return string
function M.escape_vim_regex(text)
	return vim.fn.escape(text, "\\[]^$.*~")
end

M.DEFAULT_CONFIG = {
	delete_blank_lines_until_non_whitespace = true, -- Deletes all blank lines, spaces, and tabs until a non-whitespace character or EOF.
	multi_punctuation = true, -- Matches repeated punctuation sequences like `!==`, `...`, `++`, `===`. See `allowed_multi_punctuation`.
	allow_surrounding_space = true, -- Whether to allow spaces around the word pattern (`%s?`) in `defaults`.
	split_acronym = false, -- When true, `|XMLHttpRequest` splits before `Http` (`|HttpRequest`); when false, `|WORDword` deletes `WORD`.
	delimiters = nil, -- Optional list of delimiter characters/strings (e.g. { "_", "-", "/", "." }).
	consume_delimiter = false, -- When true and `delimiters` is set, deletes an adjacent delimiter together with the subword.
	join_line = {
		separator = " ",
		times = 1,
	},
	default_pairs = {
		{ left = "(", right = ")", not_filetypes = nil },
		{ left = "{", right = "}", not_filetypes = nil },
		{ left = "[", right = "]", not_filetypes = nil },
		{ left = "'", right = "'", not_filetypes = nil },
		{ left = '"', right = '"', not_filetypes = nil },
		{ left = "`", right = "`", not_filetypes = nil },
		{ left = "<", right = ">", not_filetypes = nil },
	},
	defaults = nil, -- When nil, uses built-in UTF-8 aware subword matchers. When set, uses custom Lua patterns.
	allowed_multi_punctuation = {
		left = ".,!?:;@#$%&*_+<>=~|/\\-",
		right = ".,!?:;@#$%&*_+<>=~|/\\-",
	},
}

--- Builds a fresh, compiled runtime configuration from user overrides without mutating DEFAULT_CONFIG.
---@param user_config? table
---@return table
function M.build(user_config)
	local cfg = vim.tbl_deep_extend("force", vim.deepcopy(M.DEFAULT_CONFIG), user_config or {})

	local optional_space = (cfg.allow_surrounding_space and "%s?") or ""
	local vim_optional_space = (cfg.allow_surrounding_space and "\\s\\?") or ""

	cfg._compiled = {
		seek_spaces = {
			left = "%s*$",
			right = "^%s*",
		},
		seek_punctuation = {
			left = "%p" .. optional_space .. "$",
			right = "^" .. optional_space .. "%p",
		},
		allowed_multi_punctuation = {
			left = string.format("[%s]*%s$", M.escape_pattern(cfg.allowed_multi_punctuation.left), optional_space),
			right = string.format("^%s[%s]*", optional_space, M.escape_pattern(cfg.allowed_multi_punctuation.right)),
		},
		vim_optional_space = vim_optional_space,
		use_custom_defaults = user_config ~= nil and user_config.defaults ~= nil,
		custom_defaults = nil,
		delimiters_map = nil,
		delimiter_regex = nil,
		vim_defaults = {
			left = {
				vim.regex("[[:digit:]]\\{2,}" .. vim_optional_space .. "$"),
				vim.regex("[[:upper:]]\\{2,}" .. vim_optional_space .. "$"),
				vim.regex("[[:upper:]]\\?[[:lower:]]\\+[[:digit:]]\\?" .. vim_optional_space .. "$"),
				vim.regex("[[:upper:][:digit:]]" .. vim_optional_space .. "$"),
			},
			right = (function()
				local list = {
					vim.regex("^" .. vim_optional_space .. "[[:digit:]]\\{2,}"),
				}
				if cfg.split_acronym then
					table.insert(list, vim.regex("^" .. vim_optional_space .. "[[:upper:]]\\+\\ze[[:upper:]][[:lower:]]"))
				end
				table.insert(list, vim.regex("^" .. vim_optional_space .. "[[:upper:]]\\{2,}"))
				table.insert(list, vim.regex("^" .. vim_optional_space .. "[[:upper:]]\\?[[:lower:]]\\+[[:digit:]]\\?"))
				table.insert(list, vim.regex("^" .. vim_optional_space .. "[[:upper:][:digit:]]"))
				return list
			end)(),
		},
		token_regexes = (function()
			local list = {
				vim.regex("^[[:digit:]]\\{2,}"),
			}
			if cfg.split_acronym then
				table.insert(list, vim.regex("^[[:upper:]]\\+\\ze[[:upper:]][[:lower:]]"))
			end
			table.insert(list, vim.regex("^[[:upper:]]\\{2,}"))
			table.insert(list, vim.regex("^[[:upper:]]\\?[[:lower:]]\\+[[:digit:]]\\?"))
			table.insert(list, vim.regex("^[[:upper:][:digit:]]"))
			return list
		end)(),
	}

	if cfg._compiled.use_custom_defaults and cfg.defaults then
		local compiled_defaults = {}
		for _, default in ipairs(cfg.defaults) do
			table.insert(compiled_defaults, {
				left = default.left .. optional_space .. "$",
				right = "^" .. optional_space .. default.right,
			})
		end
		cfg._compiled.custom_defaults = compiled_defaults
	end

	if type(cfg.delimiters) == "table" and #cfg.delimiters > 0 then
		local escaped_parts = {}
		local dmap = {}
		for _, d in ipairs(cfg.delimiters) do
			if type(d) == "string" and #d > 0 then
				dmap[d] = true
				table.insert(escaped_parts, M.escape_vim_regex(d))
			end
		end
		if #escaped_parts > 0 then
			-- Sort longer delimiters first so multi-char delimiters match before single-char ones.
			table.sort(escaped_parts, function(a, b)
				return #a > #b
			end)
			local alternation = "\\(" .. table.concat(escaped_parts, "\\|") .. "\\)"
			cfg._compiled.delimiters_map = dmap
			cfg._compiled.delimiter_regex = {
				left = vim.regex(alternation .. vim_optional_space .. "$"),
				right = vim.regex("^" .. vim_optional_space .. alternation),
				left_bare = vim.regex(alternation .. "$"),
				right_bare = vim.regex("^" .. alternation),
			}
		end
	end

	return cfg
end

return M
