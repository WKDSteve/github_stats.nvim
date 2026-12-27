---@module 'github_stats.analytics'
---@brief Data analysis and aggregation with deduplication
---@description
--- Provides functions to query and aggregate stored metrics.
--- CRITICAL: Ensures only ONE data point per day is used (latest fetch).
--- CRITICAL: Excludes today's incomplete data from aggregations.

local storage = require("github_stats.storage")

local M = {}

---Said wherever clones are shown: GitHub does not tell a person from a build server.
M.CLONES_HINT = "clones probably include CI checkouts"

-- GitHub's traffic API reports at most a rolling 14-day window per fetch, but
-- the archive retention folds old days into is one record with an item per day
-- for as long as the plugin runs. This is a defensive bound on a single stored
-- record's item array (100 years of days), so a corrupted or hand-edited file
-- with a huge array cannot make every render aggregate it in full (SEC-33).
local MAX_ITEMS_PER_RECORD = 36600

---@internal
---Parse ISO date string to timestamp
---@param date_str string ISO date (YYYY-MM-DD)
---@return integer? # Unix timestamp or nil if invalid
local function parse_date(date_str)
  if date_str == "" then
    return nil
  end

  local year_str, month_str, day_str = date_str:match("^(%d%d%d%d)-(%d%d)-(%d%d)$")

  if not year_str then
    return nil
  end

  local year = tonumber(year_str)
  local month = tonumber(month_str)
  local day = tonumber(day_str)

  if not year or not month or not day then
    return nil
  end

  return os.time({
    year = year,
    month = month,
    day = day,
    hour = 0,
    min = 0,
    sec = 0,
  })
end

---@internal
---Extract date from ISO timestamp
---@param timestamp string ISO 8601 timestamp
---@return string # Date in YYYY-MM-DD format
local function extract_date(timestamp)
  local match = timestamp:match("^(%d%d%d%d%-%d%d%-%d%d)")
  return match or ""
end

---@internal
---Get today's date in YYYY-MM-DD format, in UTC: GitHub's days are UTC days, so the machine's local date would let the
---incomplete day through (or drop a complete one) for the hours the two differ.
---@return string
local function get_today()
  return tostring(os.date("!%Y-%m-%d"))
end

---@internal
---Deduplicate records - keep only latest fetch per day
---@param history GHStats.StoredMetricData[] Array of stored metrics
---@return table<string, GHStats.DailyMetricData> # Map of ISO date -> latest data
local function deduplicate_by_date(history)
  ---@type table<string, {record: GHStats.StoredMetricData, count: integer, uniques: integer}>
  local by_date = {}

  -- Group by date, keeping track of fetch timestamp. `history` comes from
  -- storage.read_metric_history, which only checks `type(parsed) == "table"`
  -- before trusting a decoded file -- a persisted snapshot is untrusted
  -- input (SEC-33): every field accessed below is re-validated by type
  -- rather than assumed, so a malformed record (a hand edit, a JSON `null`
  -- lib.nvim's decoder turns into a sentinel rather than Lua nil, a
  -- truncated write) is skipped instead of raising an uncaught error that
  -- would take the whole aggregation down with it.
  for _, record in ipairs(history) do
    if type(record) == "table" and type(record.timestamp) == "string" then
      local data = record.data

      -- Process clones/views format
      local items = type(data) == "table" and (data.clones or data.views) or nil
      if type(items) == "table" then
        for i = 1, math.min(#items, MAX_ITEMS_PER_RECORD) do
          local item = items[i]
          if type(item) == "table" and type(item.timestamp) == "string" then
            local date = extract_date(item.timestamp)

            -- Keep only latest fetch for this date
            if not by_date[date] or storage.is_newer(record, by_date[date].record) then
              by_date[date] = {
                record = record,
                count = tonumber(item.count) or 0,
                uniques = tonumber(item.uniques) or 0,
              }
            end
          end
        end
      end
    end
  end

  return by_date
end
---@internal
---Filter out today's incomplete data
---@param daily_data table<string, {count: integer, uniques: integer}> Daily breakdown
---@return table<string, {count: integer, uniques: integer}> # Filtered data
local function exclude_today(daily_data)
  local today = get_today()
  local filtered = {}

  for date, stats in pairs(daily_data) do
    if date ~= today then
      filtered[date] = stats
    end
  end

  return filtered
end

---@internal
---Aggregate daily data from deduplicated records
---@param history GHStats.StoredMetricData[] Stored metric files
---@param start_date string? Filter start (ISO date)
---@param end_date string? Filter end (ISO date)
---@return table<string, {count: integer, uniques: integer}>, integer, integer # Daily map, total_count, total_uniques
local function aggregate_daily(history, start_date, end_date)
  -- Step 1: Deduplicate - only latest fetch per day
  local deduplicated = deduplicate_by_date(history)

  -- Step 2: Parse date filters
  local start_ts = start_date and parse_date(start_date)
  local end_ts = end_date and parse_date(end_date)

  -- Step 3: Build daily breakdown with date filtering
  ---@type table<string, {count: integer, uniques: integer}>
  local daily = {}
  local total_count = 0
  local total_uniques = 0

  for date, record in pairs(deduplicated) do
    local item_ts = parse_date(date)

    -- Apply date filter
    local include = true
    if start_ts and item_ts and item_ts < start_ts then
      include = false
    end
    if end_ts and item_ts and item_ts > end_ts then
      include = false
    end

    if include then
      daily[date] = {
        count = record.count,
        uniques = record.uniques,
      }
      total_count = total_count + record.count
      total_uniques = total_uniques + record.uniques
    end
  end

  -- Step 4: Exclude today (incomplete data)
  daily = exclude_today(daily)

  -- Step 5: Recalculate totals after excluding today
  total_count = 0
  total_uniques = 0
  for _, stats in pairs(daily) do
    total_count = total_count + stats.count
    total_uniques = total_uniques + stats.uniques
  end

  return daily, total_count, total_uniques
end

---@internal
---Days in a given calendar month.
---@param year integer
---@param month integer 1-12
---@return integer
local function days_in_month(year, month)
  if month == 2 then
    local leap = (year % 4 == 0 and year % 100 ~= 0) or year % 400 == 0
    return leap and 29 or 28
  end
  if month == 4 or month == 6 or month == 9 or month == 11 then
    return 30
  end
  return 31
end

---@internal
---Shift a timestamp by whole calendar months, clamping the day of month.
---@description
--- `3m` used to mean "90 days ago" and `1y` "365 days ago", while the date
--- presets sitting in the same input field (`this_month`, `this_quarter`,
--- `this_year`) were calendar-exact -- two different notions of accuracy in
--- one prompt. This makes `Nm`/`Ny` mean what they read like: 3 months back
--- from 2026-05-31 is 2026-02-28, not "90 days ago".
---
--- Deliberately pure arithmetic on the date parts rather than a round trip
--- through os.time(): the surrounding parse_time_range works in UTC (note the
--- "!" in its os.date calls), and os.time() only ever interprets a table as
--- local time -- so a round trip would silently mix the two and could land a
--- day off near midnight. It also sidesteps os.time() normalising an
--- impossible 2026-02-31 forward into March instead of clamping it to the
--- 28th.
---@param timestamp integer Unix timestamp to shift from
---@param months integer Months to add (negative shifts into the past)
---@return string # ISO date (YYYY-MM-DD)
local function shift_months(timestamp, months)
  local parts = os.date("!*t", timestamp)
  ---@cast parts { year: integer, month: integer, day: integer }

  -- Work in months-since-year-0 so the arithmetic wraps years by itself.
  local total = (parts.year * 12) + (parts.month - 1) + months
  local year = math.floor(total / 12)
  local month = (total % 12) + 1
  local day = math.min(parts.day, days_in_month(year, month))

  return string.format("%04d-%02d-%02d", year, month, day)
end

---@internal
---Parse a flexible time range expression into start/end ISO dates.
---Recognized forms:
---  - "all" / "max" -- no filtering, i.e. the maximum locally stored duration
---  - "Nd" / "Nw" -- N days / N weeks back from today
---  - "Nm" / "Ny" -- N calendar months / years back from today (day clamped)
---  - "since:YYYY-MM-DD" or a bare "YYYY-MM-DD" -- that date through today
---  - "last week" / "last month" / "last quarter" -- legacy phrase aliases
---  - any name known to github_stats.date_presets (built-in or user-custom,
---    e.g. "this_month", "this_year", "last_quarter")
---Anything else is unrecognized: returns (nil, nil, false).
---@param time_range string Time range expression
---@return string?, string?, boolean # start_date, end_date, whether the expression was recognized
local function parse_time_range(time_range)
  local now = os.time()
  local today = tostring(os.date("!%Y-%m-%d", now))

  -- "max" is an alias of "all": both mean "do not filter", i.e. everything
  -- that is still on disk after retention. They differ only in how the
  -- dashboard labels them -- "max" additionally reports the concrete span
  -- it resolved to (see M.get_history_span).
  if time_range == "all" or time_range == "max" then
    return nil, nil, true
  end

  local days = time_range:match("^(%d+)d$")
  if days then
    return tostring(os.date("!%Y-%m-%d", now - tonumber(days) * 86400)), today, true
  end

  local weeks = time_range:match("^(%d+)w$")
  if weeks then
    return tostring(os.date("!%Y-%m-%d", now - tonumber(weeks) * 7 * 86400)), today, true
  end

  local months = time_range:match("^(%d+)m$")
  if months then
    return shift_months(now, -tonumber(months)), today, true
  end

  local years = time_range:match("^(%d+)y$")
  if years then
    return shift_months(now, -12 * tonumber(years)), today, true
  end

  local since = time_range:match("^since:(%d%d%d%d%-%d%d%-%d%d)$") or time_range:match("^(%d%d%d%d%-%d%d%-%d%d)$")
  if since then
    return since, today, true
  end

  if time_range == "last week" then
    return tostring(os.date("!%Y-%m-%d", now - 7 * 86400)), today, true
  elseif time_range == "last month" then
    return tostring(os.date("!%Y-%m-%d", now - 30 * 86400)), today, true
  elseif time_range == "last quarter" then
    return tostring(os.date("!%Y-%m-%d", now - 90 * 86400)), today, true
  end

  -- Fall back to named date presets (built-in or user-custom)
  local date_presets = require("github_stats.date_presets")
  local start_date, end_date, err = date_presets.resolve(time_range)
  if not err then
    return start_date, end_date, true
  end

  return nil, nil, false
end

---Parse a flexible time range expression into start/end ISO dates. See the
---internal implementation above for the full list of recognized forms.
---@param time_range string Time range expression
---@return string?, string?, boolean # start_date, end_date, whether the expression was recognized
function M.parse_time_range(time_range)
  return parse_time_range(time_range)
end

---Query clones or views with time range
---@param query GHStats.AnalyticsQuery Query parameters
---@return GHStats.AggregatedStats|nil, string? # Aggregated stats or nil, error message
function M.query_metric(query)
  if not query.repo or query.repo == "" then
    return nil, "Repository required"
  end

  if query.metric ~= "clones" and query.metric ~= "views" then
    return nil, "Metric must be 'clones' or 'views'"
  end

  -- Parse time_range if provided
  local start_date = query.start_date
  local end_date = query.end_date

  if query.time_range then
    local range_start, range_end = parse_time_range(query.time_range)
    start_date = start_date or range_start
    end_date = end_date or range_end
  end

  -- Read history
  local history, err = storage.read_metric_history(query.repo, query.metric)
  if err then
    return nil, err
  end

  if #history == 0 then
    return {
      repo = query.repo,
      metric = query.metric,
      period_start = start_date or "N/A",
      period_end = end_date or "N/A",
      total_count = 0,
      total_uniques = 0,
      daily_breakdown = {},
    },
      nil
  end

  -- Aggregate with date filtering
  local daily, total_count, total_uniques = aggregate_daily(history, start_date, end_date)

  -- Determine actual period
  local dates = vim.tbl_keys(daily)
  table.sort(dates)

  local period_start = dates[1] or "N/A"
  local period_end = dates[#dates] or "N/A"

  return {
    repo = query.repo,
    metric = query.metric,
    period_start = period_start,
    period_end = period_end,
    total_count = total_count,
    total_uniques = total_uniques,
    daily_breakdown = daily,
  },
    nil
end

---Get summary across all configured repos
---@param metric "clones"|"views" Metric type
---@param start_date? string Filter start
---@param end_date? string Filter end
---@return table<string, GHStats.AggregatedStats>, string? # Map of repo -> stats, error
function M.query_all_repos(metric, start_date, end_date)
  local config = require("github_stats.config")
  local repos = config.get_repos()

  local results = {}
  local errors = {}

  for _, repo in ipairs(repos) do
    local stats, err = M.query_metric({
      repo = repo,
      metric = metric,
      start_date = start_date,
      end_date = end_date,
    })

    if stats then
      results[repo] = stats
    else
      errors[repo] = err
    end
  end

  if vim.tbl_count(errors) > 0 then
    local err_msg = "Errors: " .. vim.inspect(errors)
    return results, err_msg
  end

  return results, nil
end

---Percentage change of the most recent `window_days` days versus the
---`window_days` immediately before them.
---@description
--- A *fixed* comparison, deliberately independent of whatever range the
--- dashboard happens to be displaying. The dashboard used to halve the
--- filtered window instead, so the same `⬆ +67%` meant "last 3 days vs the 3
--- before" at `Range:7d` and "second half-year vs first half-year" at
--- `Range:max` -- and `sort_by = "trend"` was ordering repositories by
--- quantities that were only comparable by accident.
---
--- Both windows are delimited by date, not by counting entries, so days with
--- no stored data do not shift the boundary: with `window_days = 7` and a
--- reference date of 2026-03-31, "recent" is 2026-03-25..2026-03-31 and
--- "older" is 2026-03-18..2026-03-24, however many of those days exist.
---@param daily table<string, {count: integer, uniques: integer}> Daily breakdown
---@param window_days integer Days per window (must be >= 1)
---@param reference_date? string ISO date the windows are measured back from (default: yesterday, the last complete day)
---@return number? # Percentage change, or nil if neither window holds any data
function M.trend_over(daily, window_days, reference_date)
  if not daily or type(window_days) ~= "number" or window_days < 1 then
    return nil
  end

  -- Measured back from *yesterday*, not today. Aggregation drops today as
  -- incomplete (see exclude_today), so anchoring on today would compare six
  -- days of data against seven and report a decline that is purely an
  -- artefact of the clock -- a repository with perfectly flat traffic showed
  -- +50% instead of +100% in exactly this situation.
  local reference = reference_date
  if not reference then
    local today_ts = parse_date(get_today())
    if not today_ts then
      return nil
    end
    local today_parts = os.date("*t", today_ts)
    reference = tostring(os.date("%Y-%m-%d", os.time({
      year = today_parts.year,
      month = today_parts.month,
      day = today_parts.day,
      hour = 12,
      min = 0,
      sec = 0,
    }) - 86400))
  end

  local reference_ts = parse_date(reference)
  if not reference_ts then
    return nil
  end

  -- Step back from midday, not from midnight. parse_date() builds local-time
  -- midnights, and subtracting raw seconds across a DST boundary lands at
  -- 23:00 on the *previous* day: with a reference of 2026-03-31 (the EU switch
  -- is 03-29), "six days back" formatted as 03-24 instead of 03-25 and shifted
  -- both windows by a day. A midday anchor cannot be moved across a date
  -- boundary by a one-hour shift.
  local reference_parts = os.date("*t", reference_ts)
  local midday = os.time({
    year = reference_parts.year,
    month = reference_parts.month,
    day = reference_parts.day,
    hour = 12,
    min = 0,
    sec = 0,
  })

  ---@param days_back integer
  ---@return string
  local function day_at(days_back)
    return tostring(os.date("%Y-%m-%d", midday - days_back * 86400))
  end

  local recent_from = day_at(window_days - 1)
  local older_from = day_at(2 * window_days - 1)
  local older_to = day_at(window_days)

  local recent_total, older_total = 0, 0
  local saw_any = false

  for date, stats in pairs(daily) do
    if date >= recent_from and date <= reference then
      recent_total = recent_total + (stats.count or 0)
      saw_any = true
    elseif date >= older_from and date <= older_to then
      older_total = older_total + (stats.count or 0)
      saw_any = true
    end
  end

  if not saw_any then
    return nil
  end

  -- No baseline to divide by: any activity at all is "new", nothing is flat.
  if older_total == 0 then
    return recent_total > 0 and 100 or 0
  end

  return ((recent_total - older_total) / older_total) * 100
end

---Count the number of days covered by an inclusive ISO date range.
---@param start_date string ISO date (YYYY-MM-DD)
---@param end_date string ISO date (YYYY-MM-DD)
---@return integer? # Day count (1 for a single day), or nil if either date is invalid
function M.count_days(start_date, end_date)
  local start_ts = start_date and parse_date(start_date)
  local end_ts = end_date and parse_date(end_date)

  if not start_ts or not end_ts then
    return nil
  end

  -- Rounded, not truncated: parse_date() builds local-time midnights, so a
  -- DST boundary inside the span makes the raw difference 23h or 25h short
  -- of a whole number of days -- truncation would silently lose a day.
  return math.floor(os.difftime(end_ts, start_ts) / 86400 + 0.5) + 1
end

---Determine the maximum locally available history span across repositories.
---@description
--- Answers "what is the longest period the stored data can actually cover?"
--- -- the question behind the dashboard's `max` range. Aggregation itself
--- always runs over whatever is on disk; this only reports the resulting
--- window so the UI can label it. Days are counted inclusively, so a single
--- stored day is a span of 1.
---@param repos string[] Repositories to consider
---@param metric? "clones"|"views" Metric to measure (default: "clones")
---@return { start_date: string, end_date: string, days: integer }? # Span, or nil if no data
function M.get_history_span(repos, metric)
  metric = metric or "clones"

  local earliest, latest = nil, nil

  for _, repo in ipairs(repos or {}) do
    local stats = M.query_metric({ repo = repo, metric = metric, time_range = "all" })

    if stats and stats.period_start ~= "N/A" and stats.period_end ~= "N/A" then
      if not earliest or stats.period_start < earliest then
        earliest = stats.period_start
      end
      if not latest or stats.period_end > latest then
        latest = stats.period_end
      end
    end
  end

  if not earliest or not latest then
    return nil
  end

  local days = M.count_days(earliest, latest)
  if not days then
    return nil
  end

  return {
    start_date = earliest,
    end_date = latest,
    days = days,
  }
end

---@internal
---The usable items of a referrers/paths snapshot, highest count first, as a new list of copies. A stored file is
---untrusted (SEC-33, see deduplicate_by_date): what is not a table is skipped, a count that is no number is 0. Its
---texts are other people's: cleaned here, for everyone who shows or writes them (`github_stats.foreign`).
---@param data any
---@param new_names table<string, boolean> names that count as new, by `foreign.key`
---@return table[]
local function top_items(data, new_names)
  local foreign = require("github_stats.foreign")
  local items = {}
  if type(data) ~= "table" then
    return items
  end
  for _, item in ipairs(data) do
    if type(item) == "table" then
      local copy = {}
      for key, value in pairs(item) do
        copy[key] = type(value) == "string" and foreign.text(value) or value
      end
      copy.is_new = new_names[foreign.key(item.referrer or item.path) or ""] == true
      copy.count, copy.uniques = tonumber(item.count) or 0, tonumber(item.uniques) or 0
      items[#items + 1] = copy
    end
  end
  table.sort(items, function(a, b)
    return a.count > b.count
  end)
  return items
end

---Get top referrers from latest data
---@param repo string Repository identifier
---@param limit? integer Max results (default: 10)
---@return GHStats.GithubApiReferrer[], string? # Top referrers, error
function M.get_top_referrers(repo, limit)
  limit = limit or 10

  local history, err = storage.read_metric_history(repo, "referrers")
  if err then
    return {}, err
  end

  if #history == 0 then
    return {}, nil
  end

  -- Use latest data. `latest` is storage's cached record, documented as
  -- shared/read-only (storage.lua:read_metric_history) -- sort a copy, not
  -- latest.data itself, or this reorders the cached record in place for the
  -- rest of the session and every other reader (ERR-54).
  local latest = history[#history]
  local referrers = top_items(latest.data, require("github_stats.popular_history").new_names(repo, "referrers"))

  -- Take top N
  local results = {}
  for i = 1, math.min(limit, #referrers) do
    table.insert(results, referrers[i])
  end

  return results, nil
end

---Get top paths from latest data
---@param repo string Repository identifier
---@param limit? integer Max results (default: 10)
---@return GHStats.GithubApiPath[], string? # Top paths, error
function M.get_top_paths(repo, limit)
  limit = limit or 10

  local history, err = storage.read_metric_history(repo, "paths")
  if err then
    return {}, err
  end

  if #history == 0 then
    return {}, nil
  end

  -- Use latest data. Same shared-record caveat as get_top_referrers above:
  -- sort a copy, not latest.data itself (ERR-54).
  local latest = history[#history]
  local paths = top_items(latest.data, require("github_stats.popular_history").new_names(repo, "paths"))

  -- Take top N
  local results = {}
  for i = 1, math.min(limit, #paths) do
    table.insert(results, paths[i])
  end

  return results, nil
end

-- CDX: no in-repo callers (rollup_monthly is used by find_best_month, this
-- one isn't), but it's listed as public API in docs/FEATURES/ANALYTICS.md.
---Get weekly rollup (Sun-Sat) - uses deduplicated data
---@param daily_breakdown table<string, {count: integer, uniques: integer}>
---@return table<string, {count: integer, uniques: integer}> # Week start date -> stats
function M.rollup_weekly(daily_breakdown)
  local weekly = {}

  for date, stats in pairs(daily_breakdown) do
    local year_str, month_str, day_str = date:match("^(%d%d%d%d)-(%d%d)-(%d%d)$")

    if year_str then
      local year = tonumber(year_str)
      local month = tonumber(month_str)
      local day = tonumber(day_str)

      if year and month and day then
        local ts = os.time({
          year = year,
          month = month,
          day = day,
        })

        local wday = tonumber(os.date("%w", ts)) or 0
        local week_start_ts = ts - (wday * 86400)
        local week_start_date = os.date("%Y-%m-%d", week_start_ts)

        if not week_start_date then
          goto continue
        end

        if not weekly[week_start_date] then
          weekly[week_start_date] = { count = 0, uniques = 0 }
        end

        local count_val = stats.count or 0
        local uniques_val = stats.uniques or 0

        weekly[week_start_date].count = weekly[week_start_date].count + count_val
        weekly[week_start_date].uniques = weekly[week_start_date].uniques + uniques_val
      end
    end

    ::continue::
  end

  return weekly
end
---Get monthly rollup - uses deduplicated data
---@param daily_breakdown table<string, {count: integer, uniques: integer}>
---@return table<string, {count: integer, uniques: integer}> # YYYY-MM -> stats
function M.rollup_monthly(daily_breakdown)
  local monthly = {}

  for date, stats in pairs(daily_breakdown) do
    local month = date:match("^(%d%d%d%d%-%d%d)")
    if month then
      if not monthly[month] then
        monthly[month] = { count = 0, uniques = 0 }
      end

      monthly[month].count = monthly[month].count + stats.count
      monthly[month].uniques = monthly[month].uniques + stats.uniques
    end
  end

  return monthly
end

---@internal
---Find the repo with the highest total_count in a results map
---@param results table<string, GHStats.AggregatedStats>
---@return string?, integer, integer # repo, total_count, total_uniques (0/0 if results is empty)
local function find_top_repo(results)
  local best_repo, best_count, best_uniques = nil, -1, 0
  for repo, stats in pairs(results) do
    if stats.total_count > best_count then
      best_repo, best_count, best_uniques = repo, stats.total_count, stats.total_uniques
    end
  end
  return best_repo, math.max(best_count, 0), best_uniques
end

---@internal
---Find the single highest-count day across all repos in a results map
---@param results table<string, GHStats.AggregatedStats>
---@return string?, string?, integer # repo, date, count (nil/nil/0 if no data)
local function find_best_day(results)
  local best_repo, best_date, best_count = nil, nil, -1
  for repo, stats in pairs(results) do
    for date, day in pairs(stats.daily_breakdown) do
      if day.count > best_count then
        best_repo, best_date, best_count = repo, date, day.count
      end
    end
  end
  return best_repo, best_date, math.max(best_count, 0)
end

---@internal
---Find the highest-total calendar month across all repos in a results map
---@param results table<string, GHStats.AggregatedStats>
---@return string?, integer # month (YYYY-MM), count (0 if no data)
local function find_best_month(results)
  ---@type table<string, {count: integer, uniques: integer}>
  local monthly_totals = {}

  for _, stats in pairs(results) do
    local monthly = M.rollup_monthly(stats.daily_breakdown)
    for month, totals in pairs(monthly) do
      if not monthly_totals[month] then
        monthly_totals[month] = { count = 0, uniques = 0 }
      end
      monthly_totals[month].count = monthly_totals[month].count + totals.count
      monthly_totals[month].uniques = monthly_totals[month].uniques + totals.uniques
    end
  end

  local best_month, best_count = nil, -1
  for month, totals in pairs(monthly_totals) do
    if totals.count > best_count then
      best_month, best_count = month, totals.count
    end
  end

  return best_month, math.max(best_count, 0)
end

---Compute cross-repository highlights ("most successful repo", "best month",
---"best single day") from clones and/or views result sets, for narrative
---summaries in exports and reports. Either argument may be nil/empty if that
---metric wasn't queried.
---@param clones_results? table<string, GHStats.AggregatedStats> Per-repo clones stats
---@param views_results? table<string, GHStats.AggregatedStats> Per-repo views stats
---@return GHStats.Highlights
function M.compute_highlights(clones_results, views_results)
  clones_results = clones_results or {}
  views_results = views_results or {}

  local top_clones_repo, top_clones_count = find_top_repo(clones_results)
  local top_views_repo, top_views_count = find_top_repo(views_results)

  local best_clones_month, best_clones_month_count = find_best_month(clones_results)
  local best_views_month, best_views_month_count = find_best_month(views_results)

  local best_clones_day_repo, best_clones_day, best_clones_day_count = find_best_day(clones_results)
  local best_views_day_repo, best_views_day, best_views_day_count = find_best_day(views_results)

  return {
    top_clones_repo = top_clones_repo,
    top_clones_repo_count = top_clones_count,
    top_views_repo = top_views_repo,
    top_views_repo_count = top_views_count,
    best_clones_month = best_clones_month,
    best_clones_month_count = best_clones_month_count,
    best_views_month = best_views_month,
    best_views_month_count = best_views_month_count,
    best_clones_day = best_clones_day,
    best_clones_day_repo = best_clones_day_repo,
    best_clones_day_count = best_clones_day_count,
    best_views_day = best_views_day,
    best_views_day_repo = best_views_day_repo,
    best_views_day_count = best_views_day_count,
  }
end

return M
