# nunity.nvim

Neovim plugin for Unity projects. Generates `.sln` and `.csproj` files from Unity's `Library/Bee/artifacts` cache without installing any packages or scripts inside `Assets/`, and handles double-clicking scripts in Unity Editor using per-project Neovim sockets.

## Requirements

- Neovim >= 0.10
- Unity (tested on major versions from 2022 to 6.7; other versions may work too. The project needs to be opened in Unity at least once so `Library/Bee/artifacts/` exists)
- OS: Linux (macOS is untested; Windows is not supported)

## Installation

### lazy.nvim

```lua
{
	"Sundure/nunity.nvim",
	build = "chmod +x bin/nunity-open",
	opts = {},
}
```

### Manual / Local

```bash
chmod +x /path/to/NUnity/bin/nunity-open
```

## Unity Setup

1. Open any file inside your Unity project in Neovim and run `:UnityExternalEditorInfo`.
2. In Unity, open `Edit -> Preferences -> External Tools`.
3. Set:
   - **External Script Editor:** `/path/to/NUnity/bin/nunity-open`
   - **External Script Editor Args:** `$(File) $(Line) $(Column)`

Do not wrap `$(File)` in quotes on Linux. Unity passes arguments directly without a shell, so quotes become part of the filename. `nunity-open` already handles paths with spaces.

## Configuration

Default config:

```lua
require("nunity").setup({
	auto_regen = true, -- regenerate on BufWritePost (*.cs, *.asmdef) and FocusGained
	include_packages = false, -- include Packages/ assemblies in the solution
	notify_on_auto_regen = true,
	debounce_ms = 250,
	auto_socket = true, -- start a per-project RPC socket automatically
	terminals = {
		env_var = "UNITY_TERMINAL",
		order = nil, -- custom terminal priority list; nil uses built-in order
		custom = {}, -- custom terminal definitions
	},
})
```

### Terminals

If no Neovim instance is running for the project when you double-click a file in Unity, `nunity-open` opens Neovim in a new terminal window. Terminal settings are saved to `<stdpath("data")>/nunity.json` on `setup()` so the launcher can read them before Neovim starts.

Resolution order:

`$UNITY_TERMINAL` (or `terminals.env_var`) -> `terminals.order` (if set) -> `$TERMINAL` -> built-in presets (`ghostty`, `kitty`, `alacritty`, `wezterm`, `foot`, `konsole`, `gnome-terminal`, `xfce4-terminal`, `tilix`, `st`, `urxvt`, `xterm`).

When `terminals.order` is `nil`, `$TERMINAL` is checked before the built-in presets.

#### Override with an environment variable

```bash
export UNITY_TERMINAL="kitty"
# or a full path
export UNITY_TERMINAL="/usr/bin/alacritty"
# or a custom command
export UNITY_TERMINAL='wezterm start --cwd {cwd} -- {cmd}'
```

#### Custom terminal and order in Lua

```lua
require("nunity").setup({
	terminals = {
		order = { "myterm", "kitty", "alacritty" },
		custom = {
			myterm = {
				bin = "myterm",
				args = { "--working-dir", "{cwd}", "-e", "{cmd}" },
			},
		},
	},
})
```

Placeholders for `args`:
- `{cwd}` - Unity project root
- `{cmd}` - expanded Neovim argv list
- `{cmd_str}` - shell-quoted command string (for terminals that take a single string after `-e`, like `tilix`)

## Commands

- `:UnityRegen` - regenerate `.sln` and `.csproj` for `Assets/` assemblies (`:UnityRegen!` also includes `Packages/`).
- `:UnityExternalEditorInfo` - print launcher path, Unity args, project socket path, and resolved terminal.
- `:FindUnityRoot` - print the detected Unity project root.

## Troubleshooting

- **`Library/Bee/artifacts not found`**: Open the project in Unity once and wait for script compilation to finish.
- **C# LSP does not attach after double-clicking from Unity**: Run `:lua print(vim.fn.getcwd(), vim.fn.exepath("dotnet"))` inside the opened Neovim window. `cwd` should be the Unity project root, and `dotnet` should point to your SDK binary. Make sure `PATH` and `DOTNET_ROOT` are exported in your shell config.
- **Double-click in Unity does nothing**: Check that `bin/nunity-open` is executable (`chmod +x`), then test it directly in a terminal to see stderr output:
  ```bash
  /path/to/NUnity/bin/nunity-open /path/to/Project/Assets/Scripts/Player.cs 10 1
  ```

