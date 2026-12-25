---@module 'github_stats.storage'
---@brief Data persistence layer for GitHub Stats
---@description
--- Handles reading/writing of metric data to filesystem.
--- Uses JSON files organized by repo/metric/timestamp.
--- Provides atomic writes and safe error handling.

local config = require("github_stats.config")
local slice = require("github_stats.slice")

local M = {}

local fn = vim.fn
local fs = vim.fs
local loop = vim.uv or vim.loop
local str_format = string.format

---@internal
---Sanitize repository name for filesystem
---@description
--- `repo` is user-controlled (the `repos` list in config.json/setup()) and
--- partly remote-controlled (`full_name` from the GitHub API via
--- `watch_users`). "/" is flattened to "_" first, preserving the
--- "owner_repo" directory naming every existing store already uses; what is
--- left is then whitelisted to a safe charset rather than blacklisted
--- (SEC-42) -- a blacklist of just "/" let backslashes, control characters,
--- a leading "~" or a drive-letter prefix straight through, and on Windows a
--- backslash is as much a path separator as "/" is. Once every separator is
--- gone the result is a single flat path component, so an embedded ".." is
--- inert -- except when the *whole* sanitized name collapses to "." or
--- ".." (e.g. repo == ".."), which is guarded separately.
---
--- Every disallowed byte is percent-encoded (`%XX`, its own hex value)
--- rather than collapsed onto a single shared replacement character.
--- A blanket "replace with _" whitelist is many-to-one: two
--- distinct, individually valid "owner/repo" strings that differ only in
--- *which* disallowed character they contain -- e.g. "a/b:c" and "a/b_c" --
--- both sanitize to "a_b_c" and silently share one storage directory,
--- commingling (and, via retention's os.remove, destructively overwriting)
--- one repo's history with the other's. Percent-encoding is injective: "%"
--- itself is not in the whitelist charset, so every literal "%" in `repo` is
--- itself encoded to "%25" and can therefore never be mistaken for the start
--- of an escape triplet, which is what lets a left-to-right scan recover the
--- original bytes uniquely. "/" keeps its own literal "_" substitution (not
--- percent-encoded) purely for the readable "owner_repo" directory name.
---@param repo string Repository in "owner/repo" format
---@return string # Sanitized name (owner_repo)
local function sanitize_repo_name(repo)
  local safe = repo:gsub("/", "_"):gsub("[^%w%-%._]", function(c)
    return str_format("%%%02X", c:byte())
  end)

  if safe == "" or safe == "." or safe == ".." then
    safe = "_"
  end

  return safe
end

---Directory / file stem a repository is stored under (`owner_repo`, percent-
---encoded where needed). Public so that `github_stats.digest` names its files
---by the same rule instead of a second one.
---@param repo string Repository in "owner/repo" format
---@return string
function M.sanitize_repo_name(repo)
  return sanitize_repo_name(repo)
end

---@internal
---Get metric directory path
---@param repo string Repository identifier
---@param metric string Metric type
---@return string
local function get_metric_dir(repo, metric)
  -- config.get_storage_root() already resolves to `<config_dir>/data` (or
  -- whatever `opts.data_dir` overrode it to). Joining a second "data" here
  -- put every metric directory at `<data_dir>/data/<repo>/<metric>` -- one
  -- level deeper than the docs describe (`data/<user_repo>/<metric>/`) and
  -- than fetcher.lua / retention.lua assume when they climb `../` out of the
  -- storage root for their tracking files. The storage root owns that
  -- segment; this function must not add it again.
  local root = config.get_storage_root()
  local repo_safe = sanitize_repo_name(repo)
  return fs.joinpath(root, repo_safe, metric)
end

---Get metric directory path (public wrapper, used by github_stats.retention
---to place its per-repo/metric archive file next to the raw fetch files)
---@param repo string Repository identifier
---@param metric string Metric type
---@return string
function M.get_metric_dir(repo, metric)
  return get_metric_dir(repo, metric)
end

---@internal
---Memoized results of read_metric_history, keyed by metric directory.
---@description
--- Every dashboard render queried each repository twice (clones and views,
--- plus a third for the trend), and every one of those queries listed the
--- metric directory and read and JSON-decoded every file in it. A single `j`
--- therefore cost the full stored history of every configured repository;
--- RENDER_DEBOUNCE_MS capped how often that happened, not what it cost.
---
--- Keyed by directory rather than by repo/metric so that pointing the plugin
--- at a different data directory (config.init with another config_dir, which
--- is exactly what the specs do) cannot serve entries belonging to the
--- previous one.
---
--- Deliberately no TTL. A time limit would be a fourth, invisible answer to
--- "how current is this data?", next to the fetch interval, retention, and
--- dashboard auto-refresh. Invalidation is explicit instead, from the three
--- places that can actually change what is on disk: a write, a delete, and
--- the manual refresh key.
---@type table<string, GHStats.StoredMetricData[]>
local history_cache = {}

---@internal
---The reads of `read_metric_history` under way, by metric directory. A read inside a `slice` job stops between two
---files, and what is on disk may change meanwhile. `M.invalidate` removes the entry, which tells the read that
---what it has collected is no longer one state of the directory.
---@type table<string, table>
local reading = {}

---Drop memoized history so the next read goes back to disk.
---@description
--- Called with no arguments after a delete or from the dashboard's manual
--- refresh, which is what makes `r` mean something `j` does not: it is the
--- documented "re-read from disk" action.
---@param repo? string Repository identifier; omit to clear every entry
---@param metric? string Metric type; required when repo is given
---@return nil
function M.invalidate(repo, metric)
  if repo and metric then
    local dir = get_metric_dir(repo, metric)
    history_cache[dir] = nil
    reading[dir] = nil
    return
  end

  history_cache = {}
  reading = {}
end

---@internal
---Generate timestamp-based filename
---@return string # ISO 8601 filename-safe format
local function generate_filename()
  return os.date("!%Y-%m-%dT%H-%M-%S") .. ".json"
end

---Write metric data atomically. Delegates the encode+atomic-write to
---lib.nvim.fs.json.write (which also creates parent directories).
---@param repo string Repository identifier
---@param metric string Metric type
---@param data table API response data
---@return boolean, string? # Success flag, error message
function M.write_metric(repo, metric, data)
  local dir = get_metric_dir(repo, metric)
  local filename = generate_filename()
  local filepath = fs.joinpath(dir, filename)

  -- Prepare storage structure
  local storage_data = {
    timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    data = data,
  }

  local ok, err = require("lib.nvim.fs.json").write(filepath, storage_data)

  if ok then
    M.invalidate(repo, metric)
  end

  return ok, err
end

---@internal
---How many names back the folder of a record belongs (`github_stats.repo_manifest`); no entry: the repository's own.
---Beside the records and not in them: a record's timestamp is shown and compared as the date it is, and nothing of
---this can get into a file.
---@type table<table, integer>
local name_level = setmetatable({}, { __mode = "k" })

---Whether record `a` counts as newer than `b`: the order of `read_metric_history`, and who wins a day.
---@description
--- Every record of an earlier name is older than any own one, the own archive included: nothing below that name is
--- ever tidied up, and an unfinished day in a fetch file there would hide the finished one for good. Otherwise the
--- timestamp decides.
---@param a GHStats.StoredMetricData
---@param b GHStats.StoredMetricData
---@return boolean
function M.is_newer(a, b)
  local a_level, b_level = name_level[a] or 0, name_level[b] or 0
  if a_level ~= b_level then
    return a_level < b_level
  end
  local a_ts = type(a.timestamp) == "string" and a.timestamp or ""
  local b_ts = type(b.timestamp) == "string" and b.timestamp or ""
  return a_ts > b_ts
end

---@internal
---List, read and sort the files of one metric directory, together with those of the folders the repository's history
---began in under an earlier name (`github_stats.repo_manifest`). Those are only ever read here: whoever writes, archives
---or deletes works on `dir` alone.
---@param dir string Metric directory
---@param before string[] Metric directories of the earlier names
---@param between_files fun() Called before each file
---@return GHStats.StoredMetricData[] results
---@return string? err
---@return boolean complete # The directory was read without a dropped file (what may be cached)
local function read_dir(dir, before, between_files)
  local paths, level = {}, {}
  for i, d in ipairs(vim.list_extend({ dir }, before)) do
    local stat = loop.fs_stat(d)
    if stat and stat.type == "directory" then
      local scan_ok, names = pcall(fn.readdir, d)
      if not scan_ok then
        return {}, str_format("Failed to read directory: %s", names), false
      end
      for _, name in ipairs(names) do
        paths[#paths + 1] = fs.joinpath(d, name)
        level[#paths] = i - 1
      end
    elseif i == 1 and #before == 0 then
      return {}, nil, false
    end
  end

  -- Read and parse each file. A file that fails to read/decode is dropped
  -- from `results` rather than aborting the whole scan (one truncated fetch
  -- file must not hide every other, readable one) -- but that drop is
  -- tracked and surfaced as `err` below rather than silently collapsing
  -- onto the same "nothing here" that an empty-but-intact directory
  -- returns (ERR-11): every caller branches on `err`, so a partially
  -- unreadable directory must not look like a complete, if small, one.
  local json = require("lib.nvim.fs.json")
  local results = {}
  local unreadable = {}
  for i, filepath in ipairs(paths) do
    local file = fs.basename(filepath)
    if file:match("%.json$") and not file:match("%.tmp$") then
      between_files()
      local parsed, read_err = json.read(filepath)
      if type(parsed) == "table" then
        -- The archive counts as older than every fetch: the newest record wins per day, and one written before this
        -- rule is stamped with its creation time, which would hide a finished day in a fetch file synced in later.
        if file == "_archive.json" then
          parsed.timestamp = "1970-01-01T00:00:00Z"
        end
        name_level[parsed] = level[i] > 0 and level[i] or nil
        table.insert(results, parsed)
      else
        table.insert(unreadable, str_format("%s (%s)", file, tostring(read_err)))
      end
    end
  end

  -- Sort by timestamp (oldest first). A record that decoded as *some* table
  -- is still untrusted (SEC-33): a hand edit or truncated write can produce
  -- one with a missing or non-string `timestamp`, and comparing that against
  -- a real ISO string raises "attempt to compare ... with string" -- taking
  -- every other, well-formed record in the directory down with it. Treat a
  -- non-string timestamp as sorting first rather than crashing; analytics'
  -- own record-level validation drops it from aggregation regardless of
  -- where it lands here.
  table.sort(results, function(a, b)
    return M.is_newer(b, a)
  end)

  if #unreadable > 0 then
    -- Not cached: caching a partial view would keep hiding the dropped
    -- files' data even after a fix (a re-fetch overwriting a bad file, a
    -- hand repair) removed the problem.
    return results,
      str_format("%d of %d file(s) unreadable: %s", #unreadable, #results + #unreadable, table.concat(unreadable, ", ")),
      false
  end

  return results, nil, true
end

---Read all metric files for a repository
---
---Inside a `github_stats.slice` job the read gives the editor thread back between two files.
---@param repo string Repository identifier
---@param metric string Metric type
---@return GHStats.StoredMetricData[], string? # Array of stored data, error message
function M.read_metric_history(repo, metric)
  local dir = get_metric_dir(repo, metric)

  local cached = history_cache[dir]
  if cached then
    -- Shallow copy: the records themselves are shared (copying them would
    -- cost as much as the decode this avoids), but the list is not, so a
    -- caller inserting or removing entries cannot corrupt the next reader's
    -- view. Treat the records as read-only.
    return vim.list_slice(cached), nil
  end

  local before = {}
  local ok_names, names = pcall(function()
    return require("github_stats.repo_manifest").previous_names(repo)
  end)
  for _, name in ipairs(ok_names and names or {}) do
    before[#before + 1] = get_metric_dir(name, metric)
  end

  local token = {}
  reading[dir] = token
  local results, err, complete = read_dir(dir, before, slice.checkpoint)
  if reading[dir] ~= token then
    -- Another caller read the directory while this read had stopped, and nothing changed since.
    if history_cache[dir] then
      return vim.list_slice(history_cache[dir]), nil
    end
    -- Or it changed: what was collected may lack a new file or name a deleted one. Once more, in one go; the
    -- files are in the system's cache by now.
    results, err, complete = read_dir(dir, before, function() end)
  end
  reading[dir] = nil
  if complete then
    history_cache[dir] = results
  end

  return vim.list_slice(results), err
end

---List raw metric files for a repository without parsing their JSON content
---(the filename already encodes the fetch date via generate_filename's ISO
---format, so github_stats.retention can decide what's old enough to
---archive/delete from a directory listing alone -- reading and decoding
---every file would be needlessly slow across thousands of them).
---@param repo string Repository identifier
---@param metric string Metric type
---@return GHStats.MetricFileInfo[], string? # Array of file info, error message
function M.list_metric_files(repo, metric)
  local dir = get_metric_dir(repo, metric)

  local stat = loop.fs_stat(dir)
  if not stat or stat.type ~= "directory" then
    return {}, nil
  end

  local scan_ok, files = pcall(fn.readdir, dir)
  if not scan_ok then
    return {}, str_format("Failed to read directory: %s", files)
  end

  local results = {}
  for _, file in ipairs(files) do
    local date = file:match("^(%d%d%d%d%-%d%d%-%d%d)T.*%.json$")
    if date then
      local filepath = fs.joinpath(dir, file)
      local fstat = loop.fs_stat(filepath)
      table.insert(results, {
        path = filepath,
        name = file,
        date = date,
        size = fstat and fstat.size or 0,
      })
    end
  end

  return results, nil
end

---Whether anything is stored for `repo`: some metric directory holds at least one entry (a raw
---fetch file, or the archive retention folded old days into). One directory scan per metric,
---no file is read. `fetcher.fetch_all` uses it to tell a repository that was just added to the
---list from one that merely is not due yet.
---@param repo string Repository identifier
---@return boolean
function M.has_data(repo)
  local root = fs.joinpath(config.get_storage_root(), sanitize_repo_name(repo))
  local handle = loop.fs_scandir(root)
  if not handle then
    return false
  end
  while true do
    local name, kind = loop.fs_scandir_next(handle)
    if not name then
      return false
    end
    if kind == "directory" then
      local sub = loop.fs_scandir(fs.joinpath(root, name))
      if sub and loop.fs_scandir_next(sub) then
        return true
      end
    end
  end
end

---Permanently delete a raw metric file. Not a `lib.nvim.fs.trash` call on
---purpose: retention can touch thousands of files in one pass, and a
---per-file OS-trash round trip (a subprocess on Windows/macOS) would be far
---too slow at that scale -- by the time this runs, the file's data has
---already been folded into the archive (clones/views) or was never read by
---anything (referrers/paths), so there is nothing left to lose.
---@param filepath string Absolute path to the file
---@return boolean, string? # Success flag, error message
function M.delete_metric_file(filepath)
  local ok, err = os.remove(filepath)
  if not ok then
    return false, tostring(err)
  end

  -- Only the path is known here, not which repo/metric it belonged to, and
  -- deletes come from retention runs -- rare enough that clearing everything
  -- is cheaper than teaching this function to parse a path back into a key.
  M.invalidate()

  return true, nil
end

return M
