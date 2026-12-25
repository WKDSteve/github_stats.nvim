---@module 'github_stats.popular_history'
---@brief When a referrer or a path was first and last seen, beyond the raw snapshots
---@description
--- GitHub reports the ten most popular referrers and paths as sums over 14 days, without daily values. A snapshot is
--- therefore no slice of time that could be added to the next one, and `retention` deletes it after `prune_days`. What
--- outlives it is kept in `<data>/<repo>/_referrers.json` and `_paths.json`:
---
--- - `seen`: per name the first and the last day it was in a snapshot, and the largest sums it had;
--- - `snapshots`: one whole snapshot per 14 days (the last of each fixed 14-day span), for comparing;
--- - `since`: the day of the first snapshot. What was in that one is not "new", only known from then on.
---
--- Merging takes the smallest `since`/`first`, the largest `last`/sums and the latest snapshot of a span, so the result
--- does not depend on the order files arrive in, and taking in a file twice changes nothing. The files lie beside the
--- metric folders, not in them: an older version of the plugin lists only those, and neither reads nor deletes these.

local foreign = require("github_stats.foreign")

local M = {}

local uv = vim.uv or vim.loop

M.SCHEMA = 1
---How long a name counts as new, in days.
M.NEW_DAYS = 7
---Length of a span of which one whole snapshot is kept: GitHub's window.
local SPAN_DAYS = 14

---The field of an item that names it.
local NAME_FIELD = { referrers = "referrer", paths = "path" }

---@class GHStats.PopularSeen
---@field first string day (YYYY-MM-DD)
---@field last string day
---@field count integer largest 14-day sum
---@field uniques integer largest 14-day sum of unique visitors

---@class GHStats.PopularSnapshot
---@field at string timestamp of the snapshot
---@field items { name: string, count: integer, uniques: integer }[]

---@class GHStats.PopularHistory
---@field since string|nil
---@field seen table<string, GHStats.PopularSeen>
---@field snapshots table<string, GHStats.PopularSnapshot> by number of the 14-day span

---@return GHStats.PopularHistory
local function empty()
  return { since = nil, seen = {}, snapshots = {} }
end

---@param repo string
---@param metric "referrers"|"paths"
---@return string
function M.path(repo, metric)
  local dir = require("github_stats.storage").get_metric_dir(repo, metric)
  return vim.fs.joinpath(vim.fs.dirname(dir), "_" .. metric .. ".json")
end

---@param value any
---@return integer
local function count_of(value)
  value = tonumber(value)
  return value and value == value and value >= 0 and value < 2 ^ 53 and math.floor(value) or 0
end

---@param value any
---@return string|nil
local function day_of(value)
  return type(value) == "string" and value:match("^%d%d%d%d%-%d%d%-%d%d") or nil
end

---Number of the day since 1970, from the calendar alone (no time zone).
---@param day string
---@return integer
local function day_number(day)
  local y, m, d = day:match("^(%d+)-(%d+)-(%d+)$")
  y, m, d = tonumber(y), tonumber(m), tonumber(d)
  if m <= 2 then
    y, m = y - 1, m + 12
  end
  return 365 * y + math.floor(y / 4) - math.floor(y / 100) + math.floor(y / 400) + math.floor((153 * m - 457) / 5) + d - 719469
end

---@param history GHStats.PopularHistory
---@param name string
---@param new GHStats.PopularSeen
local function merge_seen(history, name, new)
  local old = history.seen[name]
  if not old then
    history.seen[name] = vim.deepcopy(new)
    return
  end
  old.first = new.first < old.first and new.first or old.first
  old.last = new.last > old.last and new.last or old.last
  old.count = math.max(old.count, new.count)
  old.uniques = math.max(old.uniques, new.uniques)
end

---A text two snapshots of the same second can be put in order by.
---@param snapshot GHStats.PopularSnapshot
---@return string
local function rank(snapshot)
  local parts = { snapshot.at }
  for _, item in ipairs(snapshot.items) do
    parts[#parts + 1] = ("%s\1%d\1%d"):format(item.name, item.count, item.uniques)
  end
  return table.concat(parts, "\2")
end

---@param history GHStats.PopularHistory
---@param span string
---@param new GHStats.PopularSnapshot
local function merge_snapshot(history, span, new)
  local old = history.snapshots[span]
  if not old or rank(new) > rank(old) then
    history.snapshots[span] = new
  end
end

---@param into GHStats.PopularHistory
---@param other GHStats.PopularHistory
---@return GHStats.PopularHistory into
function M.merge(into, other)
  if other.since and (not into.since or other.since < into.since) then
    into.since = other.since
  end
  for name, entry in pairs(other.seen) do
    merge_seen(into, name, entry)
  end
  for span, snapshot in pairs(other.snapshots) do
    merge_snapshot(into, span, snapshot)
  end
  return into
end

---Take one stored snapshot in.
---@param history GHStats.PopularHistory
---@param metric "referrers"|"paths"
---@param record any a stored fetch: `{ timestamp, data }`
---@return boolean taken false when the record is not whole; its file must stay
function M.add(history, metric, record)
  if type(record) ~= "table" or type(record.timestamp) ~= "string" or type(record.data) ~= "table" then
    return false
  end
  local at = record.timestamp
  local day = day_of(at)
  if not day or (next(record.data) ~= nil and not vim.islist(record.data)) then
    return false
  end
  local items, by_name = {}, {}
  for _, raw in ipairs(record.data) do
    local name = type(raw) == "table" and foreign.key(raw[NAME_FIELD[metric]]) or nil
    if not name then
      return false
    end
    local count, uniques = count_of(raw.count), count_of(raw.uniques)
    local item = by_name[name]
    if item then
      item.count, item.uniques = math.max(item.count, count), math.max(item.uniques, uniques)
    else
      item = { name = name, count = count, uniques = uniques }
      by_name[name] = item
      items[#items + 1] = item
    end
  end
  table.sort(items, function(a, b)
    if a.count ~= b.count then
      return a.count > b.count
    end
    return a.name < b.name
  end)
  local other = empty()
  other.since = day
  for _, item in ipairs(items) do
    other.seen[item.name] = { first = day, last = day, count = item.count, uniques = item.uniques }
  end
  other.snapshots[tostring(math.floor(day_number(day) / SPAN_DAYS))] = {
    at = foreign.text(at) --[[@as string]],
    items = items,
  }
  M.merge(history, other)
  return true
end

---@param doc any
---@return GHStats.PopularHistory|nil
local function decode(doc)
  if type(doc) ~= "table" or type(doc.seen) ~= "table" or type(doc.snapshots) ~= "table" then
    return nil
  end
  local history = empty()
  history.since = day_of(doc.since)
  for name, raw in pairs(doc.seen) do
    local first, last = nil, nil
    if type(name) == "string" and type(raw) == "table" then
      first, last = day_of(raw.first), day_of(raw.last)
    end
    if not first or not last then
      return nil
    end
    history.seen[name] = { first = first, last = last, count = count_of(raw.count), uniques = count_of(raw.uniques) }
  end
  for span, raw in pairs(doc.snapshots) do
    if type(span) ~= "string" or type(raw) ~= "table" or not day_of(raw.at) or type(raw.items) ~= "table" then
      return nil
    end
    local items = {}
    for _, item in ipairs(raw.items) do
      if type(item) ~= "table" or type(item.name) ~= "string" then
        return nil
      end
      items[#items + 1] = { name = item.name, count = count_of(item.count), uniques = count_of(item.uniques) }
    end
    history.snapshots[span] = { at = raw.at, items = items }
  end
  return history
end

---@param path string
---@return GHStats.PopularHistory|nil history nil when the file is there but cannot be used
---@return string|nil err
local function load(path)
  local stat, stat_err, code = uv.fs_stat(path)
  if not stat then
    if code == "ENOENT" then
      return empty()
    end
    return nil, ("%s cannot be checked: %s"):format(path, tostring(stat_err))
  end
  local doc, err = require("lib.nvim.fs.json").read(path)
  if type(doc) == "table" and type(doc.schema) == "number" and doc.schema > M.SCHEMA then
    return nil, path .. " was written by a newer github_stats.nvim"
  end
  local history = decode(doc)
  if not history then
    return nil, ("%s is unreadable or malformed: %s"):format(path, tostring(err or "unexpected content"))
  end
  return history
end

---@param repo string
---@return string[]
local function names_of(repo)
  local names = { repo }
  local ok, before = pcall(function()
    return require("github_stats.repo_manifest").previous_names(repo)
  end)
  return vim.list_extend(names, ok and before or {})
end

---What is known about `repo`: the file, the files of its earlier names and every raw snapshot on disk.
---@param repo string
---@param metric "referrers"|"paths"
---@return GHStats.PopularHistory
---@return string|nil err the file of `repo` itself could not be used; the rest is in the result
function M.read(repo, metric)
  local history, err = empty(), nil
  for i, name in ipairs(names_of(repo)) do
    local stored, load_err = load(M.path(name, metric))
    if stored then
      M.merge(history, stored)
    elseif i == 1 then
      err = load_err
    end
  end
  for _, record in ipairs((require("github_stats.storage").read_metric_history(repo, metric))) do
    M.add(history, metric, record)
  end
  return history, err
end

---Write what the raw snapshots say into the file, so that they may be deleted. Nothing is written over a file that
---cannot be used.
---@param repo string
---@param metric "referrers"|"paths"
---@param files GHStats.MetricFileInfo[] raw snapshots listed before
---@return table<string, boolean>|nil taken paths whose content is in the file now; nil: none may be deleted
---@return string|nil err
function M.fold(repo, metric, files)
  local path = M.path(repo, metric)
  local taken, err
  local ok, lock_err = require("lib.nvim.fs.with_lock")(path, function()
    local history, load_err = load(path)
    if not history then
      err = load_err
      return true
    end
    local before = vim.deepcopy(history)
    for i, name in ipairs(names_of(repo)) do
      if i > 1 then
        M.merge(history, load(M.path(name, metric)) or empty())
      end
    end
    -- Read after `files` was listed, and from the disk: whatever is in that list is in what is read now, or named in
    -- the error. A file that arrives in between is taken in, but not deleted.
    local storage = require("github_stats.storage")
    storage.invalidate(repo, metric)
    local records, bad = storage.read_metric_history(repo, metric)
    for _, record in ipairs(records) do
      if not M.add(history, metric, record) then
        bad = bad or ("a snapshot of " .. tostring(record.timestamp) .. " is not usable")
      end
    end
    if not vim.deep_equal(before, history) then
      local written, write_err = require("lib.nvim.fs.json").write(path, {
        schema = M.SCHEMA,
        since = history.since,
        seen = next(history.seen) and history.seen or vim.empty_dict(),
        snapshots = next(history.snapshots) and history.snapshots or vim.empty_dict(),
      })
      if not written then
        err = tostring(write_err)
        return true
      end
    end
    if bad then
      err = "nothing deleted: " .. bad
      return true
    end
    taken = {}
    for _, file in ipairs(files) do
      taken[file.path] = true
    end
    return true
  end, { wait_ms = 500 })
  if not ok then
    return nil, tostring(lock_err)
  end
  return taken, err
end

---The history as far as "new" needs it: the file, and only the snapshots since it was last written. The dashboard asks
---for every repository, and a long `prune_days` keeps hundreds of snapshots, all but the last few in the file already.
---@param repo string
---@param metric "referrers"|"paths"
---@param files GHStats.MetricFileInfo[]
---@return GHStats.PopularHistory|nil # nil: unknown what was there before
local function recent(repo, metric, files)
  local history = load(M.path(repo, metric))
  if not history then
    return nil
  end
  if not history.since then
    local all, err = M.read(repo, metric)
    return not err and all or nil
  end
  local newest = history.since
  for _, snapshot in pairs(history.snapshots) do
    local day = day_of(snapshot.at)
    newest = day and day > newest and day or newest
  end
  for _, file in ipairs(files) do
    if file.date >= newest then
      M.add(history, metric, (require("lib.nvim.fs.json").read(file.path)))
    end
  end
  return history
end

---@alias GHStats.FirstDay { first: string, new: boolean }

---@type table<string, { stamp: string, names: table<string, boolean>, current: string[], days: table<string, GHStats.FirstDay> }>
local new_memo = {}

---@param repo string
---@param metric "referrers"|"paths"
---@param now? integer
---@return table<string, boolean> names by `foreign.key`
---@return string[] current the new ones in the newest snapshot, to be shown, most visits first
---@return table<string, GHStats.FirstDay> days
local function look(repo, metric, now)
  local dir = require("github_stats.storage").get_metric_dir(repo, metric)
  local path = M.path(repo, metric)
  local today = tostring(os.date("!%Y-%m-%d", now or os.time()))
  -- Asked at every key press in the dashboard: two stats while nothing changed.
  local before = vim.list_slice(names_of(repo), 2)
  local stamp = today .. "|" .. table.concat(before, "|")
  for _, p in ipairs({ dir, path }) do
    local st = uv.fs_stat(p)
    stamp = stamp .. (st and ("|%d.%d.%d"):format(st.mtime.sec, st.mtime.nsec, st.size) or "|")
  end
  local memo = new_memo[path]
  if memo and memo.stamp == stamp then
    return memo.names, memo.current, memo.days
  end

  local files = require("github_stats.storage").list_metric_files(repo, metric)
  table.sort(files, function(a, b)
    return a.name < b.name
  end)
  local names, current, days = {}, {}, {}
  local history, newest
  if #files > 0 then
    history = recent(repo, metric, files)
  elseif #before > 0 then
    -- renamed a moment ago: everything there is lies below the earlier names
    local err
    history, err = M.read(repo, metric)
    history = not err and history or nil
    local records = require("github_stats.storage").read_metric_history(repo, metric)
    newest = records[#records]
  end
  if history and history.since then
    local floor = day_number(today) - M.NEW_DAYS
    for name, entry in pairs(history.seen) do
      if entry.first > history.since then
        local new = day_number(entry.first) > floor
        names[name] = new or nil
        days[name] = { first = entry.first, new = new }
      end
    end
  end
  if next(names) then
    local record = newest or require("lib.nvim.fs.json").read(files[#files].path)
    local items = {}
    for _, item in ipairs(type(record) == "table" and type(record.data) == "table" and record.data or {}) do
      local raw = type(item) == "table" and item[NAME_FIELD[metric]] or nil
      if names[foreign.key(raw) or ""] then
        items[#items + 1] = {
          text = foreign.text(raw) --[[@as string]],
          count = count_of(item.count),
        }
      end
    end
    table.sort(items, function(a, b)
      if a.count ~= b.count then
        return a.count > b.count
      end
      return a.text < b.text
    end)
    for i, item in ipairs(items) do
      current[i] = item.text
    end
  end
  new_memo[path] = { stamp = stamp, names = names, current = current, days = days }
  return names, current, days
end

---The names first seen within the last `NEW_DAYS` days. None while the first snapshot is all there is to compare with,
---or while the history file cannot be used.
---@param repo string
---@param metric "referrers"|"paths"
---@param now? integer
---@return table<string, boolean> # by `foreign.key`
function M.new_names(repo, metric, now)
  return (look(repo, metric, now))
end

---The new names in the newest snapshot, cleaned, most visits first (read-only).
---@param repo string
---@param metric "referrers"|"paths"
---@param now? integer
---@return string[]
function M.new_in_latest(repo, metric, now)
  local _, current = look(repo, metric, now)
  return current
end

---The first day of every name that came after the first snapshot (of the others it is unknown), read-only.
---@param repo string
---@param metric "referrers"|"paths"
---@param now? integer
---@return table<string, GHStats.FirstDay> # by `foreign.key`: a name cleaning changed is not found by its text
function M.first_days(repo, metric, now)
  local _, _, days = look(repo, metric, now)
  return days
end

return M
