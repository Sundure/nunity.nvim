local uv = vim.uv or vim.loop
local generator = require("nunity.generator")

local M = {}

local function is_unity_root(name, path)
	if name ~= "ProjectSettings" then
		return false
	end
	return uv.fs_stat(vim.fs.joinpath(path, "Assets")) ~= nil
end

function M.find_project_root(source)
	if source ~= nil then
		return vim.fs.root(source, is_unity_root)
	end
	return vim.fs.root(0, is_unity_root) or vim.fs.root(vim.fn.getcwd(), is_unity_root)
end

function M.regenerate(opts)
	opts = opts or {}
	local root = M.find_project_root(opts.source)
	if not root then
		if not opts.silent then
			vim.notify("[nunity] Unity project root not found", vim.log.levels.ERROR)
		end
		return nil
	end

	local res, err = generator.generate(root, {
		include_packages = opts.include_packages,
	})

	if not res then
		if not opts.silent then
			vim.notify("[nunity] " .. err, vim.log.levels.ERROR)
		end
		return nil
	end

	if not opts.silent then
		if res.written_files > 0 then
			vim.notify(
				string.format(
					"[nunity] Updated %d file(s) (%d project(s), new .cs: %d)",
					res.written_files,
					res.project_count,
					res.added_scripts
				),
				vim.log.levels.INFO
			)
		else
			vim.notify(
				string.format("[nunity] Solution and %d project(s) already up to date", res.project_count),
				vim.log.levels.INFO
			)
		end
	end

	return res
end

return M
