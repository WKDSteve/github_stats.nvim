---@module 'github_stats.repo_manifest'
---@brief What the collector learnt about the repositories themselves: `<data>/repos.json`
---@description
--- The history says how much traffic a repository had, not what it is. Three things need more than that, on machines
--- that never ask GitHub (remote mode: the workflow asks, everyone else reads the pulled files):
---
--- - which repositories `watch_users` found, so that they are tracked here and not only in the workflow;
--- - which name a renamed repository had, so that its history goes on (`previous_names`);
--- - whether a repository is public, and when GitHub said so last (`is_public`).
---
--- The file lies in the history and travels with it. It therefore never names a repository GitHub called private: such
--- a one is left out, or taken out when it was public before. `is_public` fails closed: without a fresh "public" from
--- GitHub (no entry, too old, the last check failed, a broken file) the answer is no.
---
--- Whoever collects writes it (the workflow's `collect`, or the background cycle in local mode). It can be rebuilt by
--- asking again, except for the old names, so a broken file is copied aside before a new one takes its place.

local M = {}

local uv = vim.uv or vim.loop

M.SCHEMA = 1
---A "public" older than this no longer counts.
M.FRESH_S = 72 * 3600
---A clock of another machine may be ahead by this much.
local SKEW_S = 3600
---An explicit repository is asked about again after this long; a watched one is in every listing anyway.
local RECHECK_S = 20 * 3600

---@class GHStats.ManifestEntry
---@field id integer|nil GitHub's id
---@field fork boolean|nil
---@field archived boolean|nil
---@field public_at integer|nil when GitHub last said "public" (Unix time); nil: the last check did not
---@field stars integer|nil stars at `public_at` (the same answer said both); nil: unknown, not 0
---@field previous string[]|nil names it had before, newest first

---@return string|nil
function M.path()
  local root = require("github_stats.config").get_storage_root()
  return root and (root .. "/repos.json") or nil
end

---@param name any
---@return boolean
local function valid_name(name)
  return type(name) == "string" and name:match("^[%w._-]+/[%w._-]+$") ~= nil
end

---@param value any
---@return integer|nil
local function integer(value)
  return type(value) == "number" and value == math.floor(value) and value >= 0 and value < 2 ^ 53 and value or nil
end

---@param raw any
---@return GHStats.ManifestEntry|nil
local function entry_of(raw)
  if type(raw) ~= "table" then
    return nil
  end
  local previous = {}
  for _, name in ipairs(type(raw.previous) == "table" and raw.previous or {}) do
    if valid_name(name) then
      previous[#previous + 1] = name
    end
  end
  return {
    id = integer(raw.id),
    fork = raw.fork == true or nil,
    archived = raw.archived == true or nil,
    public_at = integer(raw.public_at),
    stars = integer(raw.stars),
    previous = #previous > 0 and previous or nil,
  }
end

---@param path string
---@return table<string, GHStats.ManifestEntry> repos
---@return "ok"|"missing"|"broken"|"newer"|"unreadable" state
local function load(path)
  local stat, _, code = uv.fs_stat(path)
  if not stat then
    return {}, code == "ENOENT" and "missing" or "unreadable"
  end
  local doc, err = require("lib.nvim.fs.json").read(path)
  if type(doc) ~= "table" then
    return {}, tostring(err):find("^read failed") and "unreadable" or "broken"
  end
  if type(doc.schema) ~= "number" or type(doc.repos) ~= "table" then
    return {}, "broken"
  end
  if doc.schema > M.SCHEMA then
    return {}, "newer"
  end
  local repos = {}
  for name, raw in pairs(doc.repos) do
    local entry = valid_name(name) and entry_of(raw) or nil
    if entry then
      repos[name] = entry
    end
  end
  return repos, "ok"
end

---The file as last read, with what identifies its bytes on disk.
---@type { key: string, repos: table<string, GHStats.ManifestEntry>, state: string }|nil
local memo = nil

---Repositories GitHub called private, or refused to show, in this session: the "no" holds also when the file could
---not be written.
---@type table<string, boolean>
local denied = {}

---@return table<string, GHStats.ManifestEntry> repos read-only
---@return "ok"|"missing"|"broken"|"newer"|"unreadable" state
function M.read()
  local path = M.path()
  if not path then
    return {}, "missing"
  end
  local st = uv.fs_stat(path)
  local key = path .. (st and ("|%s|%d.%d|%d"):format(tostring(st.ino), st.mtime.sec, st.mtime.nsec, st.size) or "|none")
  if not memo or memo.key ~= key then
    local repos, state = load(path)
    memo = { key = key, repos = repos, state = state }
  end
  return memo.repos, memo.state
end

---The repositories `watch_users` found according to the file, sorted by name.
---@param cfg GHStats.SetupOptions
---@return string[]
function M.watched(cfg)
  local users = {}
  for _, user in ipairs(cfg.watch_users or {}) do
    if type(user) == "string" then
      users[user:lower()] = true
    end
  end
  if next(users) == nil then
    return {}
  end
  local filter = require("github_stats.watch_filter")
  local names = {}
  for name, entry in pairs((M.read())) do
    if users[name:match("^[^/]+"):lower()] and filter.wanted(name, entry.fork, cfg) then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

---Names `repo` had before a rename, newest first; their folders hold its older history. A name that belongs to
---another repository by now is none of them.
---@param repo string
---@return string[]
function M.previous_names(repo)
  local repos = M.read()
  local names = {}
  for _, name in ipairs(repos[repo] and repos[repo].previous or {}) do
    if name ~= repo and not repos[name] then
      names[#names + 1] = name
    end
  end
  return names
end

---Whether GitHub said recently that `repo` is public. Every doubt is a no.
---@param repo string
---@param now? integer
---@return boolean
function M.is_public(repo, now)
  local repos, state = M.read()
  local entry = repos[repo]
  if state ~= "ok" or denied[repo] or not entry or not entry.public_at then
    return false
  end
  local age = (now or os.time()) - entry.public_at
  return age <= M.FRESH_S and age >= -SKEW_S
end

---@class GHStats.ManifestNews
---@field listing GHStats.Listing|nil what the listings of the watched users said
---@field public public GHStats.FoundRepo[]|nil explicit repositories GitHub called public
---@field public private string[]|nil ... called private: their entry goes
---@field unknown string[]|nil ... could not be asked about: no longer confirmed

---Apply `news` to `repos` (changed in place).
---@param repos table<string, GHStats.ManifestEntry>
---@param news GHStats.ManifestNews
---@param now integer
local function apply(repos, news, now)
  local cfg = require("github_stats.config").get() or {}
  local filter = require("github_stats.watch_filter")
  local listing = news.listing or { found = {}, complete = {}, failed = {} }

  ---@type table<string, GHStats.FoundRepo>
  local found, seen = {}, {}
  for _, repo in ipairs(listing.found) do
    seen[repo.name:lower()] = true
    if repos[repo.name] or filter.wanted(repo.name, repo.fork, cfg) then
      found[repo.name] = repo
    end
  end
  for _, repo in ipairs(news.public or {}) do
    seen[repo.name:lower()] = true
    found[repo.name] = repo
  end

  -- Who had which id, before anything is changed.
  local by_id = {}
  for name, entry in pairs(repos) do
    if entry.id and not seen[name:lower()] then
      by_id[entry.id] = by_id[entry.id] or {}
      table.insert(by_id[entry.id], name)
    end
  end

  local function each_of(users, fn)
    local owners = {}
    for _, user in ipairs(users) do
      owners[user:lower()] = true
    end
    for name, entry in pairs(repos) do
      if owners[name:match("^[^/]+"):lower()] and not seen[name:lower()] then
        fn(name, entry)
      end
    end
  end

  for name, repo in pairs(found) do
    if valid_name(name) then
      local old = repos[name] or {}
      local previous = vim.list_slice(old.previous or {})
      -- The same id under another name: renamed. The history below the old name stays where it is and is read along.
      local was = repo.id and by_id[repo.id] or {}
      table.sort(was)
      for _, old_name in ipairs(was) do
        local chain = { old_name }
        vim.list_extend(chain, repos[old_name] and repos[old_name].previous or {})
        vim.list_extend(previous, chain)
      end
      local unique, names = { [name] = true }, {}
      for _, p in ipairs(previous) do
        if not unique[p] then
          unique[p] = true
          names[#names + 1] = p
        end
      end
      repos[name] = {
        id = repo.id or old.id,
        fork = repo.fork or nil,
        archived = repo.archived or nil,
        public_at = now,
        stars = integer(repo.stars),
        previous = #names > 0 and names or nil,
      }
      denied[name] = nil
    end
  end
  for _, repo in pairs(found) do
    for _, old_name in ipairs(repo.id and by_id[repo.id] or {}) do
      repos[old_name] = nil
    end
  end

  -- A whole listing without it: private, deleted, or given away. Either way not a public repository of that user.
  each_of(listing.complete, function(name)
    repos[name] = nil
    denied[name] = true
  end)
  each_of(listing.failed, function(_, entry)
    entry.public_at = nil
  end)
  for _, name in ipairs(news.private or {}) do
    repos[name] = nil
    denied[name] = true
  end
  for _, name in ipairs(news.unknown or {}) do
    denied[name] = true
    if repos[name] then
      repos[name].public_at = nil
    end
  end
end

---Copy a broken file aside; false when that failed (it is not written over then).
---@param path string
---@return boolean
local function keep_aside(path)
  local found, quarantine = pcall(require, "lib.nvim.fs.quarantine")
  local fd = found and io.open(path, "rb") or nil
  local content = fd and fd:read("*a")
  if fd then
    fd:close()
  end
  if not content then
    return false
  end
  local _, ok = quarantine(path, content)
  return ok == true
end

---Whether two versions differ in more than fresh timestamps.
---@param a table<string, GHStats.ManifestEntry>
---@param b table<string, GHStats.ManifestEntry>
---@return boolean
local function worth_writing(a, b)
  for name, entry in pairs(b) do
    local old = a[name]
    if not old or (old.public_at == nil) ~= (entry.public_at == nil) then
      return true
    end
    -- The hourly cycle confirms every repository again: written once a day, a synced folder is not touched for less.
    if entry.public_at and math.abs(entry.public_at - old.public_at) >= RECHECK_S then
      return true
    end
    local x, y = vim.deepcopy(old), vim.deepcopy(entry)
    x.public_at, y.public_at = nil, nil
    -- A changed number waits for the daily write as well (the file then holds the older one, with its older time); one
    -- that was unknown, or is now, does not.
    if (x.stars == nil) == (y.stars == nil) then
      x.stars, y.stars = nil, nil
    end
    if not vim.deep_equal(x, y) then
      return true
    end
  end
  for name in pairs(a) do
    if not b[name] then
      return true
    end
  end
  return false
end

---Take over what was learnt. Under a lock: two editors in local mode collect side by side.
---@param news GHStats.ManifestNews
---@param now? integer
---@return boolean ok
---@return string|nil err
function M.record(news, now)
  local path = M.path()
  if not path then
    return false, "no data folder"
  end
  now = now or os.time()
  local write_err
  local ok, lock_err = require("lib.nvim.fs.with_lock")(path, function()
    local repos, state = load(path)
    local before = vim.deepcopy(repos)
    apply(repos, news, now)
    if state == "newer" or state == "unreadable" then
      write_err = state == "newer" and "written by a newer github_stats.nvim" or "cannot be read"
      return true
    end
    if state == "ok" and not worth_writing(before, repos) or state == "missing" and next(repos) == nil then
      return true
    end
    if state == "broken" and not keep_aside(path) then
      write_err = "broken, and it could not be copied aside"
      return true
    end
    local written, err = require("lib.nvim.fs.json").write(path, {
      schema = M.SCHEMA,
      repos = next(repos) and repos or vim.empty_dict(),
    })
    write_err = not written and tostring(err) or nil
    return true
  end, { wait_ms = 500 })
  if not ok then
    -- What was refused stays refused in this session all the same.
    apply(vim.deepcopy((M.read())), news, now)
    write_err = tostring(lock_err)
  end
  memo = nil
  -- the names a history is read under may have changed
  pcall(function()
    require("github_stats.storage").invalidate()
  end)
  return write_err == nil, write_err and ("repos.json: " .. write_err) or nil
end

---When an explicit repository was last answered for with a clear "no", in this session: it is not asked about at
---every cycle.
---@type table<string, integer>
local refused_at = {}

---Ask GitHub about the explicit repositories no listing answered for, and record it. One request each, at most once a
---day unless `force`.
---@param repos string[] the explicit list
---@param opts { force?: boolean, listing?: GHStats.Listing }
---@param done? fun(ok: boolean, err: string|nil)
function M.check_explicit(repos, opts, done)
  done = done or function() end
  local config = require("github_stats.config")
  local answered = {}
  for _, repo in ipairs(opts.listing and opts.listing.found or {}) do
    answered[repo.name] = true
  end
  local now = os.time()
  local known = M.read()
  local due = {}
  for _, repo in ipairs(repos) do
    local at = known[repo] and known[repo].public_at or refused_at[repo]
    local recent = at ~= nil and now - at >= 0 and now - at < RECHECK_S
    if valid_name(repo) and not answered[repo] and (opts.force or not recent) then
      due[#due + 1] = repo
    end
  end
  -- Without a token nothing is asked; what is known ages out by itself.
  if #due == 0 or not config.get_token() then
    done(true)
    return
  end
  local public, private, unknown = {}, {}, {} ---@type GHStats.FoundRepo[], string[], string[]
  local api = require("github_stats.api")
  require("lib.nvim.async").map_limit(due, 4, function(repo, _, next_one)
    api.get_visibility(repo, function(state, found)
      if state == "public" and found then
        table.insert(public, found)
      else
        table.insert(state == "private" and private or unknown, repo)
        refused_at[repo] = state ~= "failed" and os.time() or nil
      end
      next_one(true)
    end)
  end, function(results)
    for i, repo in ipairs(due) do
      if not results[i] then
        table.insert(unknown, repo) -- the request could not even be started
      end
    end
    done(M.record({ public = public, private = private, unknown = unknown }))
  end)
end

return M
