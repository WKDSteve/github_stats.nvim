---@diagnostic disable: undefined-global

describe("dashboard integration", function()
  local dashboard
  local config

  before_each(function()
    dashboard = require("github_stats.dashboard")
    config = require("github_stats.config")
  end)

  after_each(function()
    -- Cleanup any open dashboards
    if dashboard then
      pcall(function()
        dashboard.close()
      end)
    end
  end)

  describe("full workflow", function()
    it("opens, navigates, and closes successfully", function()
      -- Mock configuration
      local config_stub = {
        repos = { "user/repo1", "user/repo2", "user/repo3" },
        dashboard = {
          enabled = true,
          auto_open = false,
          refresh_interval_seconds = 0, -- Disable auto-refresh for test
          sort_by = "clones",
          time_range = "30d",
          theme = "default",
          keybindings = {
            navigate_down = "j",
            navigate_up = "k",
            quit = "q",
          },
        },
      }

      local original_get = config.get
      local original_get_repos = config.get_repos
      local original_storage_root = config.get_storage_root

      config.get = function()
        return config_stub
      end
      config.get_repos = function()
        return config_stub.repos
      end
      -- Without a setup() there is no storage folder yet: joining a path onto nil is an error on Neovim 0.11, and
      -- 0.12 looks in the root of the file system.
      local storage_root = vim.fn.tempname()
      config.get_storage_root = function()
        return storage_root
      end

      local dashboard_state = require("github_stats.dashboard.state")
      -- "m": through the dashboard's own mappings, "x": now, not after the case.
      local function press(key)
        vim.api.nvim_feedkeys(key, "mx", false)
      end
      local function selected()
        local state = dashboard_state.get_state()
        return state and state.selected_index
      end

      local seen = {}
      local ok, err = pcall(function()
        dashboard.open(false)
        local state = assert(dashboard_state.get_state())
        seen.buf, seen.win = state.buffer, state.window
        seen.shown = vim.api.nvim_win_is_valid(seen.win) and vim.api.nvim_win_get_buf(seen.win) == seen.buf
        seen.first = selected()
        press("j")
        seen.down = selected()
        press("k")
        seen.up = selected()
        press("q")
      end)
      config.get = original_get
      config.get_repos = original_get_repos
      config.get_storage_root = original_storage_root

      ---@diagnostic disable: undefined-field
      assert.is_true(ok, tostring(err))
      assert.is_true(seen.shown)
      assert.same({ 1, 2, 1 }, { seen.first, seen.down, seen.up })
      assert.is_false(vim.api.nvim_win_is_valid(seen.win))
      assert.is_false(vim.api.nvim_buf_is_valid(seen.buf))
      assert.is_nil(dashboard_state.get_state())
      ---@diagnostic enable: undefined-field
    end)
  end)

  describe("refresh workflow", function()
    it("refreshes selected repository", function()
      -- This would be a longer integration test
      -- Mocking fetcher and verifying data updates
      ---@diagnostic disable-next-line: undefined-field
      assert.is_not_nil(dashboard)
    end)
  end)
end)
