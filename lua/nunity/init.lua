local uv = vim.uv or vim.loop
local storage = require("nunity.storage")
local runner = require("nunity.runner")
local socket = require("nunity.socket")
local terminal = require("nunity.terminal")

local M = {}

local default_config = {
	auto_regen = true,
	include_packages = false,
	notify_on_auto_regen = true,
	debounce_ms = 250,
	auto_socket = true,
	terminals = {
		env_var = terminal.DEFAULT_ENV_VAR,
		order = nil,
		custom = {},
	},
}

local config = default_config
local debounce_timer = nil

local function get_launcher_path()
	local source = debug.getinfo(1, "S").source:sub(2)
	local module_dir = vim.fs.dirname(vim.fn.fnamemodify(source, ":p"))
	local lua_root = vim.fs.dirname(module_dir)
	local plugin_root = vim.fs.dirname(lua_root)
	return vim.fs.joinpath(plugin_root, "bin", "nunity-open")
end

local function ensure_project_socket()
	if not config.auto_socket then
		return
	end
	local root = runner.find_project_root()
	if root then
		socket.ensure_server(root)
	end
end

local function schedule_auto_regen()
	if not config.auto_regen then
		return
	end

	if debounce_timer then
		debounce_timer:stop()
	else
		debounce_timer = uv.new_timer()
	end

	debounce_timer:start(
		config.debounce_ms,
		0,
		vim.schedule_wrap(function()
			local res = runner.regenerate({
				include_packages = config.include_packages,
				silent = true,
			})
			if res and res.written_files > 0 and config.notify_on_auto_regen then
				vim.notify(
					string.format("[nunity] Auto-updated solution/projects (%d file(s))", res.written_files),
					vim.log.levels.INFO
				)
			end
		end)
	)
end

function M.setup(opts)
	config = vim.tbl_deep_extend("force", {}, default_config, opts or {})

	storage.save({
		terminals = {
			env_var = config.terminals.env_var,
			order = config.terminals.order,
			custom = config.terminals.custom,
		},
	})

	ensure_project_socket()

	vim.api.nvim_create_user_command("FindUnityRoot", function()
		local root = runner.find_project_root()
		if root then
			vim.notify(root, vim.log.levels.INFO)
		else
			vim.notify("[nunity] Unity project root not found", vim.log.levels.ERROR)
		end
	end, {})

	vim.api.nvim_create_user_command("UnityRegen", function(cmd_opts)
		runner.regenerate({
			include_packages = cmd_opts.bang or config.include_packages,
			silent = false,
		})
	end, { bang = true })

	vim.api.nvim_create_user_command("UnityExternalEditorInfo", function()
		local launcher = get_launcher_path()
		local root = runner.find_project_root()
		local resolved_term = terminal.resolve(config.terminals)
		local lines = {
			"External Script Editor: " .. launcher,
			"External Script Editor Args: $(File) $(Line) $(Column)",
			"Project Socket: " .. (root and socket.get_socket_path(root) or "not in a Unity project"),
			"Resolved Terminal: "
				.. (resolved_term and (resolved_term.bin .. " (" .. resolved_term.source .. ")") or "none found"),
		}
		vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO)
	end, {})

	local group = vim.api.nvim_create_augroup("NUnity", { clear = true })

	if config.auto_socket then
		vim.api.nvim_create_autocmd({ "BufEnter", "DirChanged" }, {
			group = group,
			callback = ensure_project_socket,
		})

		vim.api.nvim_create_autocmd("VimLeavePre", {
			group = group,
			callback = function()
				socket.stop_server()
			end,
		})
	end

	if config.auto_regen then
		vim.api.nvim_create_autocmd("BufWritePost", {
			group = group,
			pattern = { "*.cs", "*.asmdef" },
			callback = function()
				if runner.find_project_root() then
					schedule_auto_regen()
				end
			end,
		})

		vim.api.nvim_create_autocmd("FocusGained", {
			group = group,
			callback = function()
				if runner.find_project_root() then
					schedule_auto_regen()
				end
			end,
		})
	end
end

return M
