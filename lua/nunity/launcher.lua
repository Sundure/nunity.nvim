local source = debug.getinfo(1, "S").source:sub(2)
local module_dir = vim.fs.dirname(vim.fn.fnamemodify(source, ":p"))
local lua_root = vim.fs.dirname(module_dir)
package.path = lua_root .. "/?.lua;" .. lua_root .. "/?/init.lua;" .. package.path

local runner = require("nunity.runner")
local socket = require("nunity.socket")
local storage = require("nunity.storage")
local terminal = require("nunity.terminal")

local function strip_quotes(s)
	s = vim.trim(s)
	if #s >= 2 then
		local first = s:sub(1, 1)
		local last = s:sub(-1)
		if (first == '"' and last == '"') or (first == "'" and last == "'") then
			return s:sub(2, -2)
		end
	end
	return s
end

local function parse_args(argv)
	local count = #argv
	if count == 0 then
		return nil, 0, 0
	end

	if count == 1 then
		return strip_quotes(argv[1]), 0, 0
	end

	local last_num = tonumber(argv[count])
	local prev_num = count >= 3 and tonumber(argv[count - 1]) or nil

	if last_num and prev_num then
		return strip_quotes(table.concat(argv, " ", 1, count - 2)), prev_num, last_num
	elseif last_num then
		return strip_quotes(table.concat(argv, " ", 1, count - 1)), last_num, 0
	end

	return strip_quotes(table.concat(argv, " ", 1, count)), 0, 0
end

local file_arg, line, col = parse_args(_G.arg)
if not file_arg or file_arg == "" then
	io.stderr:write("[nunity] Usage: nunity-open <file> [line] [col]\n")
	os.exit(1)
end

local file = vim.fn.fnamemodify(file_arg, ":p")
local root = runner.find_project_root(file)
local cwd = root or vim.fs.dirname(file)
local sock_path = socket.get_socket_path(cwd)

if socket.open_in_server(sock_path, file, line, col) then
	os.exit(0)
end

local saved = storage.load()
local nvim_bin = (vim.v.progpath and vim.v.progpath ~= "") and vim.v.progpath or "nvim"
local nvim_cmd = {
	nvim_bin,
	"--cmd",
	"cd " .. vim.fn.fnameescape(cwd),
	"--listen",
	sock_path,
}

if line > 0 then
	if col > 0 then
		table.insert(nvim_cmd, string.format("+call cursor(%d,%d)", line, col))
	else
		table.insert(nvim_cmd, "+" .. tostring(line))
	end
end
table.insert(nvim_cmd, file)

local ok, err = terminal.launch(saved.terminals, cwd, nvim_cmd)
if not ok then
	io.stderr:write("[nunity] " .. tostring(err) .. "\n")
	os.exit(1)
end

os.exit(0)
