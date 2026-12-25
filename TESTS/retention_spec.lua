-- tests/retention_spec.lua
describe("retention", function()
  local config, storage, analytics, retention, json
  local tmp_dir
  local REPO = "test/repo"
  local DAY_SECONDS = 86400

  local function today_midnight()
    -- `os.time()` alone, not `os.time(os.date("!*t"))`: the latter reads
    -- back *UTC* calendar fields but `os.time(table)` interprets whatever
    -- table it is given as *local* time, so it silently re-adds the local
    -- UTC offset on top of a value that was already UTC. That is a no-op
    -- most of the day, but for any local zone ahead of UTC (this machine
    -- included) it walks the result back across midnight for the first
    -- few hours of the UTC day, computing "today" as UTC-yesterday and
    -- shifting every fixture date here by one day -- which is exactly what
    -- made `compact_metric`'s cutoff test flip between 11 and 12 deleted
    -- files depending on what time of day the suite happened to run.
    -- `os.time()` with no argument already returns the current UTC epoch
    -- directly, the same value `retention.lua`'s own `cutoff_date()` uses.
    local now = os.time()
    return now - (now % DAY_SECONDS)
  end

  local function date_str(offset)
    return os.date("!%Y-%m-%d", today_midnight() - offset * DAY_SECONDS)
  end

  ---Write one synthetic "views" fetch reporting GitHub's rolling 14-day
  ---window as of `offset` days ago. Value for a given calendar date is a
  ---deterministic function of the date itself, so it doesn't matter which
  ---fetch happens to report it -- mirrors how GitHub's real API stabilizes
  ---a day's count once it's no longer "today".
  local function write_views_fetch(offset)
    local dir = storage.get_metric_dir(REPO, "views")
    vim.fn.mkdir(dir, "p")

    local fetch_date = date_str(offset)
    local items = {}
    for k = 0, 13 do
      local item_offset = offset + k
      local item_date = date_str(item_offset)
      local count = 500 + (item_offset % 100)
      table.insert(items, {
        timestamp = item_date .. "T00:00:00Z",
        count = count,
        uniques = math.floor(count / 3),
      })
    end

    json.write(dir .. "/" .. fetch_date .. "T12-00-00.json", {
      timestamp = fetch_date .. "T12:00:00Z",
      data = { views = items },
    })
  end

  local function write_paths_snapshot(offset)
    local dir = storage.get_metric_dir(REPO, "paths")
    vim.fn.mkdir(dir, "p")

    local fetch_date = date_str(offset)
    json.write(dir .. "/" .. fetch_date .. "T09-00-00.json", {
      timestamp = fetch_date .. "T09:00:00Z",
      data = { { path = "/", count = 1, uniques = 1 } },
    })
  end

  before_each(function()
    -- Force fresh module instances: config/PATHS and any module-level state
    -- must not leak between tests.
    for _, name in ipairs({
      "github_stats.config",
      "github_stats.storage",
      "github_stats.analytics",
      "github_stats.popular_history",
      "github_stats.retention",
    }) do
      package.loaded[name] = nil
    end
    config = require("github_stats.config")
    storage = require("github_stats.storage")
    analytics = require("github_stats.analytics")
    retention = require("github_stats.retention")
    json = require("lib.nvim.fs.json")

    tmp_dir = vim.fn.tempname()
    vim.fn.delete(tmp_dir, "rf")
    config.init({ config_dir = tmp_dir, repos = { REPO } })
  end)

  after_each(function()
    vim.fn.delete(tmp_dir, "rf")
  end)

  describe("compact_metric", function()
    it("archives days older than cutoff and deletes their raw fetch files without losing data", function()
      for offset = 0, 25 do
        write_views_fetch(offset)
      end

      local files_before = storage.list_metric_files(REPO, "views")
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(26, #files_before)

      local stats_before = analytics.query_metric({ repo = REPO, metric = "views", time_range = "all" })
      ---@diagnostic disable-next-line: undefined-field
      assert.is_not_nil(stats_before)

      local result, err = retention.compact_metric(REPO, "views", { cutoff_days = 15 })
      ---@diagnostic disable-next-line: undefined-field
      assert.is_nil(err)
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(11, result.deleted) -- fetch offsets 15..25

      local files_after = storage.list_metric_files(REPO, "views")
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(15, #files_after) -- fetch offsets 0..14 remain

      local archive_path = storage.get_metric_dir(REPO, "views") .. "/_archive.json"
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(1, vim.fn.filereadable(archive_path))

      local stats_after = analytics.query_metric({ repo = REPO, metric = "views", time_range = "all" })
      for date, before in pairs(stats_before.daily_breakdown) do
        local after = stats_after.daily_breakdown[date]
        ---@diagnostic disable-next-line: undefined-field
        assert.is_not_nil(after, "date " .. date .. " missing after compaction")
        ---@diagnostic disable-next-line: undefined-field
        assert.equals(before.count, after.count, "count mismatch for " .. date)
        ---@diagnostic disable-next-line: undefined-field
        assert.equals(before.uniques, after.uniques, "uniques mismatch for " .. date)
      end
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(stats_before.total_count, stats_after.total_count)
    end)

    it("is idempotent: a second run archives and deletes nothing new", function()
      for offset = 0, 20 do
        write_views_fetch(offset)
      end
      retention.compact_metric(REPO, "views", { cutoff_days = 15 })

      local result = retention.compact_metric(REPO, "views", { cutoff_days = 15 })
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(0, result.archived)
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(0, result.deleted)
    end)

    -- ERR-11: the archive is the only remaining copy of every already-
    -- archived day (compact_metric deletes the raw fetch files that
    -- produced it), so a corrupt archive file must not be treated the same
    -- as "no archive yet" -- that would silently overwrite it with a fresh,
    -- near-empty skeleton on this very run.
    --
    -- Undecodable JSON is caught even earlier here, by storage's own
    -- read_metric_history (it scans the same directory _archive.json lives
    -- in, ERR-11-fixed separately) -- compact_metric's analytics.query_metric
    -- call surfaces that as `err` before load_archive is ever reached.
    it("refuses to compact when the archive fails to decode, without deleting raw files", function()
      for offset = 0, 20 do
        write_views_fetch(offset)
      end
      retention.compact_metric(REPO, "views", { cutoff_days = 15 })

      local archive_path = storage.get_metric_dir(REPO, "views") .. "/_archive.json"
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(1, vim.fn.filereadable(archive_path))
      vim.fn.writefile({ "{ not valid json" }, archive_path)

      local files_before = storage.list_metric_files(REPO, "views")

      local result, err = retention.compact_metric(REPO, "views", { cutoff_days = 15 })
      ---@diagnostic disable-next-line: undefined-field
      assert.is_not_nil(err)
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(0, result.archived)
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(0, result.deleted)

      -- Nothing deleted: refusing to compact leaves the raw fetch files alone.
      local files_after = storage.list_metric_files(REPO, "views")
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(#files_before, #files_after)
    end)

    -- A shape load_archive's own check catches that storage's fix does not:
    -- valid, decodable JSON that simply isn't shaped like an archive (no
    -- `data[metric]` table). storage.read_metric_history happily accepts any
    -- table, so this reaches load_archive itself, which must back up the
    -- original before ever overwriting it with a fresh skeleton.
    it("refuses to compact and backs up the original when the archive is valid JSON but the wrong shape", function()
      for offset = 0, 20 do
        write_views_fetch(offset)
      end
      retention.compact_metric(REPO, "views", { cutoff_days = 15 })

      local archive_path = storage.get_metric_dir(REPO, "views") .. "/_archive.json"
      require("lib.nvim.fs.json").write(archive_path, { timestamp = "x", data = {} })
      local wrong_shape = vim.fn.readfile(archive_path)

      local files_before = storage.list_metric_files(REPO, "views")

      local result, err = retention.compact_metric(REPO, "views", { cutoff_days = 15 })
      ---@diagnostic disable-next-line: undefined-field
      assert.is_not_nil(err)
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(0, result.archived)
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(0, result.deleted)

      local files_after = storage.list_metric_files(REPO, "views")
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(#files_before, #files_after)

      ---@diagnostic disable-next-line: undefined-field
      assert.equals(1, vim.fn.filereadable(archive_path .. ".corrupt"))
      local backed_up = vim.fn.readfile(archive_path .. ".corrupt")
      ---@diagnostic disable-next-line: undefined-field
      assert.same(wrong_shape, backed_up)
    end)

    it("keeps every broken version of the archive, and none is overwritten", function()
      for offset = 0, 20 do
        write_views_fetch(offset)
      end
      local archive_path = storage.get_metric_dir(REPO, "views") .. "/_archive.json"
      -- valid JSON of the wrong shape: the shape that reaches the archive loader
      local one, two = '{"timestamp":"one","data":{}}', '{"timestamp":"two","data":{}}'

      vim.fn.writefile({ one }, archive_path)
      retention.compact_metric(REPO, "views", { cutoff_days = 15 })
      vim.fn.writefile({ two }, archive_path)
      local _, err = retention.compact_metric(REPO, "views", { cutoff_days = 15 })

      ---@diagnostic disable-next-line: undefined-field
      assert.is_not_nil(err:find("_archive.json.corrupt.2", 1, true))
      ---@diagnostic disable-next-line: undefined-field
      assert.same({ one }, vim.fn.readfile(archive_path .. ".corrupt"))
      ---@diagnostic disable-next-line: undefined-field
      assert.same({ two }, vim.fn.readfile(archive_path .. ".corrupt.2"))
    end)

    it("leaves an archive alone that cannot be checked or read right now", function()
      for offset = 0, 20 do
        write_views_fetch(offset)
      end
      local archive_path = storage.get_metric_dir(REPO, "views") .. "/_archive.json"
      local valid = '{"timestamp":"1970-01-01T00:00:00Z","data":{"views":[]}}'
      vim.fn.writefile({ valid }, archive_path)
      local function is_archive(p)
        return (p:gsub("\\", "/")):match("/_archive%.json$") ~= nil
      end

      local luv = vim.uv or vim.loop
      local real_stat = luv.fs_stat
      luv.fs_stat = function(p, ...)
        if is_archive(p) then
          return nil, "EACCES: permission denied", "EACCES"
        end
        return real_stat(p, ...)
      end
      local ran, _, stat_err = pcall(retention.compact_metric, REPO, "views", { cutoff_days = 15 })
      luv.fs_stat = real_stat
      ---@diagnostic disable-next-line: undefined-field
      assert.is_true(ran)
      ---@diagnostic disable-next-line: undefined-field
      assert.is_not_nil(stat_err)
      ---@diagnostic disable-next-line: undefined-field
      assert.same({ valid }, vim.fn.readfile(archive_path))

      local fsjson = require("lib.nvim.fs.json")
      local real_read = fsjson.read
      -- the history reader opens the archive first; the lock sets in before the archive loader does
      local reads = 0
      fsjson.read = function(p)
        if is_archive(p) then
          reads = reads + 1
          if reads > 1 then
            return nil, "read failed: locked"
          end
        end
        return real_read(p)
      end
      local ran2, _, read_err = pcall(retention.compact_metric, REPO, "views", { cutoff_days = 15 })
      fsjson.read = real_read
      ---@diagnostic disable-next-line: undefined-field
      assert.is_true(ran2)
      ---@diagnostic disable-next-line: undefined-field
      assert.is_not_nil((read_err or ""):find("cannot be read", 1, true))
      ---@diagnostic disable-next-line: undefined-field
      assert.is_nil(vim.uv.fs_stat(archive_path .. ".corrupt"))
    end)

    it("dry_run reports what would happen without touching the filesystem", function()
      for offset = 0, 20 do
        write_views_fetch(offset)
      end

      local before_count = #storage.list_metric_files(REPO, "views")
      local result = retention.compact_metric(REPO, "views", { cutoff_days = 1, dry_run = true })
      local after_count = #storage.list_metric_files(REPO, "views")

      ---@diagnostic disable-next-line: undefined-field
      assert.is_true(result.deleted > 0)
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(before_count, after_count)
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(0, vim.fn.filereadable(storage.get_metric_dir(REPO, "views") .. "/_archive.json"))
    end)
  end)

  describe("prune_metric", function()
    it("deletes snapshots older than prune_days, always keeping the newest", function()
      for _, offset in ipairs({ 0, 5, 10, 16, 20 }) do
        write_paths_snapshot(offset)
      end

      local result, err = retention.prune_metric(REPO, "paths", { prune_days = 15 })
      ---@diagnostic disable-next-line: undefined-field
      assert.is_nil(err)
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(2, result.deleted) -- offsets 16 and 20

      local remaining = storage.list_metric_files(REPO, "paths")
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(3, #remaining)
    end)

    it("never deletes the single remaining file even if it is older than prune_days", function()
      write_paths_snapshot(30)

      local result = retention.prune_metric(REPO, "paths", { prune_days = 15 })
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(0, result.deleted)
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(1, #storage.list_metric_files(REPO, "paths"))
    end)
  end)

  describe("run_all", function()
    it("aggregates compact + prune results across configured repos", function()
      for offset = 0, 20 do
        write_views_fetch(offset)
      end
      for _, offset in ipairs({ 0, 20 }) do
        write_paths_snapshot(offset)
      end

      local summary = retention.run_all({ cutoff_days = 15, prune_days = 15 })
      ---@diagnostic disable-next-line: undefined-field
      assert.is_true(summary.archived > 0)
      ---@diagnostic disable-next-line: undefined-field
      assert.is_true(summary.compacted_deleted > 0)
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(1, summary.pruned_deleted)
      ---@diagnostic disable-next-line: undefined-field
      assert.equals(0, vim.tbl_count(summary.errors))
    end)
  end)

  -- The history folder is shared: a sync tool or another Neovim adds files this session has not read.
  describe("files that arrive from outside this session", function()
    ---One fetch file of `views`, `offset` days old, holding a single day.
    ---@param offset integer age of the fetch in days
    ---@param day integer age of the day it holds
    ---@param count integer
    local function write_day(offset, day, count)
      local dir = storage.get_metric_dir(REPO, "views")
      vim.fn.mkdir(dir, "p")
      json.write(dir .. "/" .. date_str(offset) .. "T12-00-00.json", {
        timestamp = date_str(offset) .. "T12:00:00Z",
        data = { views = { { timestamp = date_str(day) .. "T00:00:00Z", count = count, uniques = 1 } } },
      })
    end

    ---@param day integer
    ---@return integer|nil
    local function count_of(day)
      storage.invalidate()
      local stats = assert(analytics.query_metric({ repo = REPO, metric = "views", time_range = "all" }))
      local entry = stats.daily_breakdown[date_str(day)]
      return entry and entry.count
    end

    it("archives the days of an old file that was synced in after the history was read", function()
      write_day(2, 3, 5)
      analytics.query_metric({ repo = REPO, metric = "views", time_range = "all" }) -- fills the read memo
      write_day(20, 21, 42)

      local _, err = retention.compact_metric(REPO, "views", { cutoff_days = 15 })

      assert.is_nil(err)
      assert.equals(42, count_of(21))
    end)

    it("keeps an old file that arrives while the compaction runs", function()
      write_day(20, 21, 42)
      local real_query = analytics.query_metric
      ---@diagnostic disable-next-line: duplicate-set-field
      analytics.query_metric = function(query)
        local stats, err = real_query(query)
        write_day(22, 23, 7)
        return stats, err
      end
      local result = retention.compact_metric(REPO, "views", { cutoff_days = 15 })
      analytics.query_metric = real_query

      assert.equals(1, result.deleted)
      assert.equals(42, count_of(21))
      assert.equals(7, count_of(23))
    end)

    it("keeps a file whose days are not in the archive", function()
      -- Fetched while the clock was behind: an old name, but a day that is not archived yet.
      write_day(20, 3, 42)
      -- No usable timestamp: analytics skips the record, so its day never reached the archive.
      local path = storage.get_metric_dir(REPO, "views") .. "/" .. date_str(30) .. "T12-00-00.json"
      vim.fn.writefile({
        ('{"timestamp":null,"data":{"views":[{"timestamp":"%sT00:00:00Z","count":7,"uniques":1}]}}'):format(date_str(31)),
      }, path)
      write_day(21, 22, 5)

      local result, err = retention.compact_metric(REPO, "views", { cutoff_days = 15 })

      assert.is_nil(err)
      assert.equals(1, result.archived)
      assert.equals(1, result.deleted)
      assert.equals(1, vim.fn.filereadable(path))
      assert.equals(42, count_of(3))
      assert.equals(5, count_of(22))
    end)

    it("takes the finished day of a file synced in after an unfinished one was archived", function()
      -- An archive that exists for a long time, as on any machine that ran for more than two weeks.
      json.write(storage.get_metric_dir(REPO, "views") .. "/_archive.json", {
        timestamp = date_str(60) .. "T00:00:00Z",
        data = { views = { { timestamp = date_str(20) .. "T00:00:00Z", count = 1, uniques = 1 } } },
      })
      write_day(18, 20, 90)
      assert.equals(90, count_of(20))

      local result, err = retention.compact_metric(REPO, "views", { cutoff_days = 15 })

      assert.is_nil(err)
      assert.equals(1, result.deleted)
      assert.equals(0, result.archived)
      assert.equals(90, count_of(20))
    end)

    it("does not replace an archived day by a smaller number", function()
      json.write(storage.get_metric_dir(REPO, "views") .. "/_archive.json", {
        timestamp = date_str(60) .. "T00:00:00Z",
        data = { views = { { timestamp = date_str(20) .. "T00:00:00Z", count = 90, uniques = 9 } } },
      })
      write_day(20, 20, 2)

      retention.compact_metric(REPO, "views", { cutoff_days = 15 })

      assert.equals(90, count_of(20))
    end)

    it("takes the finished day also with an archive that is stamped with its creation time", function()
      write_day(20, 20, 1)
      retention.compact_metric(REPO, "views", { cutoff_days = 15 })
      local path = storage.get_metric_dir(REPO, "views") .. "/_archive.json"
      local archive = assert(json.read(path))
      archive.timestamp = date_str(0) .. "T00:00:00Z"
      json.write(path, archive)
      storage.invalidate(REPO, "views")

      write_day(18, 20, 90)
      retention.compact_metric(REPO, "views", { cutoff_days = 15 })

      assert.equals(0, #storage.list_metric_files(REPO, "views"))
      assert.equals(90, count_of(20))
    end)

    it("takes the finished day also right after the archive was created", function()
      write_day(20, 20, 1)
      retention.compact_metric(REPO, "views", { cutoff_days = 15 })
      assert.equals(1, count_of(20))

      write_day(18, 20, 90)
      retention.compact_metric(REPO, "views", { cutoff_days = 15 })

      assert.equals(0, #storage.list_metric_files(REPO, "views"))
      assert.equals(90, count_of(20))
    end)
  end)
end)

---@diagnostic disable: undefined-global

-- The two parts of retention.lua the suite above does not reach: the 24h rate
-- limit that lets the fetch cycle call it on every fetch, and the byte
-- formatter its notifications use.
describe("retention scheduling", function()
  local config, retention
  local tmp_dir

  ---Path of the tracking file maybe_run_all() rate-limits itself with.
  ---@return string
  local function last_run_path()
    return tmp_dir .. "/last_retention.json"
  end

  before_each(function()
    for _, name in ipairs({
      "github_stats.config",
      "github_stats.storage",
      "github_stats.analytics",
      "github_stats.retention",
    }) do
      package.loaded[name] = nil
    end

    tmp_dir = vim.fn.tempname()
    vim.fn.delete(tmp_dir, "rf")

    config = require("github_stats.config")
    config.init({ config_dir = tmp_dir, repos = { "user/a" } })
    retention = require("github_stats.retention")
  end)

  after_each(function()
    vim.fn.delete(tmp_dir, "rf")
  end)

  describe("maybe_run_all_async", function()
    it("hands the editor back between jobs and gives the same summary", function()
      local done, got
      retention.maybe_run_all_async(function(summary)
        done, got = true, summary
      end)
      assert.is_nil(done, "nothing ran inside the call itself")
      vim.wait(2000, function()
        return done
      end, 1)
      assert.is_true(done)
      assert.are.same(retention.run_all({ dry_run = true }).errors, got.errors)
      assert.equals(1, vim.fn.filereadable(last_run_path()))
    end)

    it("does not start a second run while one is going, nor inside 24 hours", function()
      local calls = {}
      retention.maybe_run_all_async(function(summary)
        calls[#calls + 1] = summary
      end)
      retention.maybe_run_all_async(function(summary)
        calls[#calls + 1] = summary or "skipped"
      end)
      vim.wait(2000, function()
        return #calls == 2
      end, 1)
      assert.equals("skipped", calls[1])
      assert.is_table(calls[2])
      local again
      retention.maybe_run_all_async(function(summary)
        again = summary or "skipped"
      end)
      assert.equals("skipped", again)
    end)
  end)

  describe("a job that throws", function()
    it("is reported, the run ends and the next one may start", function()
      local real = retention.compact_metric
      retention.compact_metric = function()
        error("boom")
      end
      local got
      retention.run_all_sliced({}, function(summary)
        got = summary
      end)
      vim.wait(2000, function()
        return got ~= nil
      end, 1)
      retention.compact_metric = real
      assert.is_not_nil(got)
      assert.is_truthy(got.errors["user/a/clones"])
    end)
  end)

  describe("maybe_run_all", function()
    it("runs on the first call and records when it did", function()
      local summary = retention.maybe_run_all()

      assert.is_not_nil(summary)
      assert.equals(1, vim.fn.filereadable(last_run_path()))
      local stamp = require("lib.nvim.fs.json").read(last_run_path())
      assert.is_true(stamp.timestamp <= os.time())
    end)

    it("does nothing again inside 24 hours", function()
      assert.is_not_nil(retention.maybe_run_all())

      assert.is_nil(retention.maybe_run_all())
    end)

    it("runs again once 24 hours have passed", function()
      require("lib.nvim.fs.json").write(last_run_path(), { timestamp = os.time() - (25 * 3600) })

      assert.is_not_nil(retention.maybe_run_all())
    end)

    it("is a no-op while retention is disabled, without writing a timestamp", function()
      config.init({ config_dir = tmp_dir, repos = { "user/a" }, retention = { enabled = false } })

      assert.is_nil(retention.maybe_run_all())
      assert.equals(0, vim.fn.filereadable(last_run_path()))
    end)

    it("uses the configured cutoff and prune windows", function()
      config.init({
        config_dir = tmp_dir,
        repos = { "user/a" },
        retention = { enabled = true, cutoff_days = 3, prune_days = 4 },
      })

      local seen
      local real_run_all = retention.run_all
      ---@diagnostic disable-next-line: duplicate-set-field
      retention.run_all = function(opts)
        seen = opts
        return real_run_all(opts)
      end

      retention.maybe_run_all()

      retention.run_all = real_run_all
      assert.equals(3, seen.cutoff_days)
      assert.equals(4, seen.prune_days)
    end)

    it("runs when the stamp lies in the future (the clock was set back)", function()
      require("lib.nvim.fs.json").write(last_run_path(), { timestamp = os.time() + 400 * 86400 })

      assert.is_not_nil(retention.maybe_run_all())
    end)

    it("runs when the stamp is no number, instead of raising at the end of every fetch", function()
      vim.fn.mkdir(tmp_dir, "p")
      vim.fn.writefile({ '{"timestamp":null}' }, last_run_path())

      assert.is_not_nil(retention.maybe_run_all())
    end)
  end)

  describe("format_bytes", function()
    it("scales from bytes through kilobytes to megabytes", function()
      assert.equals("0 B", retention.format_bytes(0))
      assert.equals("512 B", retention.format_bytes(512))
      assert.equals("1023 B", retention.format_bytes(1023))
      assert.equals("1.0 KB", retention.format_bytes(1024))
      assert.equals("1.5 KB", retention.format_bytes(1536))
      assert.equals("1.00 MB", retention.format_bytes(1024 * 1024))
      assert.equals("2.50 MB", retention.format_bytes(2.5 * 1024 * 1024))
    end)
  end)
end)
