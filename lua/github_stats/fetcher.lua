---@module 'github_stats.fetcher'
---@brief Orchestrates fetching from multiple repositories
---@description
--- Coordinates parallel fetching of all metrics for configured repositories.
--- Manages fetch intervals and provides both automatic and manual fetch triggers.
---
--- A full fetch is four API calls per repository, so over a dozen-plus
--- repositories on a slow link it can run for a while with nothing to show for
--- it. `lib.nvim.progress` (optional dependency) reports it live — but only for
--- manual fetches: a silent background cycle stays silent, matching the existing
--- `background` convention below.

local config = require("github_stats.config")
local api = require("github_stats.api")
local storage = require("github_stats.storage")
local json = require("lib.nvim.fs.json")
local with_lock = require("lib.nvim.fs.with_lock")

local M = {}

local str_format = string.format

local ok_progress, progress_mod = pcall(require, "lib.nvim.progress")

---@internal
---Starts a progress handle, or returns nil when lib.nvim isn't installed.
---@param total integer Number of repositories being fetched
---@return table|nil
local function new_progress(total)
  if not ok_progress then
    return nil
  end
  local cfg = config.get()
  local handle = progress_mod.create({
    title = "[github-stats]",
    style = (cfg and cfg.progress_style) or "auto",
  })
  handle:update({ text = str_format("fetching %d repositories", total), current = 0, total = total })
  return handle
end

---Store for detailed error information (accessible via debug command)
---@type GHStats.FetchSummary?
M.last_fetch_summary = nil

---@internal
---Get path to last_fetch tracking file
---
---`config.get_config_dir()` directly, not `get_storage_root() .. "/../..."`.
---The latter embeds a literal `..` in the string handed to
---`lib.nvim.fs.json`'s mkdir/write/rename calls (the same construction
---`github_stats.retention` had, and the same fix): resolving it correctly
---depends on every layer between here and the syscall agreeing, which held
---on this plugin's dev machine and did not on at least one CI runner.
---`get_config_dir()` names the same directory with no traversal to resolve.
---@return string
local function get_last_fetch_file()
  return config.get_config_dir() .. "/last_fetch.json"
end

---One repository whose last fetch had an error.
---@class GHStats.FailedFetch
---@field at number Unix timestamp of the start of its last attempt
---@field tries integer Failed attempts in a row

---@class GHStats.FetchState
---@field timestamp number|nil Unix timestamp of the last full fetch; nil: none yet (also for a file without a number in it)
---@field failed table<string, GHStats.FailedFetch>

---Wait before the first retry of a failed repository; doubled per further failure, at most the fetch interval. A little
---under an hour, so that the hourly background cycle finds it due instead of missing it by a second.
local RETRY_BASE_S = 55 * 60

---@internal
---Load last_fetch.json. A file from before `failed` existed is one without failures; an entry that is not one is left out.
---@return GHStats.FetchState
local function load_state()
  local data = json.read(get_last_fetch_file())
  data = type(data) == "table" and data or {}
  local state = { timestamp = type(data.timestamp) == "number" and data.timestamp or nil, failed = {} }
  for repo, entry in pairs(type(data.failed) == "table" and data.failed or {}) do
    if
      type(repo) == "string"
      and type(entry) == "table"
      and type(entry.at) == "number"
      and type(entry.tries) == "number"
      and entry.tries >= 1
    then
      state.failed[repo] = { at = entry.at, tries = entry.tries }
    end
  end
  return state
end

---@internal
---Read last_fetch.json, let `change` edit it, write it back; under a lock, because every open Neovim (and the CLI) writes
---this file, and each must keep what the others noted meanwhile.
---@param change fun(state: GHStats.FetchState): boolean changed
---@return boolean locked false: another process held the file, nothing was read or written
local function update_state(change)
  local file = get_last_fetch_file()
  local locked = with_lock(file, function()
    local state = load_state()
    if change(state) then
      -- An empty table would be written as a JSON list: left out, the file then looks as it always did.
      json.write(file, { timestamp = state.timestamp, failed = next(state.failed) and state.failed or nil })
    end
    return true
  end, { wait_ms = 500 })
  return locked == true
end

---@internal
---Whether a failed repository has waited long enough: 55 minutes, then twice as long after every further failure, up to
---the fetch interval. So one that always fails (deleted, no push access) soon costs no more than the regular fetch.
---@param entry GHStats.FailedFetch
---@param now number
---@return boolean
local function retry_due(entry, now)
  local cfg = config.get()
  local interval_s = (cfg and cfg.fetch_interval_hours or 24) * 3600
  local wait = math.min(RETRY_BASE_S * 2 ^ (math.min(entry.tries, 16) - 1), interval_s)
  local elapsed = now - entry.at
  -- From the future (the clock was wrong): due, as for the full fetch.
  return elapsed < 0 or elapsed >= wait
end

---@internal
---Take the failed repositories that are due, and note the attempt before it starts: a second Neovim whose cycle runs at
---the same time then finds them not due and does not fetch them as well.
---@param repos string[]
---@param now number
---@return string[]
local function claim_retries(repos, now)
  local claimed = {}
  update_state(function(state)
    for _, repo in ipairs(repos) do
      local entry = state.failed[repo]
      if entry and retry_due(entry, now) then
        state.failed[repo] = { at = now, tries = entry.tries + 1 }
        claimed[#claimed + 1] = repo
      end
    end
    return #claimed > 0
  end)
  return claimed
end

---@internal
---Note how a fetch went, per repository.
---@param outcome table<string, boolean> repository -> everything arrived
---@param started number When the fetch started
---@param claimed table<string, boolean> Repositories whose attempt `claim_retries` has noted already
---@param full boolean A full fetch: it moves the interval, and only its own failures stay noted
local function save_outcome(outcome, started, claimed, full)
  local function change(state)
    local changed = full
    local old = state.failed
    if full then
      state.timestamp, state.failed = os.time(), {}
    end
    for repo, ok in pairs(outcome) do
      if not ok and not claimed[repo] then
        state.failed[repo] = { at = started, tries = (old[repo] and old[repo].tries or 0) + 1 }
        changed = true
      elseif ok and state.failed[repo] then
        state.failed[repo] = nil
        changed = true
      end
    end
    return changed
  end
  if not update_state(change) and full then
    -- The interval must be noted even when the lock cannot be had (a read-only or stuck lock file): without it every
    -- cycle would fetch everything again.
    local state = load_state()
    change(state)
    json.write(get_last_fetch_file(), { timestamp = state.timestamp, failed = next(state.failed) and state.failed or nil })
  end
end

---The statuses that say something about the one repository asked for: renamed, no push access, gone, blocked.
---Everything else may hit every repository alike and pass: no response, a rate limit, 5xx, an answer without data. So may
---401: a token that expired or was mistyped is replaced, and then everything is to be fetched at once.
---@type table<integer, boolean>
local ABOUT_THE_REPOSITORY = { [301] = true, [307] = true, [308] = true, [403] = true, [404] = true, [410] = true, [451] = true }

---@internal
---@param answer GHStats.ApiAnswer|nil
---@return boolean
local function about_the_repository(answer)
  return answer ~= nil and ABOUT_THE_REPOSITORY[answer.status or 0] == true and not answer.rate_limited
end

---@internal
---Check if fetch interval has elapsed
---@return boolean # True if enough time has passed
local function should_fetch()
  local cfg = config.get()
  if not cfg then
    return false
  end

  local last_fetch = load_state().timestamp
  if not last_fetch then
    return true -- Never fetched before
  end

  local now = os.time()
  local interval_seconds = cfg.fetch_interval_hours * 3600
  local elapsed = now - last_fetch

  -- A stamp from the future (the clock was wrong and has been set back) says nothing: due, not "never again".
  return elapsed < 0 or elapsed >= interval_seconds
end

---Whether a fetch without `force` would run now. `:GithubStats fetch` asks
---before a fetch is skipped instead of telling the user to retype it with
---`force` (UI-05). The second result says how long ago the last fetch was and
---what the interval is, both in hours; `nil` when nothing was fetched yet.
---@return boolean due
---@return { since_hours: number, interval_hours: number }|nil info
function M.fetch_due()
  local due = should_fetch()
  local cfg = config.get()
  local last = load_state().timestamp
  if not cfg or not last then
    return due, nil
  end
  return due, { since_hours = (os.time() - last) / 3600, interval_hours = cfg.fetch_interval_hours }
end

---@internal
---An empty completion summary for M.fetch_all's early-return paths below:
---nothing was fetched, but a passed `callback` must still be told the
---attempt is over rather than left waiting forever (ERR-03) -- distinct
---from M.last_fetch_summary, which stays untouched here since neither path
---is an actual fetch attempt.
---@return GHStats.FetchSummary
local function empty_summary()
  return { success = {}, errors = {}, timestamp = os.date("%Y-%m-%dT%H:%M:%S") }
end

---@internal
---Repositories named by `repo/metric` success entries, in first-seen order.
---Repository names contain one "/" themselves, so the metric is split off the
---last one.
---@param entries string[]
---@return string[]
local function repos_of(entries)
  local seen, repos = {}, {}
  for _, entry in ipairs(entries) do
    local repo = entry:match("^(.*)/[^/]+$")
    if repo and not seen[repo] then
      seen[repo] = true
      repos[#repos + 1] = repo
    end
  end
  return repos
end

---@internal
---Repositories fetch_all keeps in flight at once (`max_parallel_fetches`,
---default 4). Anything that is not a positive number falls back to the
---default rather than disabling the cap or stalling the queue.
---@return integer
local function max_parallel_fetches()
  local cfg = config.get()
  local n = cfg and cfg.max_parallel_fetches
  if type(n) ~= "number" or n < 1 then
    return 4
  end
  return math.floor(n)
end

---Fetch all repositories and metrics
---@param force boolean Whether to bypass interval check
---@param callback? fun(summary: GHStats.FetchSummary) Optional completion callback
---@param opts? GHStats.FetchAllOpts When `background` is true, this is a
---  silent background cycle: the "starting fetch"/"no repos configured"/
---  "interval not elapsed" info notifications are suppressed, but the
---  "fetched N, M errors" notification still fires (still subject to
---  `notification_level`) so real problems aren't hidden. `on_settled` is
---  called once everything the fetch set off is done (see GHStats.FetchAllOpts).
function M.fetch_all(force, callback, opts)
  opts = opts or {}
  local background = opts.background == true
  local on_settled = opts.on_settled

  -- Remote mode: the data repository's workflow fetches, this machine never does (it would fetch twice and leave
  -- files in a clone nobody commits). Every way into a fetch -- the background cycle, the dashboard's refresh keys
  -- -- pulls the repository instead. `:GithubStats fetch` starts the workflow itself (usrcmds/fetch.lua).
  if require("github_stats.remote").active() then
    require("github_stats.remote").sync(function()
      local summary = empty_summary()
      if callback then
        callback(summary)
      end
      if on_settled then
        on_settled({ summary = summary })
      end
    end, background)
    return
  end

  ---@param summary GHStats.FetchSummary
  local function settle_empty(summary)
    if on_settled then
      on_settled({ summary = summary })
    end
  end

  local repos = config.get_repos()

  if #repos == 0 then
    if not background then
      config.notify("[github-stats] No repositories configured", "warn")
    end
    local summary = empty_summary()
    if callback then
      callback(summary)
    end
    settle_empty(summary)
    return
  end

  local cfg = config.get()
  local notify_fetch = cfg ~= nil and cfg.notify_fetch

  -- Inside the interval only two kinds of repository are fetched: one without any stored data (just added to the
  -- list, or found through `watch_users`), and one whose last fetch had an error and has waited long enough
  -- (`retry_due`; that also holds for one that never got any data). The rest waits for its interval. Such a partial
  -- fetch leaves the timestamp of last_fetch.json alone, so it never pushes the regular full fetch out by a day.
  local partial = false
  local started = os.time()
  ---@type table<string, boolean>
  local claimed = {}
  if not force and not should_fetch() then
    local failed = load_state().failed
    local fresh, due = {}, {}
    for _, repo in ipairs(repos) do
      if failed[repo] then
        if retry_due(failed[repo], started) then
          due[#due + 1] = repo
        end
      elseif not storage.has_data(repo) then
        fresh[#fresh + 1] = repo
      end
    end
    local retries = #due > 0 and claim_retries(due, started) or {}
    if #fresh == 0 and #retries == 0 then
      if notify_fetch == true and not background then
        config.notify("[github-stats] Fetch interval not elapsed (use 'force' to bypass)", "info")
      end
      local summary = empty_summary()
      if callback then
        callback(summary)
      end
      settle_empty(summary)
      return
    end
    for _, repo in ipairs(retries) do
      claimed[repo] = true
    end

    ---@param what string
    ---@param list string[]
    local function announce(what, list)
      if #list > 0 then
        config.notify(
          str_format(
            "[github-stats] %s repositor%s: %s",
            str_format(what, #list),
            #list == 1 and "y" or "ies",
            table.concat(list, ", ")
          ),
          "info"
        )
      end
    end
    -- Also in a background cycle: something new is being fetched, which is worth one line. A retry is not.
    announce("Fetching %d new", fresh)
    if not background then
      announce("Trying again %d failed", retries)
    end
    repos, partial = vim.list_extend(fresh, retries), true
  end

  if not partial and not background then
    config.notify(str_format("[github-stats] Starting fetch: %d repos, force=%s", #repos, tostring(force)), "info")
  end

  local all_success = {}
  local all_errors = {}

  -- Manual fetches only: a background cycle is meant to be invisible, and an
  -- indicator that appears on a timer the user didn't trigger is noise.
  local progress = (not background) and new_progress(#repos) or nil

  ---@param results ({ success: string[], errors: table<string, string>, refused: boolean|nil }|nil)[] per repository, in list order
  ---@param start_errors any[] per repository: what its fetch threw while starting
  local function finish(results, start_errors)
    ---@type table<string, boolean>
    local outcome = {}
    -- Whether every error is GitHub's clear answer about its repository; one doubtful error makes it an outage.
    local all_refused = true
    for i, repo in ipairs(repos) do
      local result = results[i]
      outcome[repo] = result ~= nil and next(result.errors) == nil and start_errors[i] == nil
      if not outcome[repo] and not (result and result.refused) then
        all_refused = false
      end
      if result then
        vim.list_extend(all_success, result.success)
        all_errors = vim.tbl_extend("force", all_errors, result.errors)
      end
      if start_errors[i] ~= nil then
        all_errors[repo] = str_format("fetch failed to start: %s", tostring(start_errors[i]))
      end
    end

    -- Save which repositories failed, and the fetch timestamp (not for a partial fetch: the interval of everything
    -- else is still running). Neither when a full fetch got nothing at all and the reason may be an outage (no network
    -- yet, right after the start of the machine): the next cycle tries everything again instead of waiting out a whole
    -- interval without data, and GitHub only keeps 14 days. When GitHub refused each repository by itself (404, 403),
    -- asking again at every start gets the same answer: each has failed on its own then, and waits as such.
    if partial or #all_success > 0 or all_refused then
      save_outcome(outcome, started, claimed, not partial)
    end

    -- Create summary (before retention: its callback may run at once and hands it on)
    local summary = {
      success = all_success,
      errors = all_errors,
      timestamp = os.date("%Y-%m-%dT%H:%M:%S"),
    }

    -- Opportunistically fold old clones/views days into the archive and
    -- prune stale referrers/paths snapshots. Internally rate-limited to
    -- once/24h (github_stats.retention.maybe_run_all), so this is cheap on
    -- every fetch that isn't the first one of the day.
    local retention = require("github_stats.retention")
    retention.maybe_run_all_async(function(retention_summary)
      if retention_summary and not background then
        local touched = retention_summary.compacted_deleted + retention_summary.pruned_deleted
        if touched > 0 then
          config.notify(
            str_format(
              "[github-stats] Retention: archived %d day(s), removed %d files (%s freed)",
              retention_summary.archived,
              touched,
              retention.format_bytes(retention_summary.freed_bytes)
            ),
            "info"
          )
        end
        if vim.tbl_count(retention_summary.errors) > 0 then
          config.notify(
            str_format(
              "[github-stats] Retention had %d error(s), see :GithubStats debug",
              vim.tbl_count(retention_summary.errors)
            ),
            "warn"
          )
        end
      end

      -- Publish the digest other programs read (github_stats.digest) for the
      -- repositories that got any data this cycle. Deferred and pcall-wrapped
      -- inside write_later: a digest problem must never fail or slow a fetch.
      -- After retention, which moves days into the archive the digest reads.
      -- A caller waiting for the end (the CLI, which exits afterwards) gets the
      -- digest written at once instead, and is told how it went.
      local with_data = repos_of(all_success)
      if not on_settled then
        require("github_stats.digest").write_later(with_data)
        return
      end
      ---@type GHStats.FetchSettled
      local settled = { summary = summary, retention = retention_summary }
      if #with_data > 0 then
        local ok, result = pcall(require("github_stats.digest").write, with_data, { skip_root = opts.skip_root == true })
        if ok then
          settled.digest = result
        else
          settled.digest_error = tostring(result)
        end
      end
      -- Scheduled: retention may answer at once, and on_settled comes after the callback below.
      vim.schedule(function()
        on_settled(settled)
      end)
    end)

    -- Store for debug access
    M.last_fetch_summary = summary

    -- Closed before the notifications below, so the indicator is gone by
    -- the time the summary appears rather than lingering behind it.
    if progress then
      progress:finish(str_format("fetched %d metrics", #all_success))
    end

    -- Notify user: error summary always fires (still gated by
    -- notification_level) even in background mode, so real problems
    -- surface; the plain success message is suppressed in the background.
    local error_count = vim.tbl_count(all_errors)
    if error_count > 0 then
      config.notify(str_format("[github-stats] Fetched %d metrics, %d errors", #all_success, error_count), "warn")
    elseif not background then
      config.notify(str_format("[github-stats] Successfully fetched %d metrics", #all_success), "info")
    end

    if callback then
      callback(summary)
    end
  end

  -- At most `max_parallel_fetches` repositories in flight; the rest wait and
  -- start as slots free up. Every repository is four curl spawns, and a spawn
  -- costs ~10-15 ms of synchronous process creation on Windows (far more when
  -- AV/EDR scans each one), so starting them all in one loop blocked the UI
  -- for the whole burst. Refills happen from completion callbacks, i.e. from
  -- the event loop, so the UI gets a turn between each batch of spawns.
  -- lib.nvim's map_limit runs the queue: a fetch that throws while starting
  -- (vim.system raises when a spawn fails) counts as that repository's error
  -- instead of stranding the rest of the list and the callback.
  local function fetch_one(repo, _, done)
    M.fetch_repo(repo, function(success, errors, refused)
      done({ success = success, errors = errors, refused = refused })
    end)
  end

  local on_progress = progress
    and function(count, total)
      progress:update({
        text = str_format("%d of %d repositories", count, total),
        current = count,
        total = total,
      })
    end

  require("lib.nvim.async").map_limit(repos, max_parallel_fetches(), fetch_one, finish, {
    on_progress = on_progress or nil,
  })
end

---Automatic fetch (respects interval)
function M.auto_fetch()
  M.fetch_all(false)
end

---Manual fetch with force option
---@param force boolean Whether to force fetch
function M.manual_fetch(force)
  M.fetch_all(force)
end

---Fetch all metrics for a single repository. Shared by fetch_all's
---per-repo loop above and the dashboard's single-repo force-refresh
---(github_stats.dashboard.actions).
---@param repo string Repository identifier
---@param callback fun(success: string[], errors: table<string, string>, refused: boolean|nil) `refused`: there are
---  errors, and each is a clear answer about this repository (404, 403 without a rate limit), not a sign of an outage
function M.fetch_repo(repo, callback)
  -- Remote mode: pull instead (see fetch_all).
  if require("github_stats.remote").active() then
    require("github_stats.remote").sync(function()
      callback({}, {})
    end)
    return
  end
  local metrics = { "clones", "views", "referrers", "paths" }
  local completed = 0
  local success = {}
  local errors = {}
  local refused = true

  local function check_complete()
    completed = completed + 1
    if completed == #metrics then
      -- Also for the dashboard's refresh of one repository: it is not tried again on its own then.
      if next(errors) == nil and load_state().failed[repo] then
        save_outcome({ [repo] = true }, 0, {}, false)
      end
      callback(success, errors, next(errors) ~= nil and refused)
    end
  end

  for _, metric in ipairs(metrics) do
    api.fetch_metric_async(repo, metric, function(data, err, answer)
      if err or not data then
        errors[repo .. "/" .. metric] = err
        refused = refused and about_the_repository(answer)
      else
        local save_ok, save_err = storage.write_metric(repo, metric, data)
        if save_ok then
          table.insert(success, repo .. "/" .. metric)
        else
          errors[repo .. "/" .. metric] = save_err or "Unknown storage error"
          refused = false
        end
      end
      check_complete()
    end)
  end
end

return M
