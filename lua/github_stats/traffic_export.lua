---@module 'github_stats.traffic_export'
---@brief All public repositories in one file for other programs: `<digest_dir>/export/github-traffic.json`
---@description
--- The digests (`github_stats.digest`) are per repository, hold private ones too, and their `root.json` names folders of
--- this machine. The export is the part that may be shown elsewhere: `github-traffic/1`, see docs/FEATURES/TRAFFIC-EXPORT.md
--- and schemas/github-traffic/1.
---
--- - Only a repository `github_stats.repo_manifest` calls public right now. Of the others the file holds the number, no
---   name, and nothing here puts a name into a message.
--- - Built from nothing each time, field by field: what is not named below cannot get in.
--- - A file that cannot be replaced is removed: an old one could name a repository that is private by now.

local foreign = require("github_stats.foreign")

local M = {}

local uv = vim.uv or vim.loop

M.SCHEMA = "github-traffic/1"

---Error of the last deferred write; it names no repository.
---@type string?
M.last_error = nil

---@return string
function M.path()
  return require("github_stats.digest").digest_dir() .. "/export/github-traffic.json"
end

---@param time integer
---@return string
local function iso(time)
  return tostring(os.date("!%Y-%m-%dT%H:%M:%SZ", time))
end

---@param value any
---@return integer|nil
local function count_of(value)
  return type(value) == "number" and value == value and value >= 0 and value < 2 ^ 53 and math.floor(value) or nil
end

---@param value any
---@param pattern string
---@return string|nil
local function matching(value, pattern)
  return type(value) == "string" and value:match(pattern) or nil
end

---@param raw any one metric of a digest
---@return table|nil
local function metric(raw)
  if type(raw) ~= "table" then
    return nil
  end
  local out = {}
  for _, window in ipairs({ "d7", "d30", "d90" }) do
    local w = type(raw[window]) == "table" and raw[window] or {}
    local count, uniques = count_of(w.count), count_of(w.uniques)
    if not count or not uniques then
      return nil
    end
    out[window] = { count = count, uniques = uniques }
  end
  local trend = raw.trend
  if type(trend) == "number" and trend == trend and math.abs(trend) < 2 ^ 53 then
    out.trend = trend
  end
  return out
end

---@param raw any the `referrers` or `paths` of a digest
---@param field "referrer"|"path"
---@param more fun(out: table, item: table)
---@return table[]|nil # nil: unknown, not "none"
local function top(raw, field, more)
  if type(raw) ~= "table" then
    return nil
  end
  local list = {}
  for _, item in ipairs(raw) do
    -- cleaned again: the digest may have been written by a version that did not
    local name = type(item) == "table" and foreign.text(item[field]) or nil
    local count, uniques = nil, nil
    if name then
      count, uniques = count_of(item.count), count_of(item.uniques)
    end
    if name and count and uniques then
      local out = { [field] = name, count = count, uniques = uniques }
      more(out, item)
      list[#list + 1] = out
    end
  end
  return list
end

---@param repo string
---@param entry GHStats.ManifestEntry
---@param now integer
---@return table|nil # nil: no usable digest
local function repo_entry(repo, entry, now)
  local digest = require("github_stats.digest")
  local d = require("lib.nvim.fs.json").read(digest.digest_file(repo))
  if type(d) ~= "table" or d.schema ~= digest.SCHEMA or d.repo ~= repo then
    return nil
  end
  local views, clones = metric(d.views), metric(d.clones)
  if not views or not clones then
    return nil
  end
  local day = "^%d%d%d%d%-%d%d%-%d%d$"
  local from = type(d.span) == "table" and matching(d.span.from, day) or nil
  local to = type(d.span) == "table" and matching(d.span.to, day) or nil

  local first_days = require("github_stats.popular_history").first_days(repo, "referrers", now)
  return {
    repo = repo,
    archived = entry.archived == true,
    fork = entry.fork == true,
    -- null, not absent and never 0: unknown
    stars = entry.stars or vim.NIL,
    stars_at = entry.stars and iso(entry.public_at) or vim.NIL,
    fetched = matching(d.fetched, "^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"),
    span = from and to and { from = from, to = to } or nil,
    views = views,
    clones = clones,
    referrers = top(d.referrers, "referrer", function(out)
      local known = first_days[out.referrer]
      if known then
        out.first_seen, out.new = known.first, known.new
      end
    end),
    paths = top(d.paths, "path", function(out, item)
      out.title = foreign.text(item.title)
    end),
  }
end

---@param now? integer
---@return table export
function M.build(now)
  now = now or os.time()
  local manifest = require("github_stats.repo_manifest")
  local repos, excluded, valid_until = {}, 0, nil
  for _, repo in ipairs(require("github_stats.config").get_repos()) do
    require("github_stats.slice").checkpoint()
    if manifest.is_public(repo, now) then
      local entry = (manifest.read())[repo]
      local item = repo_entry(repo, entry, now)
      if item then
        repos[#repos + 1] = item
        local till = entry.public_at + manifest.FRESH_S
        valid_until = valid_until and math.min(valid_until, till) or till
      end
    else
      excluded = excluded + 1
    end
  end
  table.sort(repos, function(a, b)
    if a.views.d30.count ~= b.views.d30.count then
      return a.views.d30.count > b.views.d30.count
    end
    return a.repo < b.repo
  end)
  return {
    schema = M.SCHEMA,
    plugin = "github_stats.nvim",
    kind = "fleet",
    form = "export",
    generated_at = iso(now),
    valid_until = iso(valid_until or now + manifest.FRESH_S),
    capabilities = { "referrers_first_seen" },
    excluded = excluded,
    notes = { clones = "may_include_ci", uniques = "sum_of_days" },
    repos = repos,
  }
end

---Take the file away; an old one must not outlive what it was allowed to say.
---@param path string
---@param why string
---@return "error" outcome
---@return string err
local function withdraw(path, why)
  if uv.fs_stat(path) then
    local ok, err = os.remove(path)
    if not ok then
      why = why .. "; the old file could not be removed either: " .. tostring(err)
    end
  end
  return "error", why
end

---Build and write the export. Never raises, and no message names a repository.
---@param now? integer
---@return "written"|"unchanged"|"skipped"|"error" outcome
---@return string? err
function M.write(now)
  local path = M.path()
  -- vim.json, not lib.nvim's encoder: that one has no null, which `stars` needs.
  local ok, export, text = pcall(function()
    local built = M.build(now)
    return built, vim.json.encode(built)
  end)
  if not ok then
    return withdraw(path, "the export could not be built")
  end
  local json = require("lib.nvim.fs.json")
  local there = uv.fs_stat(path) ~= nil
  if not there and #export.repos == 0 then
    return "skipped", nil
  end
  local old = there and json.read(path) or nil
  if type(old) == "table" then
    local a, b = old, require("lib.nvim.json").decode(text) or {}
    a.generated_at, b.generated_at = nil, nil
    -- without a listed repository nothing expires, and the time would be a new one at every call
    if #export.repos == 0 then
      a.valid_until, b.valid_until = nil, nil
    end
    if vim.deep_equal(a, b) then
      return "unchanged", nil
    end
  end
  local written, err = require("lib.nvim.fs.write.atomic")(path, text .. "\n", { mkdirp = true, tmp_name = json.tmp_path })
  if not written then
    return withdraw(path, tostring(err))
  end
  return "written", nil
end

---`write` in short steps on later turns of the event loop; what went wrong is in `M.last_error`.
---@return nil
function M.write_later()
  require("github_stats.slice").run(function()
    local _, err = M.write()
    M.last_error = err
  end, function()
    M.last_error = "the export could not be written"
  end)
end

return M
