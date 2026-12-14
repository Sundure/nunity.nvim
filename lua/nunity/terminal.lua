local uv = vim.uv or vim.loop

local M = {}

M.DEFAULT_ENV_VAR = "UNITY_TERMINAL"

local DEFAULT_ORDER = {
	"ghostty",
	"kitty",
	"alacritty",
	"wezterm",
	"foot",
	"konsole",
	"gnome-terminal",
	"xfce4-terminal",
	"tilix",
	"st",
	"urxvt",
	"xterm",
}

local PRESETS = {
	ghostty = {
		bin = "ghostty",
		args = { "--working-directory={cwd}", "-e", "{cmd}" },
	},
	kitty = {
		bin = "kitty",
		args = { "--directory", "{cwd}", "--", "{cmd}" },
	},
	alacritty = {
		bin = "alacritty",
		args = { "--working-directory", "{cwd}", "-e", "{cmd}" },
	},
	wezterm = {
		bin = "wezterm",
		args = { "start", "--cwd", "{cwd}", "--", "{cmd}" },
	},
	foot = {
		bin = "foot",
		args = { "-D", "{cwd}", "{cmd}" },
	},
	konsole = {
		bin = "konsole",
		args = { "--workdir", "{cwd}", "-e", "{cmd}" },
	},
	["gnome-terminal"] = {
		bin = "gnome-terminal",
		args = { "--working-directory={cwd}", "--", "{cmd}" },
	},
	["xfce4-terminal"] = {
		bin = "xfce4-terminal",
		args = { "--working-directory={cwd}", "-x", "{cmd}" },
	},
	tilix = {
		bin = "tilix",
		args = { "-w", "{cwd}", "-e", "{cmd_str}" },
	},
	st = {
		bin = "st",
		args = { "-e", "{cmd}" },
	},
	urxvt = {
		bin = "urxvt",
		args = { "-cd", "{cwd}", "-e", "{cmd}" },
	},
	xterm = {
		bin = "xterm",
		args = { "-e", "{cmd}" },
	},
}

local BLOCKED_ENV = {
	LD_LIBRARY_PATH = true,
	LD_PRELOAD = true,
	MONO_PATH = true,
	MONO_GAC_PREFIX = true,
	MONO_CONFIG = true,
	MONO_CFG_DIR = true,
	MONO_ENV_OPTIONS = true,
	MSBuildSDKsPath = true,
	MSBUILD_EXE_PATH = true,
	MSBuildExtensionsPath = true,
	DOTNET_BUNDLE_EXTRACT_BASE_DIR = true,
	APPDIR = true,
	APPIMAGE = true,
	ARGV0 = true,
	OWD = true,
	ELECTRON_RUN_AS_NODE = true,
}

local function split_command(str)
	local tokens = {}
	local current = {}
	local quote = nil
	local escaped = false

	for i = 1, #str do
		local c = str:sub(i, i)
		if escaped then
			table.insert(current, c)
			escaped = false
		elseif c == "\\" and quote ~= "'" then
			escaped = true
		elseif quote then
			if c == quote then
				quote = nil
			else
				table.insert(current, c)
			end
		elseif c == '"' or c == "'" then
			quote = c
		elseif c:match("%s") then
			if #current > 0 then
				table.insert(tokens, table.concat(current))
				current = {}
			end
		else
			table.insert(current, c)
		end
	end

	if #current > 0 then
		table.insert(tokens, table.concat(current))
	end

	return tokens
end

local function shell_quote(s)
	return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function fish_quote(s)
	return "'" .. tostring(s):gsub("\\", "\\\\"):gsub("'", "\\'") .. "'"
end

local function build_clean_env()
	local env_map = vim.fn.environ()
	local out = {}
	for k, v in pairs(env_map) do
		if not BLOCKED_ENV[k] then
			table.insert(out, k .. "=" .. tostring(v))
		end
	end
	return out
end

local function wrap_with_shell(cmd_argv)
	local shell = vim.env.SHELL
	if not shell or vim.trim(shell) == "" or vim.fn.executable(shell) ~= 1 then
		return cmd_argv
	end

	local name = vim.fn.fnamemodify(shell, ":t")
	if name == "fish" then
		local parts = {}
		for _, part in ipairs(cmd_argv) do
			table.insert(parts, fish_quote(part))
		end
		return { shell, "-i", "-l", "-c", "exec " .. table.concat(parts, " ") }
	elseif name == "zsh" or name == "bash" then
		local wrapped = { shell, "-i", "-l", "-c", 'exec "$@"', "_" }
		for _, part in ipairs(cmd_argv) do
			table.insert(wrapped, part)
		end
		return wrapped
	else
		local wrapped = { shell, "-l", "-c", 'exec "$@"', "_" }
		for _, part in ipairs(cmd_argv) do
			table.insert(wrapped, part)
		end
		return wrapped
	end
end

local function spec_from_string(raw, custom_map)
	local trimmed = vim.trim(raw)
	if trimmed == "" then
		return nil
	end

	if custom_map[trimmed] then
		local entry = custom_map[trimmed]
		if type(entry) == "table" and type(entry.bin) == "string" and entry.bin ~= "" then
			return {
				bin = entry.bin,
				args = entry.args or { "-e", "{cmd}" },
			}
		elseif type(entry) == "string" then
			return spec_from_string(entry, {})
		end
	end

	if PRESETS[trimmed] then
		return {
			bin = PRESETS[trimmed].bin,
			args = PRESETS[trimmed].args,
		}
	end

	local tokens = split_command(trimmed)
	if #tokens == 0 then
		return nil
	end

	if #tokens == 1 then
		local bin = tokens[1]
		local base = vim.fn.fnamemodify(bin, ":t")
		if custom_map[base] and type(custom_map[base]) == "table" then
			return {
				bin = bin,
				args = custom_map[base].args or { "-e", "{cmd}" },
			}
		end
		if PRESETS[base] then
			return {
				bin = bin,
				args = PRESETS[base].args,
			}
		end
		return {
			bin = bin,
			args = { "-e", "{cmd}" },
		}
	end

	local args = {}
	for i = 2, #tokens do
		table.insert(args, tokens[i])
	end
	return {
		bin = tokens[1],
		args = args,
	}
end

local function resolve_spec(entry, custom_map)
	if type(entry) == "table" and type(entry.bin) == "string" and entry.bin ~= "" then
		return {
			bin = entry.bin,
			args = entry.args or { "-e", "{cmd}" },
		}
	end
	if type(entry) == "string" then
		return spec_from_string(entry, custom_map)
	end
	return nil
end

local function build_args(spec, cwd, cmd_argv)
	local quoted = {}
	for _, part in ipairs(cmd_argv) do
		table.insert(quoted, shell_quote(part))
	end
	local cmd_str = table.concat(quoted, " ")

	local out = {}
	local has_cmd = false
	for _, arg in ipairs(spec.args or {}) do
		if arg == "{cmd}" then
			has_cmd = true
			for _, part in ipairs(cmd_argv) do
				table.insert(out, part)
			end
		elseif arg == "{cmd_str}" then
			has_cmd = true
			table.insert(out, cmd_str)
		else
			local replaced = arg:gsub("{cwd}", function()
				return cwd
			end)
			if replaced:find("{cmd_str}", 1, true) then
				has_cmd = true
				replaced = replaced:gsub("{cmd_str}", function()
					return cmd_str
				end)
			end
			table.insert(out, replaced)
		end
	end

	if not has_cmd then
		for _, part in ipairs(cmd_argv) do
			table.insert(out, part)
		end
	end

	return out
end

function M.resolve(cfg)
	cfg = cfg or {}
	local custom = type(cfg.custom) == "table" and cfg.custom or {}
	local env_var = (type(cfg.env_var) == "string" and cfg.env_var ~= "") and cfg.env_var or M.DEFAULT_ENV_VAR
	local has_custom_order = type(cfg.order) == "table" and #cfg.order > 0
	local order = has_custom_order and cfg.order or DEFAULT_ORDER

	local candidates = {}

	local unity_term = vim.env[env_var]
	if unity_term and vim.trim(unity_term) ~= "" then
		table.insert(candidates, { value = unity_term, source = "$" .. env_var })
	end

	local sys_term = vim.env.TERMINAL
	if not has_custom_order and sys_term and vim.trim(sys_term) ~= "" then
		table.insert(candidates, { value = sys_term, source = "$TERMINAL" })
	end

	for _, item in ipairs(order) do
		table.insert(candidates, { value = item, source = has_custom_order and "config.order" or "default" })
	end

	if has_custom_order and sys_term and vim.trim(sys_term) ~= "" then
		table.insert(candidates, { value = sys_term, source = "$TERMINAL" })
	end

	for _, cand in ipairs(candidates) do
		local spec = resolve_spec(cand.value, custom)
		if spec then
			local bin = vim.fn.expand(spec.bin)
			if vim.fn.executable(bin) == 1 then
				spec.bin = bin
				spec.source = cand.source
				return spec
			end
		end
	end

	return nil
end

function M.launch(cfg, cwd, cmd_argv)
	local spec = M.resolve(cfg)
	if not spec then
		return false, "No supported terminal found. Set $UNITY_TERMINAL or configure terminals in setup()."
	end

	local wrapped_cmd = wrap_with_shell(cmd_argv)
	local args = build_args(spec, cwd, wrapped_cmd)
	local handle, err = uv.spawn(spec.bin, {
		args = args,
		cwd = cwd,
		env = build_clean_env(),
		detached = true,
		stdio = { nil, nil, nil },
	})

	if not handle then
		return false, "Failed to launch terminal '" .. spec.bin .. "': " .. tostring(err)
	end

	handle:unref()
	return true, nil
end

return M
