local M = {}

local data_path = vim.fs.joinpath(vim.fn.stdpath("data"), "nunity.json")

function M.load()
	local file = io.open(data_path, "r")
	if not file then
		return {}
	end

	local content = file:read("*a")
	file:close()

	local status, data = pcall(vim.json.decode, content)
	if not status or type(data) ~= "table" then
		return {}
	end

	return data
end

function M.save(data)
	local status, encoded_data = pcall(vim.json.encode, data)
	if not status then
		vim.notify("[nunity] Failed to encode JSON", vim.log.levels.ERROR)
		return false
	end

	local file = io.open(data_path, "w+")
	if not file then
		vim.notify("[nunity] Failed to write storage file", vim.log.levels.ERROR)
		return false
	end

	file:write(encoded_data)
	file:close()
	return true
end

return M
