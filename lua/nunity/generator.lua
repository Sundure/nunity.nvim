local uv = vim.uv or vim.loop

local M = {}

local function norm_path(p)
	return (p:gsub("\\", "/"))
end

local function is_abs_path(p)
	return p:sub(1, 1) == "/" or p:match("^%a:[/\\]") ~= nil
end

local function to_abs(root, p)
	p = norm_path(p)
	if is_abs_path(p) then
		return p
	end
	return norm_path(vim.fs.joinpath(root, p))
end

local function to_rel(root, abs_path)
	local r = norm_path(root):gsub("/$", "")
	local p = norm_path(abs_path)
	local prefix = r .. "/"
	if p:sub(1, #prefix) == prefix then
		return p:sub(#prefix + 1)
	end
	return p
end

local function xml_escape(str)
	return (
		tostring(str or "")
			:gsub("&", "&amp;")
			:gsub("<", "&lt;")
			:gsub(">", "&gt;")
			:gsub('"', "&quot;")
			:gsub("'", "&apos;")
	)
end

local function unquote(s)
	s = vim.trim(s)
	if #s >= 2 and s:sub(1, 1) == '"' and s:sub(-1) == '"' then
		s = s:sub(2, -2)
	end
	return s
end

local function guid_for_name(name)
	local h = vim.fn.sha256(name):upper()
	return string.format("{%s-%s-%s-%s-%s}", h:sub(1, 8), h:sub(9, 12), h:sub(13, 16), h:sub(17, 20), h:sub(21, 32))
end

local function read_file(path)
	local f = io.open(path, "rb")
	if not f then
		return nil
	end
	local content = f:read("*a")
	f:close()
	return content
end

local function write_if_changed(path, content)
	local existing = read_file(path)
	if existing == content then
		return false, nil
	end
	local f, err = io.open(path, "wb")
	if not f then
		return nil, err
	end
	f:write(content)
	f:close()
	return true, nil
end

local function is_directory(path, ftype)
	if ftype == "directory" then
		return true
	end
	if ftype ~= nil then
		return false
	end
	local st = uv.fs_stat(path)
	return st ~= nil and st.type == "directory"
end

local function find_latest_editor_dag(root)
	local artifacts_dir = vim.fs.joinpath(root, "Library", "Bee", "artifacts")
	local handle = uv.fs_scandir(artifacts_dir)
	if not handle then
		return nil, "Library/Bee/artifacts not found. Open the project in Unity at least once."
	end

	local best_dir = nil
	local best_mtime = -1

	while true do
		local name, ftype = uv.fs_scandir_next(handle)
		if not name then
			break
		end

		local full_dir = vim.fs.joinpath(artifacts_dir, name)
		if is_directory(full_dir, ftype) and name:match("E[%w_-]*%.dag$") then
			local sub = uv.fs_scandir(full_dir)
			if sub then
				local max_mtime = -1
				local has_rsp = false
				while true do
					local fname, fkind = uv.fs_scandir_next(sub)
					if not fname then
						break
					end
					if (fkind == "file" or fkind == nil) and fname:match("%.rsp2?$") then
						has_rsp = true
						local st = uv.fs_stat(vim.fs.joinpath(full_dir, fname))
						if st and st.mtime and st.mtime.sec > max_mtime then
							max_mtime = st.mtime.sec
						end
					end
				end

				if has_rsp and max_mtime > best_mtime then
					best_mtime = max_mtime
					best_dir = full_dir
				end
			end
		end
	end

	if not best_dir then
		return nil, "No Editor .dag directory with .rsp files found in Library/Bee/artifacts."
	end

	return best_dir, nil
end

local function new_assembly(name)
	return {
		name = name,
		lang_version = "9.0",
		allow_unsafe = false,
		defines = {},
		defines_set = {},
		references = {},
		references_set = {},
		analyzers = {},
		analyzers_set = {},
		sources = {},
		sources_set = {},
	}
end

local function add_unique(list, set, value)
	if value ~= "" and not set[value] then
		set[value] = true
		table.insert(list, value)
	end
end

local function parse_rsp_file(root, rsp_path, asm, visited)
	local abs_rsp = to_abs(root, rsp_path)
	if visited[abs_rsp] then
		return
	end
	visited[abs_rsp] = true

	local content = read_file(abs_rsp)
	if not content then
		return
	end

	content = content:gsub("^\239\187\191", "")

	for raw_line in content:gmatch("[^\r\n]+") do
		local line = vim.trim(raw_line)
		if line ~= "" and line:sub(1, 1) ~= "#" then
			if line:sub(1, 1) == "@" then
				local nested = unquote(line:sub(2))
				if nested ~= "" then
					parse_rsp_file(root, nested, asm, visited)
				end
			else
				local ref = line:match("^[-/]r:(.+)$") or line:match("^[-/]reference:(.+)$")
				local def = not ref and (line:match("^[-/]define:(.+)$") or line:match("^[-/]d:(.+)$"))
				local lv = not ref and not def and line:match("^[-/]langversion:(.+)$")
				local analyzer = not ref
					and not def
					and not lv
					and (line:match("^[-/]a:(.+)$") or line:match("^[-/]analyzer:(.+)$"))

				if ref then
					ref = unquote(ref)
					local _, aliased = ref:match("^([^=/\\]+)=(.+)$")
					if aliased then
						ref = unquote(aliased)
					end
					add_unique(asm.references, asm.references_set, to_abs(root, ref))
				elseif def then
					def = unquote(def)
					for token in def:gmatch("[^;,]+") do
						add_unique(asm.defines, asm.defines_set, vim.trim(token))
					end
				elseif lv then
					asm.lang_version = unquote(lv)
				elseif analyzer then
					add_unique(asm.analyzers, asm.analyzers_set, to_abs(root, unquote(analyzer)))
				elseif line == "-unsafe" or line == "-unsafe+" or line == "/unsafe" or line == "/unsafe+" then
					asm.allow_unsafe = true
				elseif not line:match("^[-/]") then
					local cs = norm_path(unquote(line))
					if cs:lower():sub(-3) == ".cs" then
						local abs_cs = to_abs(root, cs)
						if uv.fs_stat(abs_cs) then
							add_unique(asm.sources, asm.sources_set, to_rel(root, abs_cs))
						end
					end
				end
			end
		end
	end
end

local function find_asmdef_in_dir(root, rel_dir, cache)
	if cache[rel_dir] ~= nil then
		return cache[rel_dir] or nil
	end

	local abs_dir = vim.fs.joinpath(root, rel_dir)
	local handle = uv.fs_scandir(abs_dir)
	if handle then
		while true do
			local name, ftype = uv.fs_scandir_next(handle)
			if not name then
				break
			end
			if (ftype == "file" or ftype == nil) and name:match("%.asmdef$") then
				local raw = read_file(vim.fs.joinpath(abs_dir, name))
				if raw then
					local ok, data = pcall(vim.json.decode, raw)
					if ok and type(data) == "table" and type(data.name) == "string" and data.name ~= "" then
						cache[rel_dir] = data.name
						return data.name
					end
				end
			end
		end
	end

	cache[rel_dir] = false
	return nil
end

local function resolve_assembly_for_cs(root, rel_cs, assemblies_by_name, asmdef_cache)
	local dir = norm_path(vim.fs.dirname(rel_cs))
	while dir and dir ~= "." and dir ~= "" do
		local asmdef_name = find_asmdef_in_dir(root, dir, asmdef_cache)
		if asmdef_name and assemblies_by_name[asmdef_name] then
			return assemblies_by_name[asmdef_name]
		end
		if dir == "Assets" then
			break
		end
		local parent = norm_path(vim.fs.dirname(dir))
		if parent == dir then
			break
		end
		dir = parent
	end

	local is_editor = ("/" .. rel_cs):match("/Editor/") ~= nil
	local is_firstpass = rel_cs:match("^Assets/Plugins/") ~= nil
		or rel_cs:match("^Assets/Standard Assets/") ~= nil
		or rel_cs:match("^Assets/Pro Standard Assets/") ~= nil

	local candidates
	if is_firstpass and is_editor then
		candidates = { "Assembly-CSharp-Editor-firstpass", "Assembly-CSharp-Editor", "Assembly-CSharp" }
	elseif is_firstpass then
		candidates = { "Assembly-CSharp-firstpass", "Assembly-CSharp" }
	elseif is_editor then
		candidates = { "Assembly-CSharp-Editor", "Assembly-CSharp" }
	else
		candidates = { "Assembly-CSharp" }
	end

	for _, name in ipairs(candidates) do
		if assemblies_by_name[name] then
			return assemblies_by_name[name]
		end
	end

	return nil
end

local function inject_new_asset_scripts(root, assemblies_by_name)
	local known_sources = {}
	for _, asm in pairs(assemblies_by_name) do
		for rel_cs in pairs(asm.sources_set) do
			known_sources[rel_cs] = true
		end
	end

	local asmdef_cache = {}
	local added = 0

	local function walk(rel_dir)
		local abs_dir = vim.fs.joinpath(root, rel_dir)
		local handle = uv.fs_scandir(abs_dir)
		if not handle then
			return
		end

		while true do
			local name, ftype = uv.fs_scandir_next(handle)
			if not name then
				break
			end

			if name:sub(1, 1) ~= "." and name:sub(-1) ~= "~" then
				local child_rel = rel_dir .. "/" .. name
				local child_abs = vim.fs.joinpath(root, child_rel)
				if ftype == "directory" then
					walk(child_rel)
				elseif
					(ftype == "file" or (ftype == nil and (uv.fs_stat(child_abs) or {}).type == "file"))
					and name:lower():sub(-3) == ".cs"
				then
					if not known_sources[child_rel] then
						local target = resolve_assembly_for_cs(root, child_rel, assemblies_by_name, asmdef_cache)
						if target then
							add_unique(target.sources, target.sources_set, child_rel)
							known_sources[child_rel] = true
							added = added + 1
						end
					end
				end
			end
		end
	end

	walk("Assets")
	return added
end

local function has_asset_source(asm)
	for _, src in ipairs(asm.sources) do
		if src:match("^Assets/") then
			return true
		end
	end
	return false
end

local function build_csproj(asm, generated_by_name)
	table.sort(asm.sources)
	table.sort(asm.defines)
	table.sort(asm.analyzers)

	local dll_refs = {}
	local project_refs = {}
	local project_refs_set = {}

	for _, dll_path in ipairs(asm.references) do
		local stem = vim.fn.fnamemodify(dll_path, ":t:r")
		if generated_by_name[stem] and stem ~= asm.name then
			if not project_refs_set[stem] then
				project_refs_set[stem] = true
				table.insert(project_refs, generated_by_name[stem])
			end
		else
			table.insert(dll_refs, { name = stem, path = dll_path })
		end
	end

	table.sort(dll_refs, function(a, b)
		return a.path < b.path
	end)
	table.sort(project_refs, function(a, b)
		return a.name < b.name
	end)

	local guid = guid_for_name(asm.name)
	local lines = {
		'<?xml version="1.0" encoding="utf-8"?>',
		'<Project ToolsVersion="4.0" DefaultTargets="Build" xmlns="http://schemas.microsoft.com/developer/msbuild/2003">',
		"  <PropertyGroup>",
		"    <LangVersion>" .. xml_escape(asm.lang_version) .. "</LangVersion>",
		"    <_TargetFrameworkDirectories>non_empty_path</_TargetFrameworkDirectories>",
		"    <_FullFrameworkReferenceAssemblyPaths>non_empty_path</_FullFrameworkReferenceAssemblyPaths>",
		"    <DisableHandlePackageFileConflicts>true</DisableHandlePackageFileConflicts>",
		"  </PropertyGroup>",
		"  <PropertyGroup>",
		"    <Configuration Condition=\" '$(Configuration)' == '' \">Debug</Configuration>",
		"    <Platform Condition=\" '$(Platform)' == '' \">AnyCPU</Platform>",
		"    <ProductVersion>10.0.20506</ProductVersion>",
		"    <SchemaVersion>2.0</SchemaVersion>",
		"    <RootNamespace></RootNamespace>",
		"    <ProjectGuid>" .. guid .. "</ProjectGuid>",
		"    <OutputType>Library</OutputType>",
		"    <AppDesignerFolder>Properties</AppDesignerFolder>",
		"    <AssemblyName>" .. xml_escape(asm.name) .. "</AssemblyName>",
		"    <TargetFrameworkVersion>v4.7.1</TargetFrameworkVersion>",
		"    <FileAlignment>512</FileAlignment>",
		"    <BaseDirectory>.</BaseDirectory>",
		"  </PropertyGroup>",
		"  <PropertyGroup Condition=\" '$(Configuration)|$(Platform)' == 'Debug|AnyCPU' \">",
		"    <DebugSymbols>true</DebugSymbols>",
		"    <DebugType>full</DebugType>",
		"    <Optimize>false</Optimize>",
		"    <OutputPath>Temp/bin/Debug/" .. xml_escape(asm.name) .. "/</OutputPath>",
		"    <DefineConstants>" .. xml_escape(table.concat(asm.defines, ";")) .. "</DefineConstants>",
		"    <ErrorReport>prompt</ErrorReport>",
		"    <WarningLevel>4</WarningLevel>",
		"    <NoWarn>0169,0649</NoWarn>",
		"    <AllowUnsafeBlocks>" .. (asm.allow_unsafe and "True" or "False") .. "</AllowUnsafeBlocks>",
		"  </PropertyGroup>",
		"  <PropertyGroup>",
		"    <NoConfig>true</NoConfig>",
		"    <NoStdLib>true</NoStdLib>",
		"    <AddAdditionalExplicitAssemblyReferences>false</AddAdditionalExplicitAssemblyReferences>",
		"    <ImplicitlyExpandNETStandardFacades>false</ImplicitlyExpandNETStandardFacades>",
		"    <ImplicitlyExpandDesignTimeFacades>false</ImplicitlyExpandDesignTimeFacades>",
		"  </PropertyGroup>",
	}

	table.insert(lines, "  <ItemGroup>")
	for _, src in ipairs(asm.sources) do
		table.insert(lines, '    <Compile Include="' .. xml_escape(src) .. '" />')
	end
	table.insert(lines, "  </ItemGroup>")

	table.insert(lines, "  <ItemGroup>")
	for _, ref in ipairs(dll_refs) do
		table.insert(lines, '    <Reference Include="' .. xml_escape(ref.name) .. '">')
		table.insert(lines, "      <HintPath>" .. xml_escape(ref.path) .. "</HintPath>")
		table.insert(lines, "    </Reference>")
	end
	table.insert(lines, "  </ItemGroup>")

	if #project_refs > 0 then
		table.insert(lines, "  <ItemGroup>")
		for _, pref in ipairs(project_refs) do
			table.insert(lines, '    <ProjectReference Include="' .. xml_escape(pref.name) .. '.csproj">')
			table.insert(lines, "      <Project>" .. guid_for_name(pref.name) .. "</Project>")
			table.insert(lines, "      <Name>" .. xml_escape(pref.name) .. "</Name>")
			table.insert(lines, "    </ProjectReference>")
		end
		table.insert(lines, "  </ItemGroup>")
	end

	if #asm.analyzers > 0 then
		table.insert(lines, "  <ItemGroup>")
		for _, analyzer in ipairs(asm.analyzers) do
			table.insert(lines, '    <Analyzer Include="' .. xml_escape(analyzer) .. '" />')
		end
		table.insert(lines, "  </ItemGroup>")
	end

	table.insert(lines, '  <Import Project="$(MSBuildToolsPath)\\Microsoft.CSharp.targets" />')
	table.insert(lines, "</Project>")
	table.insert(lines, "")

	return table.concat(lines, "\n")
end

local function build_sln(assemblies)
	local cs_type_guid = "{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}"
	local lines = {
		"",
		"Microsoft Visual Studio Solution File, Format Version 12.00",
		"# Visual Studio 15",
	}

	for _, asm in ipairs(assemblies) do
		local guid = guid_for_name(asm.name)
		table.insert(
			lines,
			string.format('Project("%s") = "%s", "%s.csproj", "%s"', cs_type_guid, asm.name, asm.name, guid)
		)
		table.insert(lines, "EndProject")
	end

	table.insert(lines, "Global")
	table.insert(lines, "\tGlobalSection(SolutionConfigurationPlatforms) = preSolution")
	table.insert(lines, "\t\tDebug|Any CPU = Debug|Any CPU")
	table.insert(lines, "\tEndGlobalSection")
	table.insert(lines, "\tGlobalSection(ProjectConfigurationPlatforms) = postSolution")

	for _, asm in ipairs(assemblies) do
		local guid = guid_for_name(asm.name)
		table.insert(lines, string.format("\t\t%s.Debug|Any CPU.ActiveCfg = Debug|Any CPU", guid))
		table.insert(lines, string.format("\t\t%s.Debug|Any CPU.Build.0 = Debug|Any CPU", guid))
	end

	table.insert(lines, "\tEndGlobalSection")
	table.insert(lines, "\tGlobalSection(SolutionProperties) = preSolution")
	table.insert(lines, "\t\tHideSolutionNode = FALSE")
	table.insert(lines, "\tEndGlobalSection")
	table.insert(lines, "EndGlobal")
	table.insert(lines, "")

	return table.concat(lines, "\n")
end

function M.generate(root, opts)
	opts = opts or {}
	local include_packages = opts.include_packages == true

	local dag_dir, err = find_latest_editor_dag(root)
	if not dag_dir then
		return nil, err
	end

	local handle = uv.fs_scandir(dag_dir)
	if not handle then
		return nil, "Failed to read directory: " .. dag_dir
	end

	local assemblies_by_name = {}
	while true do
		local name, ftype = uv.fs_scandir_next(handle)
		if not name then
			break
		end
		if (ftype == "file" or ftype == nil) and name:match("%.rsp$") then
			local asm_name = name:sub(1, -5)
			local asm = new_assembly(asm_name)
			local visited = {}
			parse_rsp_file(root, vim.fs.joinpath(dag_dir, name), asm, visited)
			parse_rsp_file(root, vim.fs.joinpath(dag_dir, asm_name .. ".rsp2"), asm, visited)
			assemblies_by_name[asm_name] = asm
		end
	end

	local added_scripts = inject_new_asset_scripts(root, assemblies_by_name)

	local targets = {}
	local generated_by_name = {}
	for _, asm in pairs(assemblies_by_name) do
		if #asm.sources > 0 and (include_packages or has_asset_source(asm)) then
			table.insert(targets, asm)
			generated_by_name[asm.name] = asm
		end
	end

	if #targets == 0 then
		return nil, "No C# assemblies found in " .. dag_dir
	end

	table.sort(targets, function(a, b)
		return a.name < b.name
	end)

	local written = 0
	for _, asm in ipairs(targets) do
		local csproj_path = vim.fs.joinpath(root, asm.name .. ".csproj")
		local changed, werr = write_if_changed(csproj_path, build_csproj(asm, generated_by_name))
		if werr then
			return nil, "Failed to write " .. csproj_path .. ": " .. werr
		end
		if changed then
			written = written + 1
		end
	end

	local project_name = vim.fn.fnamemodify(norm_path(root):gsub("/$", ""), ":t")
	local sln_path = vim.fs.joinpath(root, project_name .. ".sln")
	local sln_changed, sln_err = write_if_changed(sln_path, build_sln(targets))
	if sln_err then
		return nil, "Failed to write " .. sln_path .. ": " .. sln_err
	end
	if sln_changed then
		written = written + 1
	end

	return {
		sln_path = sln_path,
		project_count = #targets,
		written_files = written,
		added_scripts = added_scripts,
		dag_dir = dag_dir,
	},
		nil
end

return M
