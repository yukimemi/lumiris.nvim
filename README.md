<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/yukimemi/lumiris.nvim/main/assets/logo-dark.svg">
  <img src="https://raw.githubusercontent.com/yukimemi/lumiris.nvim/main/assets/logo.svg" alt="lumiris — auto-rotate your Neovim colorschemes" width="520">
</picture>

<p><em>auto-rotate your Neovim colorschemes.</em></p>

[![CI](https://github.com/yukimemi/lumiris.nvim/actions/workflows/ci.yml/badge.svg)](https://github.com/yukimemi/lumiris.nvim/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](https://github.com/yukimemi/lumiris.nvim/blob/main/LICENSE)
[![Neovim 0.10+](https://img.shields.io/badge/Neovim-0.10+-57A143?logo=neovim&logoColor=white)](https://neovim.io)

</div>

Automatically rotate through your installed colorschemes, with per-scheme
like/hate preferences that persist across sessions. A pure-Lua, Neovim-only
rewrite of [lumiris.vim](https://github.com/yukimemi/lumiris.vim) (no Deno /
denops dependency).

## Requirements

- Neovim >= 0.10 (`vim.uv`, `vim.health.start`)

## Install

With [rvpm](https://github.com/yukimemi/rvpm) (recommended):

```sh
rvpm add yukimemi/lumiris.nvim --on-event CursorHold --on-cmd '/^Lumiris.*$/'
# or pass setup options inline
rvpm add yukimemi/lumiris.nvim --setup '{ interval = 3600 }'
```

Or in `config.toml`:

```toml
[[plugins]]
url = "https://github.com/yukimemi/lumiris.nvim"
on_event = "CursorHold"
on_cmd = ["/^Lumiris.*$/"]
setup = {} # or setup = { interval = 3600 }
```

> Here `setup()` is **required**: the commands come up either way, but nothing
> is switched automatically until `require("lumiris").setup(...)` installs the
> autocmds. **rvpm >= 3.48.0 handles it for you** — give the `[[plugins]]` entry
> a `setup` field and rvpm calls `require("lumiris").setup(<opts>)` right before
> the plugin's `after.lua`. `setup = {}` calls it with no options;
> `setup = { interval = 3600 }` passes that table as the options. Leave `setup`
> out and rvpm never calls setup at all. Do not set the plugin up twice: with
> `setup` present, never call `require("lumiris").setup(...)` from a hook as
> well. Use a hook (`rvpm edit yukimemi/lumiris.nvim --after`) when the options
> need a Lua function, which TOML cannot express — and when a single setup call
> needs both plain data and a Lua function, keep the whole call in `after.lua`
> and omit `setup`.

Or with [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "yukimemi/lumiris.nvim",
  event = "VeryLazy",
  opts = {
    interval = 3600, -- seconds between automatic switches (0 = on every event)
  },
}
```

`opts` is passed straight to `require("lumiris").setup()`.

## Configuration

Defaults:

```lua
require("lumiris").setup({
  notify = false,                          -- vim.notify for background events (gated by log_level)
  log_level = "warn",                      -- "trace"|"debug"|"info"|"warn"|"error"
  interval = 3600,                         -- seconds; 0 = switch on every event
  events = { "FocusLost", "CursorHold" },  -- events that may trigger a switch (rate-limited by interval)
  background = nil,                        -- "dark"|"light"|nil (force &background before applying)
  dark_only = false,                       -- rotate only to dark palettes
  light_only = false,                      -- rotate only to light palettes
  include = {},                            -- allowlist of colorscheme names (empty = all installed)
  exclude = {},                            -- denylist of colorscheme names
  state_path = vim.fn.stdpath("state") .. "/lumiris/prefs.json",
})
```

`interval` rate-limits switching: events fire often (e.g. `CursorHold`) but the
colorscheme only changes once `interval` seconds have elapsed. Set `interval = 0`
to switch on *every* event instead.

Set either `dark_only = true` or `light_only = true` to filter by the
colorscheme's actual `Normal` background, not the value of `&background`.
Schemes without an explicit RGB background (for example, transparent schemes)
are skipped. Lumiris checks each candidate at `SourcePost`, before Neovim runs
`ColorScheme` hooks. If `SourcePost` is disabled, the check happens after
loading. `ColorSchemePre` still allows lazy-loaded themes to load. If none
match, Lumiris restores the previous global highlights without reloading the
previous colorscheme. Both filters also apply to `:LumirisChange`.

`setup()` picks a colorscheme immediately when none is active yet, so a fresh
session never sits on `default` waiting for the first `interval` to elapse. If
your config already set a colorscheme, it is left untouched.

## Commands

| Command | Action |
| --- | --- |
| `:LumirisChange` | Switch to a new colorscheme now (ignores the interval) |
| `:LumirisLike` | Boost the current colorscheme (picked more often) |
| `:LumirisHate` | Exclude the current colorscheme and switch away |
| `:LumirisEnable` / `:LumirisDisable` / `:LumirisToggle` | Control automatic switching |

The commands are available without calling `setup()`; only the automatic
rotation needs `setup()`.

## Lua API

```lua
local lumiris = require("lumiris")
lumiris.change()         -- == :LumirisChange
lumiris.like("habamax")  -- defaults to current colorscheme
lumiris.hate("blue")
lumiris.enable()
lumiris.disable()
lumiris.candidates()     -- string[] of candidates before checking their palettes
```

Preferences are stored as JSON at `state_path`.

## Health

```vim
:checkhealth lumiris
```

## License

MIT
