---@module 'github_stats.bindings.usrcmds.summary'
---@brief Cross-repository summary statistics
---@description
--- Displays aggregated statistics across all configured repositories
--- for a given metric type (clones or views).

local config = require("github_stats.config")
local analytics = require("github_stats.analytics")
local utils = require("github_stats.bindings.usrcmds.utils")

local M = {}

local str_format = string.format
local tbl_insert = table.insert

---Execute summary command
---@param args table Command arguments from nvim_create_user_command
---@see github_stats.analytics.query_all_repos
function M.execute(args)
  local metric = args.args

  if metric ~= "clones" and metric ~= "views" then
    config.notify("[github-stats] Metric must be 'clones' or 'views'", "error")
    return
  end

  local results, err = analytics.query_all_repos(metric, nil, nil)

  if err then
    config.notify(str_format("[github-stats] Errors occurred: %s", err), "warn")
  end

  if not results or vim.tbl_count(results) == 0 then
    config.notify("[github-stats] No data available", "info")
    return
  end

  -- Build output
  local lines = {
    str_format("Summary: %s across all repositories", metric),
    string.rep("=", 60),
    "",
  }

  if metric == "clones" then
    table.insert(lines, 3, "Note: " .. analytics.CLONES_HINT)
  end

  local repos = vim.tbl_keys(results)
  table.sort(repos, function(a, b)
    local x, y = results[a].total_count, results[b].total_count
    if x ~= y then
      return x > y
    end
    return a < b
  end)
  for _, repo in ipairs(repos) do
    local stats = results[repo]
    tbl_insert(lines, str_format("Repository: %s", repo))
    tbl_insert(lines, str_format("  Period: %s to %s", stats.period_start, stats.period_end))
    tbl_insert(lines, str_format("  Total Count: %s", utils.format_number(stats.total_count)))
    tbl_insert(lines, str_format("  Total Uniques: %s", utils.format_number(stats.total_uniques)))
    tbl_insert(lines, "")
  end

  utils.show_float(lines, str_format("GitHub Stats Summary: %s", metric))
end

---Get completion candidates
---@param arg_lead string Current argument being typed
---@param _cmd_line string Full command line (unused)
---@param _cursor_pos number Cursor position (unused)
---@return string[] # Completion candidates
---@diagnostic disable-next-line: unused-local
function M.complete(arg_lead, _cmd_line, _cursor_pos)
  local metrics = { "clones", "views" }
  return vim.tbl_filter(function(metric)
    return vim.startswith(metric, arg_lead)
  end, metrics)
end

return M
