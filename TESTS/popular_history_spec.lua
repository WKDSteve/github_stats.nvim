---@diagnostic disable: undefined-global, undefined-field, need-check-nil
-- Specs for github_stats.popular_history (first/last seen of referrers and paths) and for retention
-- taking snapshots in before it deletes them. All names are made up.

local REPO = "acme/app"
local DAY = 86400

describe("popular_history", function()
  local tmp, config, storage, history, retention, analytics, json

  local MODULES = {
    "github_stats.config",
    "github_stats.storage",
    "github_stats.analytics",
    "github_stats.popular_history",
    "github_stats.repo_manifest",
    "github_stats.retention",
    "github_stats.digest",
  }

  local function fresh_modules()
    for _, name in ipairs(MODULES) do
      package.loaded[name] = nil
    end
    config = require("github_stats.config")
    config.init({ config_dir = tmp, repos = { REPO }, digest_dir = tmp .. "/digests", background = { enabled = false } })
    storage = require("github_stats.storage")
    history = require("github_stats.popular_history")
    retention = require("github_stats.retention")
    analytics = require("github_stats.analytics")
  end

  before_each(function()
    tmp = vim.fn.tempname()
    json = require("lib.nvim.fs.json")
    fresh_modules()
  end)

  after_each(function()
    vim.fn.delete(tmp, "rf")
    for _, name in ipairs(MODULES) do
      package.loaded[name] = nil
    end
  end)

  ---@param ago integer
  ---@return string
  local function day(ago)
    return tostring(os.date("!%Y-%m-%d", os.time() - ago * DAY))
  end

  ---@param ago integer
  ---@param names table<string, integer>
  ---@param metric? string
  ---@param repo? string
  ---@return string path
  local function snapshot(ago, names, metric, repo)
    metric = metric or "referrers"
    local data = {}
    for name, count in pairs(names) do
      data[#data + 1] = { [metric == "paths" and "path" or "referrer"] = name, title = name, count = count, uniques = 1 }
    end
    local path = storage.get_metric_dir(repo or REPO, metric) .. "/" .. day(ago) .. "T04-00-00.json"
    assert(json.write(path, { timestamp = day(ago) .. "T04:00:00Z", data = data }))
    storage.invalidate()
    return path
  end

  local function exists(path)
    return vim.uv.fs_stat(path) ~= nil
  end

  describe("retention", function()
    it("keeps first and last day of a referrer whose snapshots it deletes", function()
      local old = snapshot(40, { ["a.example"] = 5 })
      snapshot(30, { ["a.example"] = 9, ["b.example"] = 1 })
      snapshot(1, { ["b.example"] = 2 })

      local result, err = retention.prune_metric(REPO, "referrers", { prune_days = 15 })
      assert.is_nil(err)
      assert.equals(2, result.deleted)
      assert.is_false(exists(old))

      fresh_modules()
      local h = history.read(REPO, "referrers")
      assert.equals(day(40), h.since)
      assert.same({ first = day(40), last = day(30), count = 9, uniques = 1 }, h.seen["a.example"])
      assert.same({ first = day(30), last = day(1), count = 2, uniques = 1 }, h.seen["b.example"])
    end)

    it("takes the young snapshots in as well: another version may delete them", function()
      local path = snapshot(3, { ["a.example"] = 5 })
      retention.prune_metric(REPO, "referrers", { prune_days = 15 })
      assert.is_true(exists(path))
      vim.fn.delete(path)
      storage.invalidate()
      assert.equals(day(3), history.read(REPO, "referrers").seen["a.example"].first)
    end)

    for what, content in pairs({
      ["broken"] = "{ not json",
      ["empty"] = "",
      ["of unknown shape"] = '{ "schema": 1, "seen": { "a": 1 }, "snapshots": {} }',
      ["of a newer version"] = '{ "schema": 99, "seen": {}, "snapshots": {} }',
    }) do
      it("deletes nothing while the history file is " .. what .. ", and leaves its bytes alone", function()
        local old = snapshot(40, { ["a.example"] = 5 })
        snapshot(1, { ["b.example"] = 2 })
        local file = history.path(REPO, "referrers")
        vim.fn.writefile({ content }, file, "b")

        local result, err = retention.prune_metric(REPO, "referrers", { prune_days = 15 })
        assert.equals(0, result.deleted)
        assert.is_string(err)
        assert.is_true(exists(old))
        assert.same({ content }, vim.fn.readfile(file, "b"))
      end)
    end

    it("deletes nothing while a snapshot is broken, and still keeps what the others say", function()
      local old = snapshot(40, { ["a.example"] = 5 })
      snapshot(1, { ["b.example"] = 2 })
      local bad = storage.get_metric_dir(REPO, "referrers") .. "/" .. day(30) .. "T04-00-00.json"
      vim.fn.writefile({ "{ cut off" }, bad)

      local result, err = retention.prune_metric(REPO, "referrers", { prune_days = 15 })
      assert.equals(0, result.deleted)
      assert.is_truthy(err:find("unreadable", 1, true))
      assert.is_true(exists(old))
      assert.is_true(exists(bad))
      assert.equals(day(40), json.read(history.path(REPO, "referrers")).seen["a.example"].first)
    end)

    it("deletes nothing when the history could not be written", function()
      local old = snapshot(40, { ["a.example"] = 5 })
      snapshot(1, { ["b.example"] = 2 })
      local real = json.write
      json.write = function()
        return false, "disk full"
      end
      local ok, result, err = pcall(retention.prune_metric, REPO, "referrers", { prune_days = 15 })
      json.write = real
      assert.is_true(ok, tostring(result))
      assert.equals(0, result.deleted)
      assert.equals("disk full", err)
      assert.is_true(exists(old))
    end)

    it("changes nothing on a dry run", function()
      local old = snapshot(40, { ["a.example"] = 5 })
      snapshot(1, { ["b.example"] = 2 })
      assert.equals(1, retention.prune_metric(REPO, "referrers", { prune_days = 15, dry_run = true }).deleted)
      assert.is_true(exists(old))
      assert.is_false(exists(history.path(REPO, "referrers")))
    end)
  end)

  describe("merging", function()
    it("does not depend on the order, nor on taking the same snapshot in twice", function()
      local records = {}
      for i, ago in ipairs({ 60, 45, 44, 31, 30, 16, 2, 1 }) do
        records[i] = {
          timestamp = day(ago) .. "T04:00:00Z",
          data = {
            { referrer = "r" .. (i % 3), count = (i * 7) % 5, uniques = i },
            { referrer = "x" .. i, count = 1, uniques = 1 },
          },
        }
      end
      -- same second, different content
      records[#records + 1] = { timestamp = records[3].timestamp, data = { { referrer = "other", count = 3, uniques = 1 } } }

      local function build(order)
        local h = { seen = {}, snapshots = {} }
        for _, i in ipairs(order) do
          assert.is_true(history.add(h, "referrers", records[i]))
        end
        return h
      end
      local expected = build({ 1, 2, 3, 4, 5, 6, 7, 8, 9 })
      assert.same(expected, build({ 9, 8, 7, 6, 5, 4, 3, 2, 1 }))
      assert.same(expected, build({ 4, 9, 1, 7, 3, 3, 8, 2, 6, 5, 1 }))
      assert.same(expected, history.merge(build({ 5, 6, 9 }), build({ 8, 1, 2, 3, 4, 7 })))
    end)

    it("keeps one whole snapshot per 14 days", function()
      for ago = 1, 42 do
        snapshot(ago, { ["a.example"] = ago })
      end
      local count = vim.tbl_count(history.read(REPO, "referrers").snapshots)
      assert.is_true(count == 3 or count == 4, tostring(count))
    end)

    it("reads the history of a renamed repository's old name along", function()
      snapshot(20, { ["a.example"] = 5 }, "referrers", "acme/old")
      snapshot(1, { ["a.example"] = 2, ["b.example"] = 1 })
      vim.fn.writefile(
        { '{ "schema": 1, "repos": { "acme/app": { "id": 1, "previous": ["acme/old"] } } }' },
        require("github_stats.repo_manifest").path()
      )
      storage.invalidate()
      local h = history.read(REPO, "referrers")
      assert.equals(day(20), h.since)
      assert.equals(day(20), h.seen["a.example"].first)
    end)
  end)

  describe("new", function()
    local function new_ones()
      local names = {}
      for _, item in ipairs((analytics.get_top_referrers(REPO, 10))) do
        if item.is_new then
          names[#names + 1] = item.referrer
        end
      end
      table.sort(names)
      return names
    end

    it("is nothing on the first snapshot of a repository", function()
      snapshot(1, { ["a.example"] = 5 })
      assert.same({}, new_ones())
    end)

    it("is a referrer first seen within the last 7 days", function()
      snapshot(20, { ["a.example"] = 5 })
      snapshot(7, { ["a.example"] = 5, ["week.example"] = 1 })
      snapshot(6, { ["a.example"] = 5, ["week.example"] = 1, ["b.example"] = 1 })
      snapshot(0, { ["a.example"] = 5, ["week.example"] = 1, ["b.example"] = 1, ["c.example"] = 1 })
      assert.same({ "b.example", "c.example" }, new_ones())
    end)

    it("is not one that was there before, was gone, and came back after its snapshots were deleted", function()
      snapshot(60, { ["x.example"] = 1 })
      snapshot(50, { ["back.example"] = 5 })
      snapshot(20, { ["x.example"] = 1 })
      retention.prune_metric(REPO, "referrers", { prune_days = 15 })
      snapshot(0, { ["back.example"] = 5, ["x.example"] = 1 })
      retention.prune_metric(REPO, "referrers", { prune_days = 15 })
      assert.same({}, new_ones())
    end)

    it("does not read what the history file already holds", function()
      for ago = 30, 1, -1 do
        snapshot(ago, { ["a.example"] = 5 })
      end
      retention.prune_metric(REPO, "referrers", { prune_days = 400 })
      snapshot(0, { ["a.example"] = 5, ["b.example"] = 1 })

      local real, reads = json.read, 0
      json.read = function(path)
        reads = reads + (path:find("/referrers/", 1, true) and 1 or 0)
        return real(path)
      end
      local ok, names = pcall(history.new_in_latest, REPO, "referrers")
      json.read = real
      assert.is_true(ok, tostring(names))
      assert.same({ "b.example" }, names)
      assert.is_true(reads <= 3, reads .. " snapshots read")
    end)

    it("is nothing while the history file is broken: what was there before is unknown", function()
      snapshot(20, { ["a.example"] = 5 })
      snapshot(0, { ["b.example"] = 1 })
      vim.fn.writefile({ "{ broken" }, history.path(REPO, "referrers"))
      assert.same({}, new_ones())
    end)
  end)

  describe("foreign text", function()
    -- ESC sequence, newline, C1 control, bidi override, zero-width space, NUL
    local NASTY = "evil\27[31m\n\194\155x\226\128\174y\226\128\139z\0.example"

    local function harmless(text)
      return not text:find("[%z\1-\31\127]")
        and not text:find("\194[\128-\159]")
        and not text:find("\226\128[\139-\143\168-\174]")
    end

    it("is cleaned in the history file, and the stored fetch stays as GitHub sent it", function()
      local raw = snapshot(1, { [NASTY] = 5 })
      retention.prune_metric(REPO, "referrers", { prune_days = 15 })
      for name in pairs(json.read(history.path(REPO, "referrers")).seen) do
        assert.is_true(harmless(name))
      end
      assert.equals(NASTY, json.read(raw).data[1].referrer)
    end)

    it("does not swallow an entry when two different ones read the same", function()
      snapshot(20, { ["a\1.example"] = 5 })
      snapshot(1, { ["a\1.example"] = 5, ["a\2.example"] = 4, ["a?.example"] = 3 })
      retention.prune_metric(REPO, "referrers", { prune_days = 15 })

      assert.equals(3, vim.tbl_count(json.read(history.path(REPO, "referrers")).seen))
      assert.equals(3, #assert(require("github_stats.digest").build(REPO)).referrers)
      local list = analytics.get_top_referrers(REPO, 10)
      assert.same({ false, true, true }, { list[1].is_new, list[2].is_new, list[3].is_new })
    end)
  end)
end)
