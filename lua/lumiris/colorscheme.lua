local M = {}

-- Rate-limit successful switches and searches that exhaust the palette filter.
local last_rotation_ms = nil
local guarded_trial

-- Discovered colorschemes from `colors_path`: name -> plugin root (the dir to
-- prepend to the runtimepath as an apply fallback). Filled asynchronously by
-- M.scan() so the UI never blocks; `nil` until the first scan completes.
local discovered = nil ---@type table<string, string>|nil
local scanning = false -- in-flight guard so concurrent calls don't double-walk

local function cfg()
  return require("lumiris.config").options
end

-- Derive name + plugin root from a "/"-separated colorscheme file path using
-- pure string ops only, so it is safe inside libuv (fast) callbacks where
-- vim.fn.* must not be called. e.g. ".../demo.nvim/colors/foo.lua" -> "foo",
-- ".../demo.nvim".
local function entry_of(file)
  local name = file:match("([^/]+)%.[^./]+$")
  local root = file:match("^(.*)/colors/[^/]+$")
  return name, root
end

-- Directory names never worth descending into when hunting for colorschemes.
local PRUNE_DIRS = { [".git"] = true, ["node_modules"] = true }

-- Non-blocking recursive walk of `root` via vim.uv, collecting files that live
-- directly under a `colors/` dir. `on_done` fires (in the libuv/fast context)
-- once every outstanding scandir has drained. Hidden dirs and a few heavy dir
-- names are pruned; everything else is descended so colorschemes nested under
-- subdirectories (collection-style plugins) are still found.
local function walk_async(root, on_done)
  local files = {}
  local active = 0

  -- `in_colors` is true when `dir` itself is a colors/ directory.
  local function scan(dir, in_colors)
    active = active + 1
    vim.uv.fs_scandir(dir, function(err, handle)
      if not err and handle then
        while true do
          local name, typ = vim.uv.fs_scandir_next(handle)
          if not name then
            break
          end
          local full = dir .. "/" .. name
          if typ == "directory" then
            if name:sub(1, 1) ~= "." and not PRUNE_DIRS[name] then
              scan(full, name == "colors")
            end
          elseif in_colors then
            local ext = name:sub(-4)
            if ext == ".lua" or ext == ".vim" then
              files[#files + 1] = full
            end
          end
        end
      end
      active = active - 1
      if active == 0 then
        on_done(files)
      end
    end)
  end

  scan(root, false)
end

---Asynchronously scan `colors_path` and cache the name -> root map. The UI is
---never blocked. `on_done(map)` (optional) fires once the cache is ready, in a
---scheduled (API-safe) context. No-op while a scan is already in flight.
---@param on_done? fun(map: table<string, string>)
function M.scan(on_done)
  if discovered then
    if on_done then
      on_done(discovered)
    end
    return
  end
  if scanning then
    return
  end
  scanning = true

  local dirs = {}
  for _, d in ipairs(cfg().colors_path or {}) do
    local nd = vim.fs.normalize(d)
    if vim.fn.isdirectory(nd) == 1 then
      dirs[#dirs + 1] = nd
    end
  end

  local acc = {}
  local remaining = #dirs

  local function finish()
    vim.schedule(function()
      discovered = acc
      scanning = false
      if on_done then
        on_done(acc)
      end
    end)
  end

  if remaining == 0 then
    return finish()
  end

  for _, dir in ipairs(dirs) do
    walk_async(dir, function(found)
      for _, file in ipairs(found) do
        local name, droot = entry_of(file)
        if name and droot and acc[name] == nil then
          acc[name] = droot
        end
      end
      remaining = remaining - 1
      if remaining == 0 then
        finish()
      end
    end)
  end
end

---Drop the discovery cache (call after `colors_path` changes).
function M.refresh()
  discovered = nil
  scanning = false
end

-- Kick off discovery if it has neither completed nor started. Non-blocking.
local function ensure_scan()
  if discovered == nil and not scanning then
    M.scan()
  end
end

---Installed colorschemes after applying include / exclude / hated filters.
---Union of runtimepath colorschemes and those discovered under `colors_path`.
---@return string[]
function M.candidates()
  local options = cfg()
  local state = require("lumiris.state")

  local seen, all = {}, {}
  local function add(name)
    if not seen[name] then
      seen[name] = true
      all[#all + 1] = name
    end
  end
  for _, name in ipairs(vim.fn.getcompletion("", "color")) do
    add(name)
  end
  ensure_scan() -- warm the cache in the background; use whatever is ready now
  for name in pairs(discovered or {}) do
    add(name)
  end

  local include_set
  if options.include and #options.include > 0 then
    include_set = {}
    for _, n in ipairs(options.include) do
      include_set[n] = true
    end
  end
  local exclude_set = {}
  for _, n in ipairs(options.exclude or {}) do
    exclude_set[n] = true
  end

  local out = {}
  for _, name in ipairs(all) do
    local keep = true
    if include_set and not include_set[name] then
      keep = false
    elseif exclude_set[name] then
      keep = false
    elseif state.is_hated(name) then
      keep = false
    end
    if keep then
      out[#out + 1] = name
    end
  end
  return out
end

local function pick_index(cands)
  local state = require("lumiris.state")
  local weights, total = {}, 0
  for i, name in ipairs(cands) do
    local w = state.weight(name) + 1
    if w < 1 then
      w = 1
    end
    weights[i] = w
    total = total + w
  end

  local roll = math.random() * total
  local acc = 0
  for i, weight in ipairs(weights) do
    acc = acc + weight
    if roll <= acc then
      return i
    end
  end
  return #cands
end

---Weighted-random pick avoiding `current` when alternatives exist.
---@param current? string
---@return string|nil
function M.pick(current)
  local cands = M.candidates()
  if current and #cands > 1 then
    local i = vim.fn.index(cands, current) + 1
    if i > 0 then
      table.remove(cands, i)
    end
  end
  if #cands > 0 then
    return cands[pick_index(cands)]
  end
end

local function load_scheme(name, load)
  local ok, err = pcall(load, name)
  if not ok then
    -- The plugin manager (rvpm / lazy.nvim) normally lazy-loads the owning
    -- plugin on `:colorscheme` via a ColorSchemePre hook, so the first attempt
    -- usually succeeds. Fallback for unmanaged setups: put the discovered
    -- plugin root on the runtimepath and retry once.
    local root = (discovered or {})[name]
    if root and not vim.o.runtimepath:find(root, 1, true) then
      vim.opt.runtimepath:prepend(root)
      ok, err = pcall(load, name)
    end
  end
  if not ok then
    require("lumiris.log").warn(("failed to apply '%s': %s"):format(name, tostring(err)))
    return false
  end
  return true
end

local function record_switch(name)
  require("lumiris.state").last = name
  last_rotation_ms = vim.uv.now()
  require("lumiris.log").info("colorscheme -> " .. name)
end

---Apply a colorscheme. Returns false (and logs) if the scheme errors out.
---@param name string
---@return boolean
function M.apply(name)
  local background = cfg().background
  if background == "dark" or background == "light" then
    vim.o.background = background
  end
  if not load_scheme(name, vim.cmd.colorscheme) then
    return false
  end
  record_switch(name)
  return true
end

local function palette_matches(dark)
  local bg = vim.api.nvim_get_hl(0, { name = "Normal", link = false, create = false }).bg
  if not bg then
    return false
  end
  local r, g, b = bit.rshift(bg, 16), bit.band(bit.rshift(bg, 8), 255), bit.band(bg, 255)
  return (299 * r + 587 * g + 114 * b < 128000) == dark
end

local function trial_load(name)
  -- Unlike nvim_exec_autocmds, :doautocmd propagates callback errors to the loader.
  vim.cmd.doautocmd({
    args = { "<nomodeline>", "ColorSchemePre", name },
    magic = { file = false, bar = false },
  })
  if not vim.tbl_contains(vim.fn.getcompletion(name, "color"), name) then
    error("colorscheme not found: " .. name)
  end
  local stem = "colors/" .. vim.fn.fnameescape(name)
  -- Like :colorscheme, search runtimepath and start/opt packages, preferring
  -- .vim to .lua when both are in the same runtime directory.
  vim.cmd.runtime({ args = { "ALL", stem .. ".vim", stem .. ".lua" }, magic = { file = false, bar = false } })
end

-- Called only by the private colorscheme entry point, under Neovim's
-- load_colors recursion guard.
function M._run_guarded_trial()
  if guarded_trial then
    guarded_trial()
  end
end

local function try_palette(name, dark)
  local ignored = vim.o.eventignore
  local ok, result
  guarded_trial = function()
    vim.o.eventignore = ignored
    ok, result = pcall(function()
      if not load_scheme(name, trial_load) or not palette_matches(dark) then
        return false
      end

      record_switch(name)
      local notified, err = pcall(vim.api.nvim_exec_autocmds, "ColorScheme", { pattern = name, modeline = false })
      if not notified then
        require("lumiris.log").warn(("ColorScheme hook failed for '%s': %s"):format(name, tostring(err)))
      end
      return true
    end)
    -- Silence only the private entry point's native events, not the real
    -- palette's load. Keep eventignore edits made by the palette or hooks.
    ignored = vim.o.eventignore
    vim.o.eventignore = "all"
  end

  local loaded, err = pcall(vim.cmd.colorscheme, { args = { "lumiris/trial" }, mods = { noautocmd = true } })
  guarded_trial = nil
  if vim.o.eventignore ~= ignored then
    vim.o.eventignore = ignored
  end
  if not loaded or ok == false then
    require("lumiris.log").warn(("palette trial failed for '%s': %s"):format(name, tostring(err or result)))
  end
  return ok and result
end

local function set_trial_background(background)
  if vim.o.background ~= background then
    -- Changing the option normally reloads the active scheme. A load follows
    -- immediately, so don't reload the previous trial (or let it reset &bg).
    vim.g.colors_name = nil
    vim.o.background = background
  end
end

local function set_highlight(name, attrs, aliases, default_link)
  -- Without an explicit cterm table, nvim_set_hl copies the GUI styles.
  local opts = vim.tbl_extend("keep", { cterm = attrs.cterm or vim.empty_dict(), force = true }, attrs)
  if opts.link and opts.link ~= default_link then
    opts.default = nil
  end
  vim.api.nvim_set_hl(0, name, opts)
  if aliases then
    -- Unlike nvim_set_hl, :highlight accepts aliases to unset Normal colors.
    vim.cmd.highlight({ args = aliases })
    if attrs.link then
      vim.cmd.highlight({ args = { "link", name, attrs.link }, bang = true })
    end
  end
end

local function clear_highlight(name)
  vim.cmd.highlight({ args = { "clear", name } })
end

local function snapshot_highlights()
  local groups = vim.api.nvim_get_hl(0, {})
  local aliases, defaults = {}, {}
  local live = {}
  for _, name in ipairs(vim.fn.getcompletion("", "highlight")) do
    live[name] = true
  end

  local channels = { "fg", "bg", "sp" }
  local empty = vim.empty_dict()
  local id = 1
  while true do
    local name = vim.fn.synIDattr(id, "name")
    if name == "" then
      break
    end
    -- nvim_get_hl omits some cleared groups and resolves RGB aliases.
    local attrs = groups[name] or empty
    groups[name] = attrs
    local can_clear = name:match("^[%w_@.%-]+$")
    if not can_clear then
      live[name] = true
    elseif live[name] then
      for _, channel in ipairs(channels) do
        local color = vim.fn.synIDattr(id, channel, "gui")
        if color == "fg" or color == "bg" then
          local args = aliases[name] or { name }
          args[#args + 1] = "gui" .. channel .. "=" .. color
          aliases[name] = args
        end
      end
      -- Clearing exposes the default link; restore the active definition below.
      clear_highlight(name)
    end
    if can_clear then
      local cleared = vim.api.nvim_get_hl(0, { id = id })
      if next(cleared) == nil and vim.fn.synIDtrans(id) ~= id then
        -- Untouched built-in links can be omitted even when active after a
        -- clear. A non-forced default does not replace the stored default.
        vim.cmd.highlight({ args = { "default", "link", name, "NONE" } })
        clear_highlight(name)
        cleared = vim.api.nvim_get_hl(0, { id = id })
      end
      defaults[name] = cleared.link
      if live[name] then
        set_highlight(name, attrs, aliases[name], cleared.link)
      end
    end
    id = id + 1
  end
  return { groups = groups, aliases = aliases, defaults = defaults, live = live }
end

local function restore_highlights(saved)
  local active = snapshot_highlights()
  local function restore(name)
    local default = saved.defaults[name]
    local default_changed = default ~= active.defaults[name]
    if default_changed then
      if default then
        vim.api.nvim_set_hl(0, name, { default = true, link = default, force = true })
      else
        vim.cmd.highlight({ args = { "default", "link", name, "NONE" }, bang = true })
      end
    end

    if saved.live[name] then
      local attrs, aliases = saved.groups[name], saved.aliases[name]
      if
        default_changed
        or not active.live[name]
        or not vim.deep_equal(attrs, active.groups[name])
        or not vim.deep_equal(aliases, active.aliases[name])
      then
        set_highlight(name, attrs, aliases, default)
      end
    elseif default_changed or active.live[name] then
      if name:match("^[%w_@.%-]+$") then
        clear_highlight(name)
      else
        vim.api.nvim_set_hl(0, name, vim.empty_dict())
      end
    end
  end

  -- Set Normal before restoring groups that refer to its colors.
  restore("Normal")
  for name in pairs(saved.groups) do
    if name ~= "Normal" then
      restore(name)
    end
  end
  for name in pairs(active.groups) do
    if not saved.groups[name] and name ~= "Normal" then
      restore(name)
    end
  end
end

local function snapshot_terminal_colors()
  local colors = {}
  for i = 0, 15 do
    local name = "terminal_color_" .. i
    colors[name] = { value = vim.g[name], locked = vim.fn.islocked("g:" .. name) == 1 }
  end
  return colors
end

local function restore_terminal_colors(saved)
  for name, color in pairs(saved) do
    local var = "g:" .. name
    local locked = vim.fn.islocked(var) == 1
    local changed = not vim.deep_equal(vim.g[name], color.value)
    if locked and (changed or not color.locked) then
      vim.cmd.unlockvar({ args = { "0", var } })
      locked = false
    end
    if changed then
      vim.g[name] = color.value
    end
    if color.locked and not locked then
      vim.cmd.lockvar({ args = { "0", var } })
    end
  end
end

local function winhighlight_links(winhl, ns)
  local links = {}
  local defs = vim.api.nvim_get_hl(ns, {})
  for from, to in winhl:gmatch("([^,:]+):([^,]+)") do
    links[from] = to
    if not defs[from] or defs[from].link ~= to then
      return nil
    end
    defs[from] = nil
  end
  for from, attrs in pairs(defs) do
    if attrs.link ~= from then
      return nil
    end
  end
  return next(links) and links or nil
end

local function snapshot_windows()
  local windows = {}
  local named = {}
  for _, ns in pairs(vim.api.nvim_get_namespaces()) do
    named[ns] = true
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local winhl = vim.wo[win].winhighlight
    local ns = vim.api.nvim_get_hl_ns({ winid = win })
    local links = ns > 0 and winhl ~= "" and not named[ns] and winhighlight_links(winhl, ns) or nil
    windows[win] = { winhl = winhl, ns = ns, links = links }
  end
  return windows
end

local function restore_windows(windows)
  for win, saved in pairs(windows) do
    if vim.api.nvim_win_is_valid(win) then
      if vim.wo[win].winhighlight ~= saved.winhl then
        vim.wo[win].winhighlight = saved.winhl
      end
      -- Setting winhighlight can change the active namespace.
      if vim.api.nvim_get_hl_ns({ winid = win }) ~= saved.ns then
        if saved.links then
          -- An explicit namespace disables winhighlight. Recover any links
          -- the trial rewrote in the previously generated namespace.
          local defs = vim.api.nvim_get_hl(saved.ns, {})
          for from, to in pairs(saved.links) do
            if not defs[from] or defs[from].link ~= to then
              vim.api.nvim_set_hl(saved.ns, from, { global_link = to })
            end
          end
          for from in pairs(defs) do
            if not saved.links[from] then
              vim.api.nvim_set_hl(saved.ns, from, { global_link = from })
            end
          end
        end
        vim.api.nvim_win_set_hl_ns(win, saved.ns)
      end
    end
  end
end

local function rotate_matching(current, options)
  local cands = M.candidates()
  for i, name in ipairs(cands) do
    if name == current then
      table.remove(cands, i)
      break
    end
  end
  if #cands == 0 then
    return nil
  end

  local original_bg = vim.o.background
  local highlights = snapshot_highlights()
  local terminal_colors = snapshot_terminal_colors()
  local windows = snapshot_windows()
  local trial_bg = options.background or original_bg
  set_trial_background(trial_bg)
  local trial_highlights = trial_bg == original_bg and highlights or snapshot_highlights()
  local trial_name = vim.g.colors_name
  while #cands > 0 do
    local i = pick_index(cands)
    local name = cands[i]
    cands[i] = cands[#cands]
    cands[#cands] = nil
    -- Drop only the inherited RGB background; partial schemes keep other attributes.
    vim.cmd.highlight("Normal guibg=NONE")
    if try_palette(name, options.dark_only) then
      return name
    end

    local retry = #cands > 0
    set_trial_background(retry and trial_bg or original_bg)
    restore_highlights(retry and trial_highlights or highlights)
    restore_terminal_colors(terminal_colors)
    restore_windows(windows)
    if retry then
      vim.g.colors_name = trial_name
    else
      vim.g.colors_name = current
    end
  end

  M.prime()
  require("lumiris.log").debug("lumiris: no colorscheme matched the palette filter")
end

---Prime the interval clock without switching (called on register/setup) so the
---first event after startup does not immediately flip the colorscheme.
function M.prime()
  last_rotation_ms = vim.uv.now()
end

---Switch to a new colorscheme. The timer and autocmd call this without args; it
---is rate-limited by `interval` and skipped while disabled. `force = true`
---(from `:LumirisChange`) bypasses both gates.
---@param opts? { force?: boolean }
---@return string|nil applied
function M.rotate(opts)
  if guarded_trial then
    return nil
  end
  opts = opts or {}
  local state = require("lumiris.state")
  if not opts.force and not state.enabled then
    return nil
  end

  local options = cfg()
  if not opts.force and options.interval and options.interval > 0 then
    if last_rotation_ms == nil then
      M.prime() -- first tick primes; no switch yet
      return nil
    end
    if (vim.uv.now() - last_rotation_ms) < (options.interval * 1000) then
      return nil
    end
  end

  local current = vim.g.colors_name
  if options.dark_only or options.light_only then
    return rotate_matching(current, options)
  end
  for _ = 1, 5 do
    local name = M.pick(current)
    if not name then
      require("lumiris.log").debug("lumiris: no candidate colorschemes")
      return nil
    end
    if M.apply(name) then
      return name
    end
    current = name -- failed to apply; try a different one
  end
  return nil
end

return M
