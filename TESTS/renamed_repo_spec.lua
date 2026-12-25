---@diagnostic disable: undefined-global, undefined-field, need-check-nil
-- A repository renamed a moment ago, with nothing stored below its new name yet: all it has is the history of the old
-- one, and every date anybody shows or writes must be the real one. Names and numbers are made up.

local OLD, NEW = "acme/old", "acme/new"

describe("a repository just renamed", function()
  local tmp, json, storage, digest, analytics
  local MODULES = {
    "github_stats.config",
    "github_stats.storage",
    "github_stats.analytics",
    "github_stats.repo_manifest",
    "github_stats.popular_history",
    "github_stats.retention",
    "github_stats.digest",
    "github_stats.traffic_export",
  }

  local function day(ago)
    return tostring(os.date("!%Y-%m-%d", os.time() - ago * 86400))
  end

  ---@param metric string
  ---@param ago integer
  ---@param data table
  local function store(metric, ago, data)
    local path = storage.get_metric_dir(OLD, metric) .. "/" .. day(ago) .. "T04-00-00.json"
    assert(json.write(path, { timestamp = day(ago) .. "T04:00:00Z", data = data }))
  end

  before_each(function()
    tmp = vim.fn.tempname()
    json = require("lib.nvim.fs.json")
    for _, name in ipairs(MODULES) do
      package.loaded[name] = nil
    end
    require("github_stats.config").init({ config_dir = tmp, repos = { NEW }, digest_dir = tmp .. "/digests" })
    storage = require("github_stats.storage")
    analytics = require("github_stats.analytics")
    digest = require("github_stats.digest")

    assert(json.write(storage.get_metric_dir(OLD, "views") .. "/_archive.json", {
      timestamp = "1970-01-01T00:00:00Z",
      data = { views = { { timestamp = day(30) .. "T00:00:00Z", count = 5, uniques = 1 } } },
    }))
    store("views", 2, { views = { { timestamp = day(3) .. "T00:00:00Z", count = 7, uniques = 2 } } })
    store("referrers", 20, { { referrer = "a.example", count = 3, uniques = 1 } })
    store(
      "referrers",
      2,
      { { referrer = "a.example", count = 3, uniques = 1 }, { referrer = "b.example", count = 2, uniques = 1 } }
    )
    store("paths", 2, { { path = "/acme/old", title = "old", count = 3, uniques = 1 } })
    assert(json.write(tmp .. "/data/repos.json", {
      schema = 1,
      repos = { [NEW] = { id = 1, public_at = os.time(), previous = { OLD } } },
    }))
    storage.invalidate()
  end)

  after_each(function()
    vim.fn.delete(tmp, "rf")
    for _, name in ipairs(MODULES) do
      package.loaded[name] = nil
    end
  end)

  ---@param text string
  local function no_made_up_date(text)
    assert.is_nil(text:find("%d%d%d%d%d%-%d%d%-%d%d"), text)
    assert.is_nil(text:find("1970-", 1, true), text)
  end

  it("has the real time in every stored record", function()
    for metric, ago in pairs({ views = 2, referrers = 2, paths = 2 }) do
      local records = storage.read_metric_history(NEW, metric)
      assert.equals(day(ago) .. "T04:00:00Z", records[#records].timestamp)
      no_made_up_date(records[#records].timestamp)
    end
  end)

  it("shows the real days and the newest snapshot", function()
    local stats = analytics.query_metric({ repo = NEW, metric = "views", time_range = "all" })
    assert.same({ day(30), day(3), 12 }, { stats.period_start, stats.period_end, stats.total_count })
    assert.equals(2, #analytics.get_top_referrers(NEW, 10))
    assert.equals("/acme/old", analytics.get_top_paths(NEW, 10)[1].path)
  end)

  it("has a digest that says when the data is from, and is not out of date after it was written", function()
    assert.is_true((digest.stale()))
    assert.same({}, digest.write_all().errors)
    local text = table.concat(vim.fn.readfile(digest.digest_file(NEW)), "\n")
    no_made_up_date(text)
    local d = vim.json.decode(text)
    assert.equals(day(2) .. "T04:00:00Z", d.fetched)
    assert.same({ from = day(30), to = day(3) }, d.span)
    assert.is_false((digest.stale()))
  end)

  it("has the real days in the history of its referrers, and knows the new one", function()
    local history = require("github_stats.popular_history")
    local h = history.read(NEW, "referrers")
    assert.equals(day(20), h.since)
    assert.equals(day(2), h.seen["b.example"].first)
    no_made_up_date(vim.json.encode(h))
    assert.same({ "b.example" }, history.new_in_latest(NEW, "referrers"))

    -- the first own snapshot, and retention writing the file
    assert(json.write(storage.get_metric_dir(NEW, "referrers") .. "/" .. day(0) .. "T04-00-00.json", {
      timestamp = day(0) .. "T04:00:00Z",
      data = { { referrer = "a.example", count = 3, uniques = 1 } },
    }))
    local _, err = require("github_stats.retention").prune_metric(NEW, "referrers", { prune_days = 15 })
    assert.is_nil(err)
    local text = table.concat(vim.fn.readfile(history.path(NEW, "referrers")), "\n")
    no_made_up_date(text)
    assert.equals(day(20), vim.json.decode(text).since)
  end)

  it("has the real dates in the export", function()
    assert.same({}, digest.write_all().errors)
    local text = table.concat(vim.fn.readfile(require("github_stats.traffic_export").path()), "\n")
    no_made_up_date(text)
    local repo = vim.json.decode(text).repos[1]
    assert.equals(NEW, repo.repo)
    assert.equals(day(2) .. "T04:00:00Z", repo.fetched)
    assert.same({ from = day(30), to = day(3) }, repo.span)
    assert.is_nil(repo.referrers[1].first_seen)
    assert.same({ day(2), true }, { repo.referrers[2].first_seen, repo.referrers[2].new })
    assert.is_nil(text:find(OLD .. '"', 1, true) and text:find('"repo":"' .. OLD, 1, true))
  end)

  it("keeps the real days when retention folds them into its own archive", function()
    require("github_stats.retention").compact_metric(NEW, "views")
    local text = table.concat(vim.fn.readfile(storage.get_metric_dir(NEW, "views") .. "/_archive.json"), "\n")
    assert.is_nil(text:find("%d%d%d%d%d%-%d%d%-%d%d"))
    assert.is_truthy(text:find(day(30), 1, true))
    storage.invalidate()
    assert.equals(12, analytics.query_metric({ repo = NEW, metric = "views", time_range = "all" }).total_count)
  end)
end)
