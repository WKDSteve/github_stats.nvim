---@diagnostic disable: undefined-global

-- The dashboard's right-click menu acts on the repository under the pointer, not on the one selected before.
--
-- A headless run has no pointer, so an embedded Neovim with an attached screen gets real clicks (`nvim_input_mouse`).
-- The fetcher and the detail view are stand-ins there (no network), and so is `contextmenu.open`: it keeps the items.

describe("dashboard right click", function()
  local chan, tmp

  local function lua(code, ...)
    return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
  end

  ---The selected repository.
  ---@return string
  local function selected()
    return lua([[
      local state = require("github_stats.dashboard.state").get_state()
      return state.repos[state.current_index]
    ]])
  end

  ---Right-click a screen cell (1-based); the names of the menu, or nil when none opened.
  ---@param row integer
  ---@param col integer
  ---@return table<string, boolean>|nil
  local function click(row, col)
    lua("_G.ITEMS, _G.SEEN = nil, false")
    vim.rpcrequest(chan, "nvim_command", "redraw")
    vim.rpcrequest(chan, "nvim_input_mouse", "right", "press", "", 0, row - 1, col - 1)
    vim.rpcrequest(chan, "nvim_input_mouse", "right", "release", "", 0, row - 1, col - 1)
    vim.wait(3000, function()
      return lua("return _G.SEEN")
    end, 5)
    assert.is_true(lua("return _G.SEEN"), "the click was read")
    local names = lua([[
      if not _G.ITEMS then return "none" end
      local names = {}
      for _, item in ipairs(_G.ITEMS) do names[item.name] = true end
      return names
    ]])
    return names ~= "none" and names or nil
  end

  ---Where the title of repository `index` is on the screen, and the first row below the text.
  ---@param index integer
  ---@return { row: integer, col: integer, below: integer }
  local function place(index)
    return lua(
      [[
        local win = vim.api.nvim_get_current_win()
        local first = vim.fn.screenpos(win, 1, 1)
        return {
          row = first.row - 1 + require("github_stats.dashboard.state").get_repo_line(...),
          col = first.col + 4,
          below = first.row + vim.api.nvim_buf_line_count(0),
        }
      ]],
      index
    )
  end

  before_each(function()
    tmp = vim.fn.tempname()
    vim.fn.mkdir(tmp, "p")
    local env = {}
    for _, name in ipairs({ "STATE", "DATA", "CACHE", "CONFIG" }) do
      env["XDG_" .. name .. "_HOME"] = tmp .. "/" .. name:lower()
    end
    chan = vim.fn.jobstart({ vim.v.progpath, "--embed", "--clean", "-n", "-i", "NONE" }, { rpc = true, env = env })
    assert.is_true(chan > 0, "could not start an embedded Neovim")
    vim.rpcrequest(chan, "nvim_ui_attach", 120, 50, {})
    lua("vim.o.runtimepath = ...", vim.o.runtimepath)
    lua(
      [[
        vim.o.mouse, vim.o.mousemodel, vim.o.mousetime = "a", "extend", 0
        vim.notify = function() end
        _G.CALLS = {}
        package.loaded["github_stats.dashboard.detail"] = {
          show_detail = function(repo) _G.CALLS[#_G.CALLS + 1] = "detail " .. repo end,
        }
        package.loaded["github_stats.fetcher"] = {
          fetch_repo = function(repo, cb) _G.CALLS[#_G.CALLS + 1] = "fetch " .. repo cb({}, {}) end,
          fetch_all = function() _G.CALLS[#_G.CALLS + 1] = "fetch all" end,
        }
        require("github_stats.config").init({
          config_dir = ... .. "/github-stats",
          repos = { "user/a", "user/b", "user/c" },
          dashboard = { refresh_interval_seconds = 0 },
        })
        require("github_stats.dashboard").open(false)
        require("lib.nvim.contextmenu").open = function(items) _G.ITEMS = items end
        vim.on_key(function(key)
          if vim.fn.keytrans(key):find("RightRelease") then
            vim.schedule(function() _G.SEEN = true end)
          end
        end)
      ]],
      tmp
    )
  end)

  after_each(function()
    vim.fn.jobstop(chan)
    vim.fn.jobwait({ chan }, 3000)
    vim.fn.delete(tmp, "rf")
  end)

  it("selects the repository under the pointer, and the entries act on it", function()
    local first = selected()
    local second = lua([[return require("github_stats.dashboard.state").get_state().repos[2] ]])
    assert.are_not.equal(first, second)

    local at = place(2)
    local names = assert(click(at.row + 1, at.col), "a menu") -- a later line of its entry
    assert.is_true(names["Force-refresh selected repository"])
    assert.equals(second, selected())
    lua([[
      for _, item in ipairs(_G.ITEMS) do
        if item.name == "Force-refresh selected repository" or item.name == "Show details" then item.cmd() end
      end
    ]])
    assert.same({ "detail " .. second, "fetch " .. second }, lua("return _G.CALLS"))
  end)

  it("offers only what is about the whole dashboard on the header and below the last repository", function()
    local first = selected()
    local at = place(1)
    for where, row in pairs({ header = at.row - 3, below = at.below + 1 }) do
      local names = assert(click(row, at.col), where .. ": a menu")
      assert.is_true(names["Refresh dashboard"], where)
      assert.is_nil(names["Show details"], where)
      assert.is_nil(names["Force-refresh selected repository"], where)
      assert.is_nil(names["Export selected…"], where)
      assert.equals(first, selected(), where)
    end
  end)
end)
