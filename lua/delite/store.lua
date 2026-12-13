local config_mod = require("delite.config")

local M = {}

local function new_store()
	return {
		pairs = {
			ft = {},
			default = {},
		},
		rules = {
			ft = {},
			default = {},
		},
		patterns = {
			ft = {},
			default = {},
		},
		filetypes = {},
	}
end

local store = new_store()

function M.reset()
	store = new_store()
end

function M.get()
	return store
end

---@param filetype string
---@return table
local function get_or_create_filetype(filetype)
	local ft = store.filetypes[filetype]

	if not ft then
		ft = {
			pairs = {},
			patterns = {},
			rules = {},
		}
		store.filetypes[filetype] = ft
	end

	return ft
end

---@param context table
---@param elem table
local function insert_into(context, elem)
	if context.filetypes then
		local store_ft_index = #context.ft_store + 1
		for _, filetype in ipairs(context.filetypes) do
			local ft = get_or_create_filetype(filetype)
			local ft_list = ft[context.ft_list]
			table.insert(ft_list, store_ft_index)
		end
		table.insert(context.ft_store, elem)
		return
	end

	if context.not_filetypes then
		elem.not_filetypes = {}
		for _, filetype in ipairs(context.not_filetypes) do
			get_or_create_filetype(filetype)
			elem.not_filetypes[filetype] = true
		end
	end
	table.insert(context.default, elem)
end

---@param left string
---@param right string
---@param disable_right? boolean
---@param context table
---@param raw_left? string
---@param raw_right? string
local function insert_pair_rule(left, right, disable_right, context, raw_left, raw_right)
	local pair = {
		pattern = {
			left = left .. "$",
			right = "^" .. right,
		},
		raw = (raw_left and raw_right) and {
			left = raw_left,
			right = raw_right,
		} or nil,
		disable_right = disable_right or false,
		not_filetypes = nil,
	}

	insert_into(context, pair)
end

---@param config { left: string, right: string, disable_right?: boolean }
---@param opts? { filetypes?: string[], not_filetypes?: string[] }
function M.insert_pair(config, opts)
	if not config or not config.left or not config.right then
		return
	end

	opts = opts or {}
	local context = {
		default = store.pairs.default,
		ft_store = store.pairs.ft,
		ft_list = "pairs",
		filetypes = opts.filetypes or nil,
		not_filetypes = opts.not_filetypes or nil,
	}

	local left = config_mod.escape_pattern(config.left)
	local right = config_mod.escape_pattern(config.right)

	insert_pair_rule(left, right, config.disable_right, context, config.left, config.right)
end

---@param config { left: string, right: string, disable_right?: boolean }
---@param opts? { not_filetypes?: string[] }
function M.insert_default_pairs_priority(config, opts)
	if not config or not config.left or not config.right then
		return
	end

	opts = opts or {}

	local left = config_mod.escape_pattern(config.left)
	local right = config_mod.escape_pattern(config.right)

	local pair = {
		pattern = {
			left = left .. "$",
			right = "^" .. right,
		},
		raw = {
			left = config.left,
			right = config.right,
		},
		disable_right = config.disable_right or false,
		not_filetypes = nil,
	}
	if opts.not_filetypes then
		pair.not_filetypes = {}
		for _, filetype in ipairs(opts.not_filetypes) do
			get_or_create_filetype(filetype)
			pair.not_filetypes[filetype] = true
		end
	end

	table.insert(store.pairs.default, 1, pair)
end

---@param config { left: string, right: string, disable_right?: boolean }
---@param opts? { filetypes?: string[], not_filetypes?: string[] }
function M.insert_rule(config, opts)
	if not config or not config.left or not config.right then
		return
	end

	opts = opts or {}
	local context = {
		default = store.rules.default,
		ft_store = store.rules.ft,
		ft_list = "rules",
		filetypes = opts.filetypes or nil,
		not_filetypes = opts.not_filetypes or nil,
	}

	insert_pair_rule(config.left, config.right, config.disable_right, context)
end

---@param config { pattern: string, prefix?: string, suffix?: string, disable_right?: boolean }
---@param opts? { filetypes?: string[], not_filetypes?: string[] }
function M.insert_pattern(config, opts)
	if not config or not config.pattern then
		return
	end

	opts = opts or {}
	local context = {
		default = store.patterns.default,
		ft_store = store.patterns.ft,
		ft_list = "patterns",
		filetypes = opts.filetypes or nil,
		not_filetypes = opts.not_filetypes or nil,
	}

	-- Adds wildcards in the pattern and additional rules.
	-- Right: "^(pattern)item.suffix"
	-- Left: "item.prefix(pattern)$"
	local config_pattern = "(" .. config.pattern .. ")"
	local pattern = {
		pattern = {
			left = (config.prefix or "") .. config_pattern .. "$",
			right = "^" .. config_pattern .. (config.suffix or ""),
		},
		disable_right = config.disable_right or false,
		not_filetypes = nil,
	}

	insert_into(context, pattern)
end

---@param pattern string
---@param config { left?: string, right?: string, disable_right?: boolean, not_filetypes?: string[] }
function M.edit_default_pairs(pattern, config)
	if not pattern or not config then
		return
	end

	local target = config_mod.escape_pattern(pattern) .. "$"

	local default_pairs = store.pairs.default
	for _, pair in ipairs(default_pairs) do
		if pair.pattern.left == target then
			if config.left ~= nil then
				pair.pattern.left = config_mod.escape_pattern(config.left) .. "$"
				if pair.raw then
					pair.raw.left = config.left
				end
			end

			if config.right ~= nil then
				pair.pattern.right = "^" .. config_mod.escape_pattern(config.right)
				if pair.raw then
					pair.raw.right = config.right
				end
			end
			if config.disable_right ~= nil then
				pair.disable_right = config.disable_right
			end

			if config.not_filetypes then
				pair.not_filetypes = pair.not_filetypes or {}
				for _, filetype in ipairs(config.not_filetypes) do
					get_or_create_filetype(filetype)
					pair.not_filetypes[filetype] = true
				end
			end

			break
		end
	end
end

---@param pattern string
function M.remove_pattern_from_default_pairs(pattern)
	if not pattern or pattern == "" then
		return
	end

	local target = config_mod.escape_pattern(pattern) .. "$"

	local default_pairs = store.pairs.default
	for i, pair in ipairs(default_pairs) do
		if pair.pattern.left == target then
			table.remove(default_pairs, i)
			break
		end
	end
end

---@param item table
---@param filetype string
---@return boolean
function M.in_ignore_list(item, filetype)
	return item.not_filetypes ~= nil and item.not_filetypes[filetype] == true
end

return M
