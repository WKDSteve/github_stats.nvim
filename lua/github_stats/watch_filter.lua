---@module 'github_stats.watch_filter'
---@brief Which repositories found through `watch_users` are tracked
---@description
--- `watch_exclude` and `watch_forks` narrow what `watch_users` finds. They never touch the explicit `repos` list:
--- a repository named there is tracked whatever these two say (the callers only ask about found ones).

local M = {}

---`pattern` as a Lua pattern: `*` stands for any run of characters, everything else is literal.
---@param pattern string
---@return string
local function to_lua(pattern)
  return "^" .. vim.pesc(pattern:lower()):gsub("%%%*", ".*") .. "$"
end

---Whether `watch_exclude` names the repository. A pattern with a "/" is compared with `owner/name`, one without with
---the name alone. Upper and lower case do not count, as on GitHub.
---@param repo string "owner/name"
---@param patterns string[]|nil
---@return boolean
function M.excluded(repo, patterns)
  if type(patterns) ~= "table" then
    return false
  end
  local full = repo:lower()
  local name = full:match("([^/]*)$")
  for _, pattern in ipairs(patterns) do
    if type(pattern) == "string" and pattern ~= "" then
      if (pattern:find("/", 1, true) and full or name):match(to_lua(pattern)) then
        return true
      end
    end
  end
  return false
end

---Whether a found repository is tracked under `cfg`. Forks are, unless `watch_forks` is false (without the key a
---configuration behaves as it did before the key existed).
---@param repo string "owner/name"
---@param fork boolean|nil
---@param cfg GHStats.SetupOptions|nil
---@return boolean
function M.wanted(repo, fork, cfg)
  cfg = cfg or {}
  if fork == true and cfg.watch_forks == false then
    return false
  end
  return not M.excluded(repo, cfg.watch_exclude)
end

return M
