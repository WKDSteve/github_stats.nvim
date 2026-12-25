---@module 'github_stats.retention'
---@brief Bounds disk usage of stored metric history
---@description
--- clones/views: GitHub's traffic API returns a rolling 14-day window per
--- fetch, so once a calendar day falls out of that window, no future fetch
--- can revise its value. Once a day is older than `cutoff_days` (>=14, so
--- every fetch that could still touch it has already happened), its
--- deduplicated {count, uniques} -- exactly what github_stats.analytics
--- already computes -- is folded into a single per-repo/metric archive file.
--- The archive is shaped like a raw API response (data.clones/data.views),
--- so storage.read_metric_history and analytics' deduplication pick it up
--- unchanged; no other module needs to know it exists. Once a day's value is
--- archived, the raw fetch files that could only ever have contributed that
--- (now-redundant) data are deleted.
---
--- referrers/paths: what a snapshot says about when a name was seen is written
--- into `_referrers.json`/`_paths.json` first (github_stats.popular_history),
--- on every run and for every file, also the young ones. Files past
--- `prune_days` are deleted after that, always keeping the newest one.

local config = require("github_stats.config")
local storage = require("github_stats.storage")
local analytics = require("github_stats.analytics")

local M = {}

local str_format = string.format

local ARCHIVE_FILENAME = "_archive.json"

---@internal
---@param days integer
---@return string # ISO date (YYYY-MM-DD)
local function cutoff_date(days)
  return tostring(os.date("!%Y-%m-%d", os.time() - days * 86400))
end

---@internal
---Extract calendar date from an ISO timestamp
---@param timestamp string
---@return string
local function date_of(timestamp)
  return timestamp:match("^(%d%d%d%d%-%d%d%-%d%d)") or ""
end

---@internal
---@return table # Fresh archive skeleton shaped like a raw API response
local function empty_archive(metric)
  return {
    -- Older than every fetch: analytics lets the newest record win per day, and an archive stamped with its own
    -- creation time would hide a finished day in a fetch file synced in later (compact_metric could not see it).
    timestamp = "1970-01-01T00:00:00Z",
    data = { [metric] = {} },
  }
end

---@internal
---Copy the bytes of a broken archive beside it (`lib.nvim.fs.quarantine`: no earlier copy is overwritten).
---@param path string
---@return string? backup_path
---@return string? err
local function keep_aside(path)
  local found, quarantine = pcall(require, "lib.nvim.fs.quarantine")
  if not found then
    return nil, "lib.nvim.fs.quarantine is missing, update lib.nvim"
  end
  local file, open_err = io.open(path, "rb")
  if not file then
    return nil, tostring(open_err)
  end
  local content, read_err = file:read("*a")
  file:close()
  if not content then
    return nil, tostring(read_err)
  end
  local backup_path, ok, err = quarantine(path, content)
  if not ok then
    return nil, tostring(err)
  end
  return backup_path
end

---@internal
---Load the archive file for repo/metric, or a fresh skeleton shaped like a
---raw API response so it merges into the same code path as any other fetch.
---
---The archive is the only remaining copy of every day older than
---`cutoff_days` (compact_metric deletes the raw fetch files that produced
---it once archived), so a missing file and a corrupt one must not collapse
---onto the same "start from empty" result (ERR-11): the caller archives
---from whatever it gets back and then overwrites this file with it, and an
---empty skeleton mistaken for "no archive yet" would silently erase every
---already-archived day on the very next save.
---@param dir string Metric directory (from storage.get_metric_dir)
---@param metric "clones"|"views"
---@return table archive
---@return string path
---@return string? err Set only when a file exists but could not be read/decoded
local function load_archive(dir, metric)
  local path = dir .. "/" .. ARCHIVE_FILENAME
  local uv = vim.uv or vim.loop

  local stat, stat_err, code = uv.fs_stat(path)
  if stat == nil then
    if code == "ENOENT" then
      return empty_archive(metric), path, nil
    end
    -- not "no archive yet": the caller would write a new one over it
    return empty_archive(metric), path, str_format("archive %s cannot be checked: %s", path, tostring(stat_err))
  end

  local parsed, read_err = require("lib.nvim.fs.json").read(path)
  if type(parsed) == "table" and type(parsed.data) == "table" and type(parsed.data[metric]) == "table" then
    return parsed, path, nil
  end
  -- A file that only could not be read now (locked, no permission) is not damaged: no copy of it.
  if tostring(read_err):find("^read failed") then
    return empty_archive(metric), path, str_format("archive %s cannot be read: %s", path, tostring(read_err))
  end

  -- File exists but is unreadable or malformed: its bytes are copied beside it, each broken
  -- version to a file of its own. The caller does not write over the archive either way.
  local backup_path, keep_err = keep_aside(path)
  local kept = backup_path and ("original kept at " .. backup_path) or ("no copy of it: " .. tostring(keep_err))

  return empty_archive(metric), path, str_format("archive %s unreadable or malformed: %s (%s)", path, tostring(read_err), kept)
end

---@internal
---Whether every day a raw fetch file holds is in the archive. The file's own fetch day says so as long as the clock was
---right and the record is whole; a file named by a clock that was behind holds later days, and one without a usable
---`timestamp` is skipped by analytics, so its days were never folded in.
---@param path string
---@param metric "clones"|"views"
---@param archived table<string, any> archived days
---@return boolean
local function is_archived(path, metric, archived)
  local record = require("lib.nvim.fs.json").read(path)
  if type(record) ~= "table" then
    return false
  end
  local items = type(record.data) == "table" and record.data[metric] or nil
  for _, item in ipairs(type(items) == "table" and items or {}) do
    local date = type(item) == "table" and type(item.timestamp) == "string" and date_of(item.timestamp) or ""
    if date ~= "" and not archived[date] then
      return false
    end
  end
  return true
end

---Compact one repo/metric pair. Only meaningful for "clones"/"views" --
---these are the only metrics analytics.lua aggregates across the full
---history rather than reading just the latest file.
---@param repo string Repository identifier
---@param metric "clones"|"views" Metric type
---@param opts? { cutoff_days?: integer, dry_run?: boolean }
---@return GHStats.RetentionResult, string?
function M.compact_metric(repo, metric, opts)
  opts = opts or {}
  local cutoff_days = math.max(opts.cutoff_days or 15, 14)
  local dry_run = opts.dry_run == true
  local cutoff = cutoff_date(cutoff_days)

  -- Files are deleted below by what the disk lists, so the days must come from the disk too: the read memo does not
  -- know what a sync tool, another machine or another Neovim put there since it was filled, and such a file would be
  -- deleted without its days ever reaching the archive.
  storage.invalidate(repo, metric)
  -- And listed first, read second: a file that arrives in between is read (or not) but never deleted unread.
  local files, list_err = storage.list_metric_files(repo, metric)
  if list_err then
    return { archived = 0, deleted = 0, freed_bytes = 0 }, list_err
  end

  local stats, err = analytics.query_metric({ repo = repo, metric = metric, time_range = "all" })
  if not stats then
    return { archived = 0, deleted = 0, freed_bytes = 0 }, err
  end

  local dir = storage.get_metric_dir(repo, metric)
  local archive, archive_path, archive_err = load_archive(dir, metric)
  if archive_err then
    -- Refuse to compact (and therefore to delete any raw fetch file) while
    -- the archive is unreadable: proceeding from the empty skeleton would
    -- overwrite the backed-up original with it on the very next save.
    return { archived = 0, deleted = 0, freed_bytes = 0 }, archive_err
  end

  -- Index what's already archived so re-runs don't duplicate entries.
  local archived_dates = {}
  for _, item in ipairs(archive.data[metric]) do
    archived_dates[date_of(item.timestamp)] = item
  end

  local newly_archived, corrected = 0, 0
  for date, day_stats in pairs(stats.daily_breakdown) do
    local item = date <= cutoff and archived_dates[date] or nil
    if item then
      -- Archived already, and a file synced in later knows more: the last fetch before the archiving saw an
      -- unfinished day, another machine fetched the finished one. A day's numbers only grow until it is complete,
      -- so the larger one is right, and that file is deleted below.
      if day_stats.count > (tonumber(item.count) or 0) then
        item.count, item.uniques = day_stats.count, day_stats.uniques
        corrected = corrected + 1
      end
    elseif date <= cutoff then
      local entry = { timestamp = date .. "T00:00:00Z", count = day_stats.count, uniques = day_stats.uniques }
      table.insert(archive.data[metric], entry)
      archived_dates[date] = entry
      newly_archived = newly_archived + 1
    end
  end

  if newly_archived + corrected > 0 and not dry_run then
    table.sort(archive.data[metric], function(a, b)
      return a.timestamp < b.timestamp
    end)
    -- Written straight through fs.json rather than storage.write_metric (the
    -- archive is not a fetch record), so the storage read memo has to be
    -- dropped explicitly here -- otherwise a compaction that archived days
    -- without deleting any file yet would leave readers on the pre-archive
    -- view.
    storage.invalidate(repo, metric)

    local ok, write_err = require("lib.nvim.fs.json").write(archive_path, archive)
    if not ok then
      return { archived = 0, deleted = 0, freed_bytes = 0 }, write_err
    end
  end

  -- Delete raw fetch files whose own fetch day is <= cutoff: every date such
  -- a file could contain is <= its own fetch day (the API's window looks
  -- backward, never forward), so all of it is already folded in above.
  -- Checked per file all the same (is_archived): a deleted day is gone for good.
  local deleted, freed = 0, 0
  for _, file in ipairs(files) do
    if file.date <= cutoff and is_archived(file.path, metric, archived_dates) then
      if dry_run then
        deleted = deleted + 1
        freed = freed + file.size
      else
        local ok = storage.delete_metric_file(file.path)
        if ok then
          deleted = deleted + 1
          freed = freed + file.size
        end
      end
    end
  end

  return { archived = newly_archived, deleted = deleted, freed_bytes = freed }, nil
end

---Take the referrers/paths snapshots into the history, then prune those older
---than `prune_days`, always keeping the single most recent file. A snapshot or
---history file that cannot be read means that nothing is deleted.
---@param repo string Repository identifier
---@param metric "referrers"|"paths" Metric type
---@param opts? { prune_days?: integer, dry_run?: boolean }
---@return GHStats.RetentionResult, string?
function M.prune_metric(repo, metric, opts)
  opts = opts or {}
  local prune_days = opts.prune_days or 15
  local dry_run = opts.dry_run == true
  local cutoff = cutoff_date(prune_days)

  local files, err = storage.list_metric_files(repo, metric)
  if err then
    return { archived = 0, deleted = 0, freed_bytes = 0 }, err
  end
  if #files == 0 then
    return { archived = 0, deleted = 0, freed_bytes = 0 }, nil
  end

  local taken = nil
  if not dry_run then
    local fold_err
    taken, fold_err = require("github_stats.popular_history").fold(repo, metric, files)
    if not taken then
      return { archived = 0, deleted = 0, freed_bytes = 0 }, fold_err
    end
  end

  table.sort(files, function(a, b)
    return a.name < b.name
  end)
  local newest = files[#files]

  local deleted, freed = 0, 0
  for i = 1, #files - 1 do
    local file = files[i]
    if file.date <= cutoff and file.path ~= newest.path and (dry_run or (taken and taken[file.path])) then
      if dry_run then
        deleted = deleted + 1
        freed = freed + file.size
      else
        local ok = storage.delete_metric_file(file.path)
        if ok then
          deleted = deleted + 1
          freed = freed + file.size
        end
      end
    end
  end

  return { archived = 0, deleted = deleted, freed_bytes = freed }, nil
end

---@return GHStats.RetentionSummary
local function empty_summary()
  return { archived = 0, compacted_deleted = 0, pruned_deleted = 0, freed_bytes = 0, errors = {} }
end

---One unit of retention work: a repository's metric, compacted or pruned.
---@param summary GHStats.RetentionSummary
---@param repo string
---@param metric string
---@param opts table
local function run_job(summary, repo, metric, opts)
  if metric == "clones" or metric == "views" then
    local result, err = M.compact_metric(repo, metric, opts)
    if err then
      summary.errors[repo .. "/" .. metric] = err
    else
      summary.archived = summary.archived + result.archived
      summary.compacted_deleted = summary.compacted_deleted + result.deleted
      summary.freed_bytes = summary.freed_bytes + result.freed_bytes
    end
  else
    local result, err = M.prune_metric(repo, metric, opts)
    if err then
      summary.errors[repo .. "/" .. metric] = err
    else
      summary.pruned_deleted = summary.pruned_deleted + result.deleted
      summary.freed_bytes = summary.freed_bytes + result.freed_bytes
    end
  end
end

---@return { [1]: string, [2]: string }[]
local function all_jobs()
  local jobs = {}
  for _, repo in ipairs(config.get_repos()) do
    for _, metric in ipairs({ "clones", "views", "referrers", "paths" }) do
      jobs[#jobs + 1] = { repo, metric }
    end
  end
  return jobs
end

---Run compaction (clones/views) and pruning (referrers/paths) across all
---configured repositories.
---@param opts? { cutoff_days?: integer, prune_days?: integer, dry_run?: boolean }
---@return GHStats.RetentionSummary
function M.run_all(opts)
  opts = opts or {}
  local summary = empty_summary()
  for _, job in ipairs(all_jobs()) do
    run_job(summary, job[1], job[2], opts)
  end
  return summary
end

---`run_all`, one repository metric per event-loop turn: a whole run took ~1.1 s in the
---editor thread, this keeps each turn to a fraction of that. `on_done` gets the summary.
---@param opts? { cutoff_days?: integer, prune_days?: integer, dry_run?: boolean }
---@param on_done fun(summary: GHStats.RetentionSummary)
function M.run_all_sliced(opts, on_done)
  opts = opts or {}
  local summary = empty_summary()
  local jobs = all_jobs()
  local i = 0
  local function step()
    i = i + 1
    local job = jobs[i]
    if not job then
      on_done(summary)
      return
    end
    -- a job that throws is an error of its repository, not the end of every later run
    local ok, err = pcall(run_job, summary, job[1], job[2], opts)
    if not ok then
      summary.errors[job[1] .. "/" .. job[2]] = tostring(err)
    end
    vim.schedule(step)
  end
  vim.schedule(step)
end

---@internal
---Path to the timestamp file tracking when retention last ran, so
---maybe_run_all can rate-limit itself independently of fetch_interval_hours.
---
---`config.get_config_dir()` directly, not `get_storage_root() .. "/../..."`.
---The latter embeds a literal `..` in the string handed to
---`lib.nvim.fs.json`'s mkdir/write/rename calls, which relies on every
---layer between here and the syscall resolving it identically -- true on
---this plugin's own dev machine, false on at least one CI runner, where
---the file silently never appeared (read: 0) and every downstream
---assertion about 24h rate-limiting failed with it. `get_config_dir()`
---is the same directory with no traversal to resolve.
---@return string
local function get_last_run_path()
  return config.get_config_dir() .. "/last_retention.json"
end

---@internal
---@return number?
local function load_last_run()
  local data = require("lib.nvim.fs.json").read(get_last_run_path())
  local timestamp = type(data) == "table" and data.timestamp
  -- No number, or a stamp from the future (the clock was set back): as if it never ran.
  return type(timestamp) == "number" and timestamp <= os.time() and timestamp or nil
end

---@internal
---@param ts number
local function save_last_run(ts)
  require("lib.nvim.fs.json").write(get_last_run_path(), { timestamp = ts })
end

---Run retention at most once per 24h, driven opportunistically from the
---fetch cycle so it needs no timer of its own. No-op when
---`retention.enabled` is false.
---@return GHStats.RetentionSummary?
function M.maybe_run_all()
  local cfg = config.get_retention()
  if not cfg.enabled then
    return nil
  end

  local last_run = load_last_run()
  local now = os.time()
  if last_run and (now - last_run) < 24 * 3600 then
    return nil
  end

  local summary = M.run_all({ cutoff_days = cfg.cutoff_days, prune_days = cfg.prune_days })
  save_last_run(now)
  return summary
end

---True while a sliced run is under way: a second call must not start another one.
local running = false

---`maybe_run_all`, sliced (see `run_all_sliced`): `on_done` gets the summary, or nil when
---retention is off or ran within 24h. The 24h mark is saved when the run is done.
---@param on_done fun(summary: GHStats.RetentionSummary|nil)
function M.maybe_run_all_async(on_done)
  local cfg = config.get_retention()
  if running or not cfg.enabled then
    on_done(nil)
    return
  end
  local last_run = load_last_run()
  local now = os.time()
  if last_run and (now - last_run) < 24 * 3600 then
    on_done(nil)
    return
  end
  running = true
  M.run_all_sliced({ cutoff_days = cfg.cutoff_days, prune_days = cfg.prune_days }, function(summary)
    running = false
    save_last_run(now)
    on_done(summary)
  end)
end

---Format a byte count for user-facing messages.
---@param bytes integer
---@return string
function M.format_bytes(bytes)
  if bytes >= 1024 * 1024 then
    return str_format("%.2f MB", bytes / (1024 * 1024))
  elseif bytes >= 1024 then
    return str_format("%.1f KB", bytes / 1024)
  end
  return str_format("%d B", bytes)
end

return M
