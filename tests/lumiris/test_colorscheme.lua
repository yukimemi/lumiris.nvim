local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      require("lumiris.config").setup({ state_path = vim.fn.tempname() })
      package.loaded["lumiris.state"] = nil
    end,
  },
})

T["candidates honor the exclude list"] = function()
  require("lumiris.config").setup({ state_path = vim.fn.tempname(), exclude = { "desert" } })
  package.loaded["lumiris.state"] = nil
  local cands = require("lumiris.colorscheme").candidates()
  eq(vim.tbl_contains(cands, "desert"), false)
end

T["candidates honor the include allowlist"] = function()
  require("lumiris.config").setup({ state_path = vim.fn.tempname(), include = { "default" } })
  package.loaded["lumiris.state"] = nil
  local cands = require("lumiris.colorscheme").candidates()
  eq(cands, { "default" })
end

T["hated colorschemes drop out of candidates"] = function()
  local state = require("lumiris.state")
  local cands = require("lumiris.colorscheme").candidates()
  if #cands == 0 then
    MiniTest.skip("no colorschemes available")
  end
  local victim = cands[1]
  state.hate(victim)
  local after = require("lumiris.colorscheme").candidates()
  eq(vim.tbl_contains(after, victim), false)
end

T["pick avoids the current colorscheme"] = function()
  local cs = require("lumiris.colorscheme")
  local cands = cs.candidates()
  if #cands < 2 then
    MiniTest.skip("need >= 2 colorschemes")
  end
  local current = cands[1]
  for _ = 1, 30 do
    eq(cs.pick(current) ~= current, true)
  end
end

T["pick returns nil when nothing is available"] = function()
  require("lumiris.config").setup({ state_path = vim.fn.tempname(), include = { "definitely-not-a-real-scheme" } })
  package.loaded["lumiris.state"] = nil
  eq(require("lumiris.colorscheme").pick(nil), nil)
end

T["colors_path discovers off-runtimepath colorschemes"] = function()
  -- Lay out <root>/github.com/acme/demo.nvim/colors/lumiris_demo.lua
  local root = vim.fn.tempname()
  local plug = root .. "/github.com/acme/demo.nvim/colors"
  vim.fn.mkdir(plug, "p")
  local fd = assert(io.open(plug .. "/lumiris_demo.lua", "w"))
  fd:write("-- fake colorscheme for tests\n")
  fd:close()

  require("lumiris.config").setup({ state_path = vim.fn.tempname(), colors_path = { root } })
  package.loaded["lumiris.state"] = nil
  local cs = require("lumiris.colorscheme")
  cs.refresh()

  -- Discovery is asynchronous; wait for the scan to land in the cache.
  local done = false
  cs.scan(function()
    done = true
  end)
  vim.wait(5000, function()
    return done
  end)

  eq(vim.tbl_contains(cs.candidates(), "lumiris_demo"), true)
  vim.fn.delete(root, "rf")
end

local palette_dir
local palette_hooks
T["palette filters"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      palette_dir = vim.fn.tempname()
      vim.fn.mkdir(palette_dir .. "/colors", "p")
      for name, bg in pairs({ lumiris_dark = "#1f1f1f", lumiris_light = "#fffbeb", lumiris_transparent = "NONE" }) do
        vim.fn.writefile({
          "hi clear",
          "hi Normal guifg=#808080 guibg=" .. bg,
          "let g:colors_name = '" .. name .. "'",
        }, palette_dir .. "/colors/" .. name .. ".vim")
      end
      vim.fn.writefile({
        "hi Normal guifg=#808080",
        "let g:colors_name = 'lumiris_fg_only'",
      }, palette_dir .. "/colors/lumiris_fg_only.vim")
      palette_hooks = vim.api.nvim_create_augroup("LumirisTestPalette", { clear = true })
      vim.opt.runtimepath:prepend(palette_dir)
      vim.o.background = "dark"
    end,
    post_case = function()
      require("lumiris.autocmd").unregister()
      vim.api.nvim_del_augroup_by_id(palette_hooks)
      vim.cmd.colorscheme("default")
      vim.opt.runtimepath:remove(palette_dir)
      vim.fn.delete(palette_dir, "rf")
    end,
  },
})

for _, event in ipairs({ "FocusLost", "CursorHold" }) do
  T["palette filters"][event .. " rotation preserves plugin colors"] = function()
    vim.cmd.colorscheme("habamax")
    local name = "LumirisAccent"
    local accent = { fg = 0x112233, bg = 0xaabbcc }
    local win = vim.api.nvim_get_current_win()
    local prior = vim.wo[win].winhighlight
    local prior_ns = vim.api.nvim_get_hl_ns({ winid = win })
    local ns = vim.api.nvim_create_namespace("LumirisAcceptedPalette")
    vim.api.nvim_set_hl(ns, "Normal", { bg = 0x223344 })
    vim.api.nvim_set_hl(0, name, accent)
    vim.api.nvim_create_autocmd("ColorScheme", {
      group = palette_hooks,
      callback = function()
        vim.api.nvim_set_hl(0, name, accent)
        vim.wo[win].winhighlight = "Normal:LumirisAccent"
        vim.api.nvim_win_set_hl_ns(win, ns)
      end,
    })
    require("lumiris").setup({
      include = { "habamax", "lumiris_dark" },
      events = { event, "ColorScheme" },
      interval = 0,
      background = "dark",
      dark_only = true,
      state_path = vim.fn.tempname(),
    })

    vim.api.nvim_exec_autocmds(event, { modeline = false })

    local winhighlight = vim.wo[win].winhighlight
    local active_ns = vim.api.nvim_get_hl_ns({ winid = win })
    vim.wo[win].winhighlight = prior
    vim.api.nvim_win_set_hl_ns(win, prior_ns)
    eq(vim.g.colors_name, "lumiris_dark")
    eq(vim.api.nvim_get_hl(0, { name = name, create = false }), accent)
    eq(winhighlight, "Normal:LumirisAccent")
    eq(active_ns, ns)
  end
end

T["palette filters"]["FocusLost rejection restores window overrides and retains eventignore edits"] = function()
  vim.cmd.colorscheme("habamax")
  local win = vim.api.nvim_get_current_win()
  local prior_ns = vim.api.nvim_get_hl_ns({ winid = win })
  local prior_winhl = vim.wo[win].winhighlight
  local prior_ignored = vim.o.eventignore
  vim.cmd.vsplit()
  local other = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(win)

  local ns = vim.api.nvim_create_namespace("LumirisOriginalPalette")
  local rejected_ns = vim.api.nvim_create_namespace("LumirisRejectedPalette")
  vim.api.nvim_set_hl(ns, "Normal", { bg = 0x112233 })
  vim.wo[win].winhighlight = "Normal:Comment"
  vim.api.nvim_win_set_hl_ns(win, ns)
  vim.wo[other].winhighlight = "Normal:Special"
  local other_ns = vim.api.nvim_get_hl_ns({ winid = other })

  local pre_ran = false
  vim.api.nvim_create_autocmd("ColorSchemePre", {
    group = palette_hooks,
    pattern = "shine",
    callback = function()
      pre_ran = true
      vim.o.eventignore = "CursorHold"
      vim.wo[win].winhighlight = "Normal:String"
      vim.api.nvim_win_set_hl_ns(win, rejected_ns)
    end,
  })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = palette_hooks,
    pattern = "shine",
    callback = function()
      vim.api.nvim_set_hl(ns, "Normal", { bg = 0xfffbeb })
    end,
  })
  vim.fn.writefile({
    ("call nvim_set_option_value('winhighlight', 'Normal:String,NormalNC:String', {'win': %d})"):format(other),
    ("call nvim_win_set_hl_ns(%d, %d)"):format(other, rejected_ns),
    "hi Normal guibg=#fffbeb",
    "let g:colors_name = 'shine'",
  }, palette_dir .. "/colors/shine.vim")

  require("lumiris").setup({
    include = { "shine" },
    interval = 0,
    dark_only = true,
    state_path = vim.fn.tempname(),
  })

  vim.api.nvim_exec_autocmds("FocusLost", { modeline = false })

  local winhl, active_ns = vim.wo[win].winhighlight, vim.api.nvim_get_hl_ns({ winid = win })
  local other_winhl, other_active_ns = vim.wo[other].winhighlight, vim.api.nvim_get_hl_ns({ winid = other })
  local other_links = other_ns > 0 and vim.api.nvim_get_hl(other_ns, {}) or {}
  local ignored = vim.o.eventignore
  vim.o.eventignore = prior_ignored
  vim.wo[win].winhighlight = prior_winhl
  vim.api.nvim_win_set_hl_ns(win, prior_ns)
  vim.api.nvim_win_close(other, true)

  eq(pre_ran, true)
  eq(vim.g.colors_name, "habamax")
  eq(vim.api.nvim_get_hl(ns, { name = "Normal" }).bg, 0x112233)
  eq({ winhl, active_ns }, { "Normal:Comment", ns })
  eq({ other_winhl, other_active_ns }, { "Normal:Special", other_ns })
  eq(other_links.Normal and other_links.Normal.link, "Special")
  eq(not other_links.NormalNC or other_links.NormalNC.link == "NormalNC", true)
  eq(ignored, "CursorHold")
end

T["palette filters"]["native recursion guard keeps the accepted scheme during ColorScheme"] = function()
  vim.cmd.colorscheme("default")
  local events = {}
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = palette_hooks,
    nested = true,
    callback = function(event)
      events[#events + 1] = event.match
      if event.match == "habamax" then
        vim.cmd.colorscheme("shine")
      end
    end,
  })
  require("lumiris.config").setup({ dark_only = true, include = { "habamax" } })

  eq(require("lumiris").change(), "habamax")
  eq(vim.g.colors_name, "habamax")
  eq(require("lumiris.state").last, "habamax")
  eq(events, { "habamax" })
end

T["palette filters"]["SourcePost installed by ColorSchemePre can reject the palette"] = function()
  vim.cmd.colorscheme("lumiris_dark")
  local normal = vim.api.nvim_get_hl(0, { name = "Normal" })
  local events = {}
  vim.api.nvim_create_autocmd("ColorSchemePre", {
    group = palette_hooks,
    pattern = "habamax",
    callback = function()
      vim.api.nvim_create_autocmd("SourcePost", {
        group = palette_hooks,
        pattern = "*/colors/habamax.vim",
        callback = function()
          events[#events + 1] = "SourcePost"
          vim.cmd.highlight("Normal guibg=#ffffff")
        end,
      })
    end,
  })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = palette_hooks,
    pattern = "habamax",
    callback = function()
      events[#events + 1] = "ColorScheme"
    end,
  })
  require("lumiris.config").setup({ dark_only = true, include = { "habamax" } })

  eq(require("lumiris").change(), nil)
  eq(vim.g.colors_name, "lumiris_dark")
  eq(require("lumiris.state").last, nil)
  eq(vim.api.nvim_get_hl(0, { name = "Normal" }), normal)
  eq(events, { "SourcePost" })
end

T["palette filters"]["a failing ColorSchemePre rejects an otherwise matching scheme"] = function()
  vim.cmd.colorscheme("lumiris_dark")
  local normal = vim.api.nvim_get_hl(0, { name = "Normal" })
  local events = {}
  vim.api.nvim_create_autocmd({ "ColorSchemePre", "ColorScheme" }, {
    group = palette_hooks,
    pattern = "habamax",
    callback = function(event)
      events[#events + 1] = event.event
      if event.event == "ColorSchemePre" then
        vim.cmd.highlight("Normal guibg=#101010")
        error("habamax dependency failed")
      end
    end,
  })
  require("lumiris.config").setup({ dark_only = true, include = { "habamax" } })

  eq(require("lumiris").change(), nil)
  eq(vim.g.colors_name, "lumiris_dark")
  eq(require("lumiris.state").last, nil)
  eq(vim.api.nvim_get_hl(0, { name = "Normal" }), normal)
  eq(events, { "ColorSchemePre" })
end

T["palette filters"]["a failing ColorScheme hook falls back with native event metadata"] = function()
  local buf = vim.api.nvim_get_current_buf()
  local previous_name = vim.api.nvim_buf_get_name(buf)
  vim.api.nvim_buf_set_name(buf, vim.fn.tempname() .. ".lua")
  local filename
  local events = {}
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = palette_hooks,
    pattern = { "default", "habamax", "lumiris_dark" },
    callback = function(event)
      if event.match == "default" then
        filename = event.file
        return
      end
      events[#events + 1] = { event.match, event.file }
      if event.match == "habamax" then
        error("habamax plugin hook failed")
      end
    end,
  })
  vim.cmd.colorscheme("default")
  require("lumiris.config").setup({ dark_only = true, include = { "habamax", "lumiris_dark" } })

  local random = math.random
  math.random = function()
    return 0
  end
  local ok, result = pcall(require("lumiris").change)
  math.random = random
  vim.api.nvim_buf_set_name(buf, previous_name)

  eq(ok and result, "lumiris_dark")
  eq(vim.g.colors_name, "lumiris_dark")
  eq(events, { { "habamax", filename }, { "lumiris_dark", filename } })
end

T["palette filters"]["a non-nested caller does not consume ColorScheme hooks"] = function()
  vim.cmd.colorscheme("habamax")
  require("lumiris.config").setup({ dark_only = true, include = { "lumiris_dark" } })
  local events = {}
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = palette_hooks,
    pattern = "lumiris_dark",
    once = true,
    callback = function(event)
      events[#events + 1] = event.match
    end,
  })
  local result
  vim.api.nvim_create_autocmd("User", {
    group = palette_hooks,
    pattern = "LumirisNonNested",
    callback = function()
      result = require("lumiris").change()
    end,
  })

  vim.api.nvim_exec_autocmds("User", { pattern = "LumirisNonNested", modeline = false })

  eq(result, "lumiris_dark")
  eq(events, {})
  vim.cmd.colorscheme("lumiris_dark")
  eq(events, { "lumiris_dark" })
end

T["palette filters"]["dark_only rejects a light palette even with background=dark"] = function()
  local config = require("lumiris.config")
  local lumiris = require("lumiris")
  vim.cmd.colorscheme("lumiris_dark")
  config.setup({ dark_only = true, include = { "lumiris_light", "lumiris_transparent" } })

  eq(lumiris.change(), nil)
  eq(vim.g.colors_name, "lumiris_dark")
  eq(vim.api.nvim_get_hl(0, { name = "Normal" }).bg, 0x1f1f1f)
  eq(vim.o.background, "dark")

  config.setup({ dark_only = true, include = { "lumiris_dark", "lumiris_light" } })
  vim.cmd.colorscheme("lumiris_light")
  eq(lumiris.change(), "lumiris_dark")
end

T["palette filters"]["light_only accepts an explicit light background despite background=dark"] = function()
  local config = require("lumiris.config")
  local lumiris = require("lumiris")
  vim.cmd.colorscheme("lumiris_dark")
  config.setup({ light_only = true, include = { "lumiris_transparent" } })
  eq(lumiris.change(), nil)
  eq(vim.g.colors_name, "lumiris_dark")

  config.setup({ light_only = true, include = { "lumiris_dark", "lumiris_light", "lumiris_transparent" } })
  eq(lumiris.change(), "lumiris_light")
  eq(vim.api.nvim_get_hl(0, { name = "Normal" }).bg, 0xfffbeb)
end

T["palette filters"]["a foreground-only scheme cannot inherit the active Normal background"] = function()
  vim.cmd.colorscheme("habamax")
  vim.cmd.highlight("Normal guibg=#112233")
  require("lumiris.config").setup({ dark_only = true, include = { "lumiris_fg_only" } })

  eq(require("lumiris").change(), nil)
  eq(vim.g.colors_name, "habamax")
  eq(vim.api.nvim_get_hl(0, { name = "Normal" }).bg, 0x112233)
end

T["palette filters"]["a background-only scheme preserves the other Normal attributes"] = function()
  vim.fn.writefile({
    "hi Normal guibg=#112233",
    "let g:colors_name = 'lumiris_bg_only'",
  }, palette_dir .. "/colors/lumiris_bg_only.vim")
  vim.cmd.colorscheme("habamax")
  vim.cmd.highlight("Normal guifg=#abcdef guibg=#112233 gui=italic ctermfg=2 ctermbg=4 cterm=underline")
  local normal = vim.api.nvim_get_hl(0, { name = "Normal" })
  require("lumiris.config").setup({ dark_only = true, include = { "lumiris_bg_only" } })

  eq(require("lumiris").change(), "lumiris_bg_only")
  eq(vim.api.nvim_get_hl(0, { name = "Normal" }), normal)
end

for _, case in ipairs({ "named scheme", "unnamed scheme", "reload blocked by ColorSchemePre" }) do
  T["palette filters"]["no match preserves active highlights: " .. case] = function()
    if case == "unnamed scheme" then
      vim.cmd.colorscheme("default")
      vim.g.colors_name = nil
    else
      vim.cmd.colorscheme("habamax")
    end
    vim.cmd.highlight("Normal guibg=#112233")
    vim.cmd.highlight("Comment gui=italic cterm=NONE guifg=#aabbcc")
    vim.api.nvim_set_hl(0, "String", { link = "Comment" })
    local hl = vim.api.nvim_get_hl(0, {})
    local name = vim.g.colors_name

    if case == "reload blocked by ColorSchemePre" then
      vim.api.nvim_create_autocmd("ColorSchemePre", {
        group = palette_hooks,
        pattern = "habamax",
        callback = function()
          error("cannot reload habamax")
        end,
      })
    end
    vim.fn.writefile({ "hi LumirisTrialOnly guibg=#ffffff" }, palette_dir .. "/colors/lumiris_light.vim", "a")
    require("lumiris.config").setup({ dark_only = true, background = "light", include = { "lumiris_light" } })

    eq(require("lumiris").change(), nil)
    eq(vim.g.colors_name, name)
    eq(vim.o.background, "dark")
    for _, group in ipairs({ "Normal", "Comment", "String", "LumirisTrialOnly" }) do
      eq(vim.api.nvim_get_hl(0, { name = group, create = false }), hl[group] or {})
    end
  end
end

T["palette filters"]["rollback preserves references to Normal colors"] = function()
  vim.cmd.colorscheme("habamax")
  vim.cmd.highlight("Normal guifg=#abcdef guibg=#112233")
  vim.cmd.highlight("LumirisAlias guifg=fg guibg=bg guisp=fg gui=undercurl cterm=underline")
  vim.cmd.highlight("LumirisSameRGB guifg=fg")
  vim.fn.writefile({ "hi LumirisSameRGB guifg=#abcdef" }, palette_dir .. "/colors/lumiris_light.vim", "a")
  require("lumiris.config").setup({ dark_only = true, include = { "lumiris_light" } })

  eq(require("lumiris").change(), nil)
  eq(vim.g.colors_name, "habamax")
  eq(vim.api.nvim_get_hl(0, { name = "LumirisAlias" }), {
    fg = 0xabcdef,
    bg = 0x112233,
    sp = 0xabcdef,
    undercurl = true,
    cterm = { underline = true },
  })
  vim.cmd.highlight("Normal guifg=#fedcba guibg=#223344")
  local alias = vim.api.nvim_get_hl(0, { name = "LumirisAlias" })
  eq({ alias.fg, alias.bg, alias.sp }, { 0xfedcba, 0x223344, 0xfedcba })
  eq(vim.api.nvim_get_hl(0, { name = "LumirisSameRGB" }).fg, 0xfedcba)
end

T["palette filters"]["rollback keeps a reference to an unset Normal background"] = function()
  vim.cmd.colorscheme("habamax")
  vim.cmd.highlight("Normal guibg=NONE")
  vim.cmd.highlight("LumirisTransparentAlias guibg=bg")
  require("lumiris.config").setup({ dark_only = true, include = { "shine" } })

  eq(require("lumiris").change(), nil)
  eq(vim.api.nvim_get_hl(0, { name = "LumirisTransparentAlias" }).bg, nil)
  vim.cmd.highlight("Normal guibg=#223344")
  eq(vim.api.nvim_get_hl(0, { name = "LumirisTransparentAlias" }).bg, 0x223344)
end

T["palette filters"]["a rejected trial restores default links independently of active links"] = function()
  vim.cmd.colorscheme("habamax")
  vim.cmd("highlight! default link LumirisDefaultLink Comment")
  vim.cmd("highlight! default link LumirisHiddenLink Comment")
  vim.cmd("highlight! link LumirisHiddenLink Special")
  vim.cmd("highlight! link LumirisOrdinaryLink Comment")
  vim.fn.writefile({
    "hi! default link LumirisDefaultLink String",
    "hi! default link LumirisHiddenLink String",
    "hi! default link LumirisOrdinaryLink String",
    "hi! default link LumirisNewLink String",
  }, palette_dir .. "/colors/lumiris_light.vim", "a")
  require("lumiris.config").setup({ dark_only = true, include = { "lumiris_light" } })

  eq(require("lumiris").change(), nil)
  local function link(group)
    return vim.api.nvim_get_hl(0, { name = group, create = false }).link
  end
  eq(link("LumirisDefaultLink"), "Comment")
  eq(link("LumirisHiddenLink"), "Special")
  eq(link("LumirisOrdinaryLink"), "Comment")
  for _, group in ipairs({ "LumirisDefaultLink", "LumirisHiddenLink", "LumirisOrdinaryLink", "LumirisNewLink" }) do
    vim.cmd.highlight("clear " .. group)
  end
  eq(link("LumirisDefaultLink"), "Comment")
  eq(link("LumirisHiddenLink"), "Comment")
  eq(link("LumirisOrdinaryLink"), nil)
  eq(link("LumirisNewLink"), nil)
end

for _, case in ipairs({ "unlocked", "missing", "locked" }) do
  T["palette filters"]["exhaustion rolls back a trial's terminal lock; baseline: " .. case] = function()
    vim.o.background = "light"
    vim.cmd.colorscheme("default")
    local prior = vim.g.terminal_color_0
    local baseline = case ~= "missing" and "#222222" or nil
    vim.g.terminal_color_0 = baseline
    if case == "locked" then
      vim.cmd("lockvar g:terminal_color_0")
    end
    local trial = { "let g:terminal_color_0 = '#eeeeee'" }
    if case == "locked" then
      table.insert(trial, 1, "unlockvar g:terminal_color_0")
    else
      trial[2] = "lockvar g:terminal_color_0"
    end
    vim.fn.writefile(trial, palette_dir .. "/colors/lumiris_light.vim", "a")
    require("lumiris.config").setup({ dark_only = true, include = { "lumiris_light" } })

    local ok, result = pcall(require("lumiris").change)
    local color, lock = vim.g.terminal_color_0, vim.fn.islocked("g:terminal_color_0")
    if lock == 1 then
      vim.cmd("unlockvar g:terminal_color_0")
    end
    vim.g.terminal_color_0 = prior

    eq(vim.g.colors_name, "default")
    eq(color, baseline)
    eq(lock, ({ unlocked = 0, missing = -1, locked = 1 })[case])
    eq(ok, true)
    eq(result, nil)
  end
end

T["palette filters"]["exhaustion restores the scheme with an unchanged locked terminal color"] = function()
  vim.o.background = "light"
  vim.cmd.colorscheme("default")
  local prior_color = vim.g.terminal_color_0
  vim.g.terminal_color_0 = "#223344"
  vim.cmd("lockvar g:terminal_color_0")
  require("lumiris.config").setup({ dark_only = true, include = { "shine" } })

  local ok, result = pcall(require("lumiris").change)
  local color = vim.g.terminal_color_0
  local locked = vim.fn.islocked("g:terminal_color_0")
  vim.cmd("unlockvar g:terminal_color_0")
  vim.g.terminal_color_0 = prior_color

  eq(vim.g.colors_name, "default")
  eq(color, "#223344")
  eq(locked, 1)
  eq(ok, true)
  eq(result, nil)
end

T["palette filters"]["a rejected trial does not contaminate the next partial scheme"] = function()
  local prior_color, prior_locked, prior_missing =
    vim.g.terminal_color_0, vim.g.terminal_color_1, vim.g.terminal_color_15
  vim.cmd.colorscheme("lumiris_dark")
  vim.g.terminal_color_0 = "#223344"
  vim.g.terminal_color_15 = nil
  vim.cmd.highlight("Comment guifg=#112233")
  vim.cmd("highlight! default link LumirisRetryLink Comment")

  vim.fn.writefile({
    "hi Normal guibg=#fffbeb",
    "hi Comment guifg=#fedcba",
    "hi! default link LumirisRetryLink String",
    "let g:terminal_color_0 = '#fedcba'",
    "lockvar g:terminal_color_0",
    "let g:terminal_color_15 = '#fedcba'",
    "let g:colors_name = 'lumiris_a_reject'",
  }, palette_dir .. "/colors/lumiris_a_reject.vim")
  vim.fn.writefile({
    "hi Normal guibg=#112233",
    "hi clear LumirisRetryLink",
    "let g:colors_name = 'lumiris_z_accept'",
  }, palette_dir .. "/colors/lumiris_z_accept.vim")

  local config = require("lumiris.config")
  local lumiris = require("lumiris")
  config.setup({ dark_only = true, include = { "lumiris_a_reject" } })
  local ok_exhausted, exhausted = pcall(lumiris.change)
  local color_after_exhaustion = vim.g.terminal_color_0
  local missing_after_exhaustion = vim.g.terminal_color_15
  local lock_after_exhaustion = vim.fn.islocked("g:terminal_color_0")
  if lock_after_exhaustion == 1 then
    vim.cmd("unlockvar g:terminal_color_0")
  end

  config.setup({ dark_only = true, include = { "lumiris_a_reject", "lumiris_z_accept" } })
  vim.g.terminal_color_1 = "#334455"
  vim.cmd("lockvar g:terminal_color_1")
  local events = {}
  local win = vim.api.nvim_get_current_win()
  local winhl, ns = vim.wo[win].winhighlight, vim.api.nvim_get_hl_ns({ winid = win })
  local rejected_ns = vim.api.nvim_create_namespace("LumirisRetryPalette")
  local retry_window
  vim.api.nvim_create_autocmd({ "ColorSchemePre", "ColorScheme" }, {
    group = palette_hooks,
    pattern = { "lumiris_a_reject", "lumiris_z_accept" },
    callback = function(event)
      events[#events + 1] = event.event .. ":" .. event.match
      if event.event == "ColorSchemePre" then
        if event.match == "lumiris_a_reject" then
          vim.wo[win].winhighlight = "Normal:String"
          vim.api.nvim_win_set_hl_ns(win, rejected_ns)
        else
          retry_window = { vim.wo[win].winhighlight, vim.api.nvim_get_hl_ns({ winid = win }) }
        end
      end
    end,
  })
  local random = math.random
  math.random = function()
    return 0
  end
  local ok, result = pcall(lumiris.change)
  math.random = random
  local color_after_accept = vim.g.terminal_color_0
  local missing_after_accept = vim.g.terminal_color_15
  local locked_after_accept = vim.g.terminal_color_1
  local lock_after_accept = vim.fn.islocked("g:terminal_color_0")
  if lock_after_accept == 1 then
    vim.cmd("unlockvar g:terminal_color_0")
  end
  vim.cmd("unlockvar g:terminal_color_1")
  vim.g.terminal_color_0, vim.g.terminal_color_1, vim.g.terminal_color_15 = prior_color, prior_locked, prior_missing

  eq(ok_exhausted, true)
  eq(exhausted, nil)
  eq(lock_after_exhaustion, 0)
  eq(color_after_exhaustion, "#223344")
  eq(missing_after_exhaustion, nil)
  eq(ok and result, "lumiris_z_accept")
  eq(retry_window, { winhl, ns })
  eq(events, {
    "ColorSchemePre:lumiris_a_reject",
    "ColorSchemePre:lumiris_z_accept",
    "ColorScheme:lumiris_z_accept",
  })
  eq(vim.api.nvim_get_hl(0, { name = "Comment" }).fg, 0x112233)
  eq(vim.api.nvim_get_hl(0, { name = "LumirisRetryLink" }).link, "Comment")
  eq(color_after_accept, "#223344")
  eq(lock_after_accept, 0)
  eq(locked_after_accept, "#334455")
  eq(missing_after_accept, nil)
end

T["palette filters"]["the two filters cannot be enabled together"] = function()
  MiniTest.expect.error(function()
    require("lumiris").setup({ dark_only = true, light_only = true })
  end, "dark_only and light_only are mutually exclusive")
end

return T
