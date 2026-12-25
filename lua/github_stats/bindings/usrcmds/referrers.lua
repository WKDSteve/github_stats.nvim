---@module 'github_stats.bindings.usrcmds.referrers'
---@brief Top referrer sources display
---@description
--- Shows the top referring domains/sources for a repository.
--- Supports configurable limit on number of results.

local config = require("github_stats.config")
local analytics = require("github_stats.analytics")
local utils = require("github_stats.bindings.usrcmds.utils")

local M = {}

local str_format = string.format

---Execute referrers command
---@param args table Command arguments from nvim_create_user_command
---@see github_stats.analytics.get_top_referrers
function M.execute(args)
  local parts = vim.split(args.args, "%s+")

  if #parts < 1 then
    config.notify("[github-stats] Usage: :GithubStats referrers {repo} [limit]", "error")
    return
  end

  local repo = parts[1]
  local limit = tonumber(parts[2]) or 10

  local referrers, err = analytics.get_top_referrers(repo, limit)

  if err then
    config.notify(str_format("[github-stats] Error: %s", err), "error")
    return
  end

  if #referrers == 0 then
    config.notify("[github-stats] No referrer data available", "info")
    return
  end

  -- Build output
  local lines = {
    str_format("Top Referrers: %s", repo),
    string.rep("=", 60),
    "",
  }

  for i, ref in ipairs(referrers) do
    table.insert(lines, str_format("%2d. %s%s", i, tostring(ref.referrer), ref.is_new and "  (new)" or ""))
    table.insert(
      lines,
      str_format("    Count: %s, Uniques: %s", utils.format_number(ref.count), utils.format_number(ref.uniques))
    )
  end

  utils.show_float(lines, str_format("Top Referrers: %s", repo))
end

---Get completion candidates
---@param arg_lead string Current argument being typed
---@param cmd_line string Full command line
---@param _cursor_pos number Cursor position (unused)
---@return string[] # Completion candidates
---@diagnostic disable-next-line: unused-local
function M.complete(arg_lead, cmd_line, _cursor_pos)
  -- Split command line and count arguments
  local parts = vim.split(vim.trim(cmd_line), "%s+")
  local arg_index = #parts

  -- If command line ends with space, we're starting a new argument
  if cmd_line:match("%s$") then
    arg_index = arg_index + 1
  end

  -- First argument: repository
  if arg_index == 2 then
    local repos = config.get_repos()
    return vim.tbl_filter(function(repo)
      return vim.startswith(repo, arg_lead)
    end, repos)
  end

  -- Second argument: limit (no completion)
  return {}
end

return M
