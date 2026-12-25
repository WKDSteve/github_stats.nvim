---@module 'github_stats.integrations.menu'
---@brief Context-menu entries (soft, opt-in integration).
---@description
--- github_stats.nvim "owns" the dashboard buffer/window it creates, so this
--- ships both the item builder (this file) and the mouse trigger (wired in
--- dashboard/init.lua via `ui.contextmenu.bind_buffer`). Entries mirror
--- the dashboard's own keymaps (dashboard/actions.lua,
--- bindings/keymaps.lua) one-to-one, so right-click never offers anything the
--- keyboard doesn't already provide -- it's just another way to reach the
--- same actions.
---
--- Self-gating via `dashboard.menu.enable` (config/DEFAULTS.lua, default
--- true): a disabled config yields an empty item list, so a host (or
--- dashboard/init.lua itself) can call `M.items()`/bind the trigger
--- unconditionally.
--- >
---   local items = require("github_stats.integrations.menu").items()
---   require("ui.contextmenu").open(items)
--- <

local contextmenu = require("ui.contextmenu")
local nerd = require("lib.nvim.ui.nerd_font")

---@internal
--- One glyph per entry, drawn in the renderer's icon column (`opts.icon`), never in the
--- label: a label that starts with spaces or a glyph indents its row past every other one.
--- ASCII fallback without a declared Nerd Font.
---@type table<string, string>
local ICON = {
  details = nerd.glyph("F02FC", "i"), -- information-outline
  sort = nerd.glyph("F04BA", "s"), -- sort
  range = nerd.glyph("F00ED", "t"), -- calendar
  refresh = nerd.glyph("F0450", "r"), -- refresh
  export = nerd.glyph("F0193", "E"), -- content-save
  stats = nerd.glyph("F0128", "G"), -- chart-bar
}

local M = {}

---@internal
---Whether the dashboard context-menu integration is enabled (default true).
---@return boolean
local function menu_enabled()
  local config = require("github_stats.config")
  local cfg = config.get()
  local menu_cfg = cfg and cfg.dashboard and cfg.dashboard.menu
  return not menu_cfg or menu_cfg.enable ~= false
end

---@internal
---The repository the dashboard has selected, or nil when there is none.
---
---Returns the repo rather than a boolean on purpose: a boolean helper is
---not a type guard, so every caller would still be indexing an optional
---state afterwards.
---@param state GHStats.DashboardState?
---@return string|nil
local function selected_repo(state)
  if state == nil or state.current_index < 1 or state.current_index > #state.repos then
    return nil
  end
  return state.repos[state.current_index]
end

---@internal
---Wrap a force-fetch action (`fn(on_done)`, from dashboard/actions.lua) into a
---no-argument entry callback: notifies `msg`, runs the fetch, then debounced
---re-renders once it completes.
---@param fn fun(on_done: fun())
---@param msg string
---@return fun()
local function force_refresh(fn, msg)
  return function()
    require("github_stats.config").notify(msg, "info")
    fn(function()
      require("github_stats.dashboard").schedule_render(true)
    end)
  end
end

---@internal
---Prompt for a filepath and export the currently selected repository
---(clones+views combined; format resolved from the path's extension, same as
---`:GithubStats export`). Reuses the usrcmd's own execute() so format
---resolution/notifications/pdf-vs-md-vs-csv dispatch stay in one place.
---@param repo string
---@return nil
local function export_selected(repo)
  local ok, filepath = pcall(vim.fn.input, {
    prompt = string.format("Export %s (clones+views) to (.csv/.md/.pdf): ", repo),
    completion = "file",
  })
  vim.cmd("redraw") -- clear the command-line prompt

  if not ok or filepath == "" then
    return
  end

  require("github_stats.bindings.usrcmds.export").execute({
    args = string.format("%s both %s", repo, filepath),
  })
end

---@internal
---@param selected boolean Offer what acts on the selected repository
---@return Ui.ContextMenu.Item[]
local function build(selected)
  local dashboard_state = require("github_stats.dashboard.state")
  local out = {}

  contextmenu.group(
    out,
    contextmenu.entry(selected, "Show details", function()
      local repo = selected_repo(dashboard_state.get_state())
      if repo then
        require("github_stats.dashboard.detail").show_detail(repo)
      end
    end, "<CR>", { icon = ICON.details })
  )

  local actions = require("github_stats.dashboard.actions")
  local dashboard = require("github_stats.dashboard")

  contextmenu.group(
    out,
    contextmenu.entry(true, "Cycle sort", function()
      actions.cycle_sort()
      dashboard.schedule_render(false)
    end, "s", { icon = ICON.sort }),
    contextmenu.entry(true, "Cycle time range", function()
      actions.cycle_time_range()
      dashboard.schedule_render(false)
    end, "t", { icon = ICON.range }),
    contextmenu.entry(true, "Custom time range…", function()
      actions.prompt_custom_time_range()
      dashboard.schedule_render(false)
    end, "T", { icon = ICON.range }),
    contextmenu.entry(true, "Maximum time range", function()
      actions.set_max_time_range()
      dashboard.schedule_render(false)
    end, "m", { icon = ICON.range })
  )

  contextmenu.group(
    out,
    contextmenu.entry(true, "Refresh dashboard", function()
      -- As the `r` key: without dropping the read memo the same numbers are drawn again.
      require("github_stats.storage").invalidate()
      dashboard.schedule_render(true)
    end, "r", { icon = ICON.refresh }),
    contextmenu.entry(
      true,
      "Force-refresh all repositories",
      force_refresh(actions.refresh_all, "[github-stats] Refreshing all repositories..."),
      "R",
      { icon = ICON.refresh }
    ),
    contextmenu.entry(
      selected,
      "Force-refresh selected repository",
      force_refresh(actions.force_refresh_selected, "[github-stats] Force-refreshing selected repository..."),
      "f",
      { icon = ICON.refresh }
    )
  )

  contextmenu.group(
    out,
    contextmenu.entry(selected, "Export selected…", function()
      local repo = selected_repo(dashboard_state.get_state())
      if repo then
        export_selected(repo)
      end
    end, nil, { icon = ICON.export })
  )

  return out
end

---Build the dashboard context-menu entries for the current selection.
---Returns an empty list when the integration (`dashboard.menu.enable`) is off,
---so a host can call this unconditionally.
---@return Ui.ContextMenu.Item[]
function M.items()
  if not menu_enabled() then
    return {}
  end
  return build(selected_repo(require("github_stats.dashboard.state").get_state()) ~= nil)
end

---@internal
---The buffer line under the mouse pointer.
---@return integer|nil line nil: the pointer is not on the text area of the current window; 0: below the last line
local function clicked_line()
  local pos = vim.fn.getmousepos()
  local win = vim.api.nvim_get_current_win()
  if pos.winid ~= win or pos.line < 1 then
    return nil
  end
  -- Below the last line `pos.line` is still the last one; only the screen row tells. The rows are counted from the top
  -- of the text, which the cursor's row gives: it is on screen however the window is scrolled.
  local view = vim.fn.winsaveview()
  local cursor_row = vim.fn.screenpos(win, view.lnum, view.col + 1).row
  local height = vim.api.nvim_win_text_height(win, { start_row = view.topline - 1, start_vcol = view.skipcol }).all
  return pos.screenrow > cursor_row - vim.fn.winline() + height and 0 or pos.line
end

---The entries for a right click on the dashboard (`contextmenu.bind_buffer`). The dashboard acts on its own selection,
---not on the cursor, so the click has to select the repository under the pointer. On the header and below the last
---repository only what is about the whole dashboard is offered, elsewhere nothing.
---@return Ui.ContextMenu.Item[]
function M.at_click()
  local line = menu_enabled() and clicked_line()
  if not line then
    return {}
  end

  local dashboard_state = require("github_stats.dashboard.state")
  local state = dashboard_state.get_state()
  local index = dashboard_state.get_repo_from_line(line)
  if state and index and index ~= state.current_index then
    dashboard_state.set_current_index(index)
    require("github_stats.dashboard").schedule_render(false)
  end
  return build(index ~= nil)
end

---Convenience: the entries wrapped as a single nested submenu entry, for
---hosts that prefer a "GitHub Stats ▸" fly-out. Returns nil when there is
---nothing to show (integration disabled, or no items apply).
---@param label? string
---@return Ui.ContextMenu.Item|nil
function M.submenu(label)
  local items = M.items()
  if #items == 0 then
    return nil
  end
  return contextmenu.submenu(label or "GitHub Stats", items, { icon = ICON.stats })
end

return M
