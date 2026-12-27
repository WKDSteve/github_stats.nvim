-- TESTS/minimal_init.lua -- puts this plugin and its dependencies on the runtimepath.
--
--   nvim -n -i NONE --headless -u TESTS/minimal_init.lua ...
--
-- It runs nothing itself. A dependency that cannot be found is FATAL (NEW-40): the message names
-- all the places that were searched and the process exits with code 1, so that a run which could
-- not load its dependency never looks green. Each dependency <name> is looked up in, in this order:
--   1. $<NAME>_DIR                  (lib.nvim -> $LIB_NVIM_DIR)
--   2. <repo>/.deps/<name>          (what CI checks out)
--   3. <repo>/../<name>             (a sibling checkout)
--   4. stdpath('data')/lazy/<name>  (what a plugin manager installed)
--   5. $REPOS_DIR/<name>            (the root of all checkouts, when the machine sets it)
--   6. <main checkout>/../<name>    (in a git worktree, the siblings of the checkout it was made from:
--                                    a worktree under .claude/worktrees has none beside it)
-- An override (1) that is set but wrong decides alone; it is never skipped.

local this = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(this, { expand_env = false })))

local DEPS = { "testing.nvim", "lib.nvim", "ui.nvim" }

---@type table<string, string>
local MARKERS = { ["lib.nvim"] = "lua/lib/nvim", ["testing.nvim"] = "lua/testing" }

---@param name string
---@return string
local function env_name(name)
  return (name:upper():gsub("[^%w]", "_")) .. "_DIR"
end

---@param dir string|nil
---@param marker string
---@return boolean
local function valid(dir, marker)
  return dir ~= nil and dir ~= "" and vim.fn.isdirectory(dir .. "/" .. marker) == 1
end

---The checkout this one is a worktree of (nil when it is not one): the parent of git's common dir. Asked once, and
---only when a dependency is not found in the places before it.
local main_checkout_cache
---@return string|nil
local function main_checkout()
  if main_checkout_cache == nil then
    main_checkout_cache = false
    local ok, res = pcall(function()
      return vim
        .system({ "git", "-C", root, "rev-parse", "--path-format=absolute", "--git-common-dir" }, { text = true })
        :wait(10000)
    end)
    local common = ok and res and res.code == 0 and vim.trim(res.stdout or "") or ""
    common = vim.fs.normalize(common, { expand_env = false })
    if common ~= "" and vim.fs.basename(common) == ".git" then
      local main = vim.fs.dirname(common)
      if main ~= root then
        main_checkout_cache = main
      end
    end
  end
  return main_checkout_cache or nil
end

local found, failures = {}, {}
for _, name in ipairs(DEPS) do
  local marker = MARKERS[name] or "lua"
  local override = vim.env[env_name(name)]
  local places = {
    { "$" .. env_name(name), override },
    { (".deps/%s"):format(name), root .. "/.deps/" .. name },
    { ("../%s"):format(name), vim.fs.dirname(root) .. "/" .. name },
    {
      ("stdpath('data')/lazy/%s"):format(name),
      vim.fs.normalize(vim.fn.stdpath("data"), { expand_env = false }) .. "/lazy/" .. name,
    },
  }
  local repos_dir = vim.env.REPOS_DIR
  local hit
  if override ~= nil and override ~= "" then
    if valid(override, marker) then
      hit = override
    end
  else
    for i = 2, #places do
      if valid(places[i][2], marker) then
        hit = places[i][2]
        break
      end
    end
  end
  -- 5. and 6. only when 2. to 4. found nothing: a worktree under .claude/worktrees has no siblings
  local repos_place = repos_dir ~= nil and repos_dir ~= "" and vim.fs.normalize(repos_dir) .. "/" .. name or nil
  if not hit and not (override ~= nil and override ~= "") then
    local main = main_checkout()
    places[#places + 1] = { ("$REPOS_DIR/%s"):format(name), repos_place }
    places[#places + 1] = {
      "beside the main checkout of this worktree",
      main and (vim.fs.dirname(main) .. "/" .. name) or "not a worktree",
    }
    if valid(repos_place, marker) then
      hit = repos_place
    elseif main and valid(vim.fs.dirname(main) .. "/" .. name, marker) then
      hit = vim.fs.dirname(main) .. "/" .. name
    end
  end
  if hit then
    found[name] = hit
  else
    local lines = { ("error: dependency '%s' not found. Searched, in this order:"):format(name) }
    for i, p in ipairs(places) do
      lines[#lines + 1] = ("  %d. %s (%s)"):format(i, p[1], p[2] or "unset")
    end
    lines[#lines + 1] = ("Set $%s, or clone it to .deps/%s, or place it beside this repo."):format(env_name(name), name)
    failures[#failures + 1] = table.concat(lines, "\n")
  end
end

if #failures > 0 then
  io.stderr:write(table.concat(failures, "\n"), "\n")
  os.exit(1)
end

---A directory called `$NAME`: behind a backslash `runtimepath` takes it as written (not on Windows).
---@param dir string
---@return string
local function entry(dir)
  return vim.fn.has("win32") == 1 and dir or (dir:gsub("%$", "\\$"))
end

vim.opt.rtp:prepend(entry(root))
for _, name in ipairs(DEPS) do
  vim.opt.rtp:append(entry(found[name]))
end

-- Carried over from scripts/minimal_init.lua (removed by the migration): what the suite needs
-- besides the runtimepath. Review each block; the diff of the removed file shows all of it.

-- Swap and shada stay off for the whole suite, including the old runner's child
-- processes that reuse this file: stale swap files fail suites with E326.
vim.o.swapfile = false
vim.o.shadafile = "NONE"

return { root = root, deps = found }
