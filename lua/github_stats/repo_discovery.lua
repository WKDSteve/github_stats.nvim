---@module 'github_stats.repo_discovery'
---@brief Auto-discovery of repositories to track via GitHub usernames
---@description
--- Resolves the `watch_users` config option into a flat, deduped list of
--- "owner/repo" names by listing each configured username's public
--- repositories. Used by the background fetch cycle to extend the
--- explicitly configured `repos` list without requiring the user to
--- hand-maintain it.

local api = require("github_stats.api")
local unique = require("lib.lua.tables.unique_table").unique

local config = require("github_stats.config")
local filter = require("github_stats.watch_filter")

local M = {}

---What the listings said, for `github_stats.repo_manifest`.
---@class GHStats.Listing
---@field found GHStats.FoundRepo[] every public repository listed, also the ones not tracked
---@field complete string[] users whose whole listing arrived
---@field failed string[] users whose listing failed or was cut off

---Discover all public repositories for a set of GitHub usernames
---@param usernames string[] GitHub usernames to list repositories for
---@param callback fun(repo_names: string[], errors: table<string, string>, listing: GHStats.Listing) Completion callback;
---  `repo_names`: the found ones that are tracked (`watch_exclude`, `watch_forks`)
function M.discover(usernames, callback)
  ---@type GHStats.Listing
  local listing = { found = {}, complete = {}, failed = {} }
  if not usernames or #usernames == 0 then
    callback({}, {}, listing)
    return
  end

  local completed = 0
  local all_names = {}
  local errors = {}

  local function check_complete()
    completed = completed + 1
    if completed == #usernames then
      callback(unique(all_names), errors, listing)
    end
  end

  for _, username in ipairs(usernames) do
    api.list_user_repos(username, function(repo_names, err, found, complete)
      local fork = {}
      for _, repo in ipairs(found or {}) do
        fork[repo.name] = repo.fork
        listing.found[#listing.found + 1] = repo
      end
      table.insert(complete and listing.complete or listing.failed, username)
      for _, name in ipairs(repo_names or {}) do
        if filter.wanted(name, fork[name], config.get()) then
          all_names[#all_names + 1] = name
        end
      end
      if err then
        errors[username] = err
      end
      check_complete()
    end)
  end
end

return M
