local uv = vim.uv or vim.loop

local M = {}

local active_socket = nil

local function normalize_root(root)
	local real = uv.fs_realpath(root) or vim.fn.fnamemodify(root, ":p")
	return (real:gsub("\\", "/"):gsub("/$", ""))
end

local function get_runtime_dir()
	local candidates = { vim.env.XDG_RUNTIME_DIR, vim.env.TMPDIR, "/tmp" }
	for _, dir in ipairs(candidates) do
		if dir and dir ~= "" then
			local st = uv.fs_stat(dir)
			if st and st.type == "directory" then
				return dir
			end
		end
	end
	return "/tmp"
end

local function is_alive(sock_path)
	local st = uv.fs_stat(sock_path)
	if not st then
		return false
	end
	local ok, chan = pcall(vim.fn.sockconnect, "pipe", sock_path, { rpc = true })
	if ok and chan and chan > 0 then
		pcall(vim.fn.chanclose, chan)
		return true
	end
	pcall(uv.fs_unlink, sock_path)
	return false
end

function M.get_socket_path(root)
	local norm = normalize_root(root)
	local hash = vim.fn.sha256(norm):sub(1, 16)
	return vim.fs.joinpath(get_runtime_dir(), "nunity-" .. hash .. ".sock")
end

function M.ensure_server(root)
	if not root or root == "" then
		return nil
	end
	local sock_path = M.get_socket_path(root)
	if vim.v.servername == sock_path or active_socket == sock_path then
		active_socket = sock_path
		return sock_path
	end
	if is_alive(sock_path) then
		return sock_path
	end
	if active_socket and active_socket ~= vim.v.servername then
		pcall(vim.fn.serverstop, active_socket)
		active_socket = nil
	end
	local ok, started = pcall(vim.fn.serverstart, sock_path)
	if ok and started and started ~= "" then
		active_socket = started
		return started
	end
	return nil
end

function M.stop_server()
	if active_socket and active_socket ~= vim.v.servername then
		pcall(vim.fn.serverstop, active_socket)
	end
	active_socket = nil
end

function M.open_in_server(sock_path, file, line, col)
	if not sock_path or sock_path == "" then
		return false
	end
	local st = uv.fs_stat(sock_path)
	if not st then
		return false
	end
	local ok, chan = pcall(vim.fn.sockconnect, "pipe", sock_path, { rpc = true })
	if not ok or not chan or chan <= 0 then
		pcall(uv.fs_unlink, sock_path)
		return false
	end

	local code = [[
local file, line, col = ...
local mode = vim.fn.mode()
if mode == "i" or mode == "t" then
	vim.cmd("stopinsert")
end
vim.cmd.edit(vim.fn.fnameescape(file))
if type(line) == "number" and line > 0 then
	local max_line = vim.api.nvim_buf_line_count(0)
	local target_line = math.min(line, max_line)
	local target_col = (type(col) == "number" and col > 0) and (col - 1) or 0
	local line_text = vim.api.nvim_buf_get_lines(0, target_line - 1, target_line, false)[1] or ""
	target_col = math.min(target_col, math.max(0, #line_text))
	pcall(vim.api.nvim_win_set_cursor, 0, { target_line, target_col })
	pcall(vim.cmd, "normal! zz")
end
]]

	local ok_exec = pcall(vim.rpcrequest, chan, "nvim_exec_lua", code, { file, line or 0, col or 0 })
	pcall(vim.fn.chanclose, chan)
	return ok_exec
end

return M
