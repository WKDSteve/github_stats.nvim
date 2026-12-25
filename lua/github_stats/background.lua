---@module 'github_stats.background'
---@brief Silent background fetch/discovery cycle
---@description
--- Owns the plugin's persistent background activity: periodically
--- re-discovering repositories from `watch_users` (if configured) and
--- fetching fresh metrics, entirely silently unless something actually
--- fails. This runs for the whole Neovim session (not just once on
--- startup), so long-running sessions stay up to date without requiring a
--- restart or a manual `:GithubStats fetch`.
---
--- Disabled entirely via `background = { enabled = false }`, in which case
--- the user relies on manual `:GithubStats fetch` only.

local M = {}

---@type uv.uv_timer_t?
local timer = nil

---Counts the stops, so a first cycle still waiting for its delay knows it was stopped meanwhile.
local generation = 0

---Whether a UI is attached. Without one (`nvim --headless`, a test run with the full config) the first cycle is
---skipped: nobody looks at the stats, and every such start would otherwise pull or fetch. Specs replace it.
---@return boolean
function M.has_ui()
  return #vim.api.nvim_list_uis() > 0
end

---@internal
---Run one background cycle: discover repos (if configured), then fetch
---@param first? boolean the cycle right after start: skipped without a UI, and in remote mode when the last sync is
---  younger than `storage.sync_on_start`
---@return nil
local function run_cycle(first)
  if first and not M.has_ui() then
    return
  end

  local config = require("github_stats.config")
  local fetcher = require("github_stats.fetcher")

  -- Remote mode: the workflow of the data repository fetches; this machine only pulls (and refreshes its digests
  -- when something arrived). Fetching here as well would fetch twice and leave changes in a clone nobody commits.
  -- The pull on start runs at most once per `sync_on_start` minutes across sessions (a stamp file): ten editors
  -- opened within the hour pull once, not ten times.
  local remote = require("github_stats.remote")
  if remote.active() then
    -- Who is watched was found by the workflow; an answer from before a switch to remote mode is out of date.
    config.set_discovered_repos(nil)
    -- "Public" runs out also when no pull brings anything.
    pcall(function()
      require("github_stats.traffic_export").write_later()
    end)
    if
      first and not remote.start_sync_due(remote.current() --[[@as GHStats.Storage]])
    then
      return
    end
    remote.sync(nil, true)
    return
  end

  -- The history is synced between machines, the digest is not: when the other
  -- machine fetched, this one skips its own fetch for the interval and would
  -- never rebuild its digest. So every cycle first checks whether the digest
  -- lags the history (a stat per history folder and digest, cheap) and rebuilds
  -- it if so. Scheduled and pcall-wrapped: it must not hold up the fetch below.
  vim.schedule(function()
    pcall(function()
      require("github_stats.digest").refresh_if_stale()
    end)
  end)

  local cfg = config.get()
  local watch_users = cfg and cfg.watch_users or {}

  -- What GitHub says about the repositories themselves (public? renamed?), kept beside the history. Never in the way of
  -- the fetch: a failure only means that a repository does not count as public.
  ---@param listing GHStats.Listing|nil
  local function learn(listing)
    vim.schedule(function()
      pcall(function()
        local manifest = require("github_stats.repo_manifest")
        if listing then
          manifest.record({ listing = listing })
        end
        manifest.check_explicit((config.get() or {}).repos or {}, { listing = listing }, function()
          require("github_stats.traffic_export").write_later()
        end)
      end)
    end)
  end

  if #watch_users == 0 then
    fetcher.fetch_all(false, nil, { background = true })
    learn(nil)
    return
  end

  local repo_discovery = require("github_stats.repo_discovery")
  repo_discovery.discover(watch_users, function(repo_names, errors, listing)
    -- A listing that failed (rate limit, a later page, no network) is not "these repositories are gone": what was
    -- tracked stays until a complete listing says otherwise. The static ones among them are deduplicated anyway.
    if next(errors) ~= nil then
      repo_names = vim.list_extend(vim.list_slice(repo_names), config.get_repos())
    end
    config.set_discovered_repos(require("lib.lua.tables").dedup_list(repo_names))

    for username, err in pairs(errors) do
      config.notify(string.format("[github-stats] Failed to discover repos for '%s': %s", username, err), "warn")
    end

    fetcher.fetch_all(false, nil, { background = true })
    learn(listing)
  end)
end

---@internal
---Derive how often to check whether a fetch is due, in milliseconds.
---This does not change how often a fetch actually happens - that's still
---governed by `fetch_interval_hours` inside fetcher.should_fetch(). It only
---controls how promptly a long-running session notices a fetch is due,
---instead of waiting for the next VimEnter.
---How long to wait before the FIRST background cycle, in ms.
---@param cfg GHStats.SetupOptions?
---@return integer
local function initial_delay_ms(cfg)
  local n = cfg and cfg.background and cfg.background.initial_delay_ms
  return (type(n) == "number" and n >= 0) and math.floor(n) or 1000
end

---@param cfg GHStats.SetupOptions?
---@return integer
local function poll_interval_ms(cfg)
  local remote = require("github_stats.remote")
  if remote.active() then
    local s = remote.current() --[[@as GHStats.Storage]]
    return math.floor(s.pull_interval_minutes * 60 * 1000)
  end
  local interval_hours = (cfg and cfg.fetch_interval_hours) or 24
  -- 0 or less ("always due") made a timer without a repeat, so the background cycle ran once and never again. It fetches
  -- in every cycle, so the cycle is the hourly one: every minute would use up GitHub's limit of 5000 requests an hour
  -- with some 20 repositories and store as many files. A tiny number is taken as given, down to a minute.
  if interval_hours <= 0 then
    interval_hours = 1
  end
  local minutes = math.max(1, math.min(60, interval_hours * 60))
  return math.floor(minutes * 60 * 1000)
end

---Start the background cycle (idempotent: safe to call more than once)
---@return nil
function M.start()
  if timer then
    return
  end

  local config = require("github_stats.config")
  local cfg = config.get()

  if cfg and cfg.background and cfg.background.enabled == false then
    return
  end

  -- First cycle, deferred to avoid competing with startup. Configurable for
  -- the same reason the recurring interval below already is: how long startup
  -- actually takes is a property of the user's config, not of this plugin --
  -- one second is plenty after a lean start and lands in the middle of a
  -- heavy one.
  local own = generation
  vim.defer_fn(function()
    if own == generation then
      run_cycle(true)
    end
  end, initial_delay_ms(cfg))

  -- Recurring cycles for the rest of the session
  timer = vim.uv.new_timer()
  if timer then
    local interval_ms = poll_interval_ms(cfg)
    timer:start(
      interval_ms,
      interval_ms,
      vim.schedule_wrap(function()
        run_cycle(false)
      end)
    )
  end
end

---Stop the background cycle, if running, also a first cycle that still waits (`reload_storage`, tests)
---@return nil
function M.stop()
  generation = generation + 1
  if timer then
    if not timer:is_closing() then
      timer:stop()
      timer:close()
    end
    timer = nil
  end
end

return M
