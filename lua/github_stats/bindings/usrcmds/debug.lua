---@module 'github_stats.bindings.usrcmds.debug'
---@brief Diagnostic information display
---@description
--- Tests configuration, token access, and API connectivity.
--- Provides detailed error information for troubleshooting.

local config = require("github_stats.config")
local api = require("github_stats.api")
local fetcher = require("github_stats.fetcher")
local utils = require("github_stats.bindings.usrcmds.utils")

local M = {}

local str_format = string.format
local tbl_insert = table.insert

---Execute debug command
---@param _args table Command arguments (unused)
---@see github_stats.config, github_stats.api, github_stats.fetcher
---@diagnostic disable-next-line : unused-local
function M.execute(_args)
  -- Test config
  local cfg = config.get()
  if not cfg then
    config.notify("[github-stats] Config not loaded", "error")
    return
  end

  local tracked_repos = config.get_repos()
  local static_count = #(cfg.repos or {})
  local discovered_count = #tracked_repos - static_count

  local lines = {
    "GitHub Stats Debug Info",
    string.rep("=", 60),
    "",
    str_format("Repositories: %d tracked (%d explicit, %d discovered)", #tracked_repos, static_count, discovered_count),
    str_format("Token source: %s", cfg.token_source),
    str_format("Notification level: %s", cfg.notification_level or "all"),
    str_format("Background fetch: %s", (cfg.background == nil or cfg.background.enabled ~= false) and "enabled" or "disabled"),
  }

  if cfg.watch_users and #cfg.watch_users > 0 then
    tbl_insert(lines, str_format("Watched users: %s", table.concat(cfg.watch_users, ", ")))
  end

  -- Test token
  local token, token_err = config.get_token()
  if token then
    tbl_insert(lines, str_format("Token: Present (%d chars)", #token))
  else
    tbl_insert(lines, str_format("Token: ERROR - %s", token_err))
  end

  -- Show last fetch errors if available
  tbl_insert(lines, "")
  tbl_insert(lines, "Last Fetch Summary:")
  tbl_insert(lines, string.rep("-", 60))

  if fetcher.last_fetch_summary then
    local summary = fetcher.last_fetch_summary
    if not summary then
      config.notify("[github-stats] summary is nil in debug usercommand", "warn")
      return
    end
    tbl_insert(lines, str_format("Timestamp: %s", summary.timestamp))
    tbl_insert(lines, str_format("Successful: %d metrics", #summary.success))
    tbl_insert(lines, str_format("Errors: %d", vim.tbl_count(summary.errors)))

    if vim.tbl_count(summary.errors) > 0 then
      tbl_insert(lines, "")
      tbl_insert(lines, "Error Details:")
      for repo_metric, error_msg in pairs(summary.errors) do
        tbl_insert(lines, str_format("  • %s: %s", repo_metric, error_msg))
      end
    end
  else
    tbl_insert(lines, "No fetch performed yet")
  end

  tbl_insert(lines, "")
  tbl_insert(lines, "Digest:")
  tbl_insert(lines, string.rep("-", 60))
  local digest = require("github_stats.digest")
  tbl_insert(lines, str_format("Directory: %s", digest.digest_dir()))
  local result = digest.last_result
  if digest.last_error then
    tbl_insert(lines, str_format("Last write raised: %s", digest.last_error))
  elseif result then
    tbl_insert(
      lines,
      str_format(
        "Last write: %d written, %d unchanged, %d without history, %d error(s)",
        #result.written,
        #result.unchanged,
        #result.skipped,
        vim.tbl_count(result.errors)
      )
    )
    for repo, err in pairs(result.errors) do
      tbl_insert(lines, str_format("  • %s: %s", repo, err))
    end
  else
    tbl_insert(lines, "No digest written in this session yet")
  end

  tbl_insert(lines, "")
  tbl_insert(lines, "Testing first repository...")

  if #tracked_repos > 0 then
    local test_repo = tracked_repos[1]
    tbl_insert(lines, str_format("Repo: %s", test_repo))

    -- Test API call
    api.fetch_metric_async(test_repo, "clones", function(data, err)
      if err then
        tbl_insert(lines, str_format("Error: %s", err))
      else
        tbl_insert(lines, "Success! Sample data:")
        tbl_insert(lines, vim.inspect(data):sub(1, 200))
      end

      utils.show_float(lines, "Debug Info")
    end)
  else
    tbl_insert(lines, "No repositories configured")
    utils.show_float(lines, "Debug Info")
  end
end

return M
