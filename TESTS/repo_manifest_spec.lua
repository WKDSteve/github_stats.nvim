---@diagnostic disable: undefined-global, undefined-field
-- Specs for github_stats.repo_manifest (`<data>/repos.json`: which repositories were found, which are public, which
-- were renamed). The answers of GitHub are made up; `github_stats.api` is replaced in package.loaded, nothing leaves the
-- machine.

local NOW = os.time()
local HOUR = 3600

describe("repo_manifest", function()
  local manifest, config, tmp, json, real_api, answers, asked

  ---@param name string
  ---@param id integer
  ---@param extra table|nil
  local function repo(name, id, extra)
    return vim.tbl_extend("force", { name = name, id = id, fork = false, archived = false }, extra or {})
  end

  ---@param found table[]
  ---@param extra table|nil
  local function listing(found, extra)
    return { listing = vim.tbl_extend("force", { found = found, complete = { "acme" }, failed = {} }, extra or {}) }
  end

  ---@return string
  local function file_text()
    return table.concat(vim.fn.readfile(manifest.path()), "\n")
  end

  ---@param opts table|nil
  local function setup(opts)
    for _, name in ipairs({
      "github_stats.config",
      "github_stats.storage",
      "github_stats.analytics",
      "github_stats.retention",
      "github_stats.repo_manifest",
    }) do
      package.loaded[name] = nil
    end
    config = require("github_stats.config")
    assert(config.init(vim.tbl_extend("force", {
      config_dir = tmp,
      repos = {},
      watch_users = { "acme" },
      token_source = "file",
      token_file = tmp .. "/token",
    }, opts or {})))
    manifest = require("github_stats.repo_manifest")
  end

  before_each(function()
    json = require("lib.nvim.fs.json")
    tmp = vim.fn.tempname()
    vim.fn.mkdir(tmp, "p")
    vim.fn.writefile({ "made-up" }, tmp .. "/token")
    answers, asked = {}, {}
    real_api = package.loaded["github_stats.api"]
    package.loaded["github_stats.api"] = {
      get_visibility = function(name, cb)
        asked[#asked + 1] = name
        local a = answers[name] or { "failed" }
        cb(a[1], a[2])
      end,
    }
    setup()
  end)

  after_each(function()
    package.loaded["github_stats.api"] = real_api
    for _, name in ipairs({ "github_stats.config", "github_stats.storage", "github_stats.repo_manifest" }) do
      package.loaded[name] = nil
    end
    vim.fn.delete(tmp, "rf")
  end)

  describe("what is tracked", function()
    it("a machine that never lists itself tracks what the collector found", function()
      assert(manifest.record(listing({ repo("acme/one", 1), repo("acme/app", 2, { archived = true }) }), NOW))
      setup({ repos = { "globex/listed" } }) -- another session, as after a pull
      assert.same({ "globex/listed", "acme/app", "acme/one" }, config.get_repos())
    end)

    it("watch_exclude and watch_forks narrow what was found, never the explicit list", function()
      assert(manifest.record(listing({ repo("acme/one", 1), repo("acme/old", 2), repo("acme/fork", 3, { fork = true }) }), NOW))
      setup({ watch_exclude = { "old" }, watch_forks = false })
      assert.same({ "acme/one" }, config.get_repos())
      setup({ watch_exclude = { "old" }, watch_forks = false, repos = { "acme/old", "acme/fork" } })
      assert.same({ "acme/old", "acme/fork", "acme/one" }, config.get_repos())
      setup()
      assert.same({ "acme/fork", "acme/old", "acme/one" }, config.get_repos())
      -- the session's own listing is narrowed the same way
      setup({ watch_exclude = { "old" } })
      config.set_discovered_repos({ "acme/old", "acme/new" })
      assert.same({ "acme/new" }, config.get_repos())
    end)

    it("the two keys are known options, and unset ones are not written into a new config.json", function()
      setup({ watch_exclude = { "old" }, watch_forks = false })
      assert.same({}, config.issues())
      local written = assert(json.read(tmp .. "/config.json"))
      assert.is_nil(written.watch_exclude)
      assert.is_nil(written.watch_forks)
    end)

    it("a user no longer watched is not tracked through the file", function()
      assert(manifest.record(listing({ repo("acme/one", 1) }), NOW))
      setup({ watch_users = { "globex" } })
      assert.same({}, config.get_repos())
    end)

    it("a broken file leaves the explicit list alone", function()
      vim.fn.mkdir(tmp .. "/data", "p")
      vim.fn.writefile({ '{ "schema": 1, "repos": ' }, manifest.path())
      setup({ repos = { "globex/listed" } })
      assert.same({ "globex/listed" }, config.get_repos())
    end)
  end)

  describe("stars", function()
    local function stars()
      local entry = manifest.read()["acme/app"]
      return entry.stars, entry.public_at
    end

    it("are kept with the time of the answer; an answer without them is unknown, not 0", function()
      assert(manifest.record(listing({ repo("acme/app", 2, { stars = 0 }) }), NOW))
      assert.same({ 0, NOW }, { stars() })
      assert(manifest.record(listing({ repo("acme/app", 2) }), NOW + 60))
      assert.is_nil((stars()))
      assert(manifest.record(listing({ repo("acme/app", 2, { stars = -1 }) }), NOW + 120))
      assert.is_nil((stars()))
    end)

    it("alone do not rewrite the file more than once a day, and never get a time they were not true at", function()
      assert(manifest.record(listing({ repo("acme/app", 2, { stars = 5 }) }), NOW))
      assert(manifest.record(listing({ repo("acme/app", 2, { stars = 6 }) }), NOW + 3600))
      assert.same({ 5, NOW }, { stars() })
      assert(manifest.record(listing({ repo("acme/app", 2, { stars = 7 }) }), NOW + 21 * 3600))
      assert.same({ 7, NOW + 21 * 3600 }, { stars() })
    end)
  end)

  describe("is_public", function()
    it("is true only for a fresh answer", function()
      assert(manifest.record(listing({ repo("acme/one", 1) }), NOW))
      assert.is_true(manifest.is_public("acme/one", NOW + HOUR))
      assert.is_true(manifest.is_public("acme/one", NOW + 72 * HOUR))
      assert.is_false(manifest.is_public("acme/one", NOW + 73 * HOUR), "too old")
      assert.is_false(manifest.is_public("acme/one", NOW - 2 * HOUR), "from the future")
      assert.is_false(manifest.is_public("acme/unknown", NOW))
    end)

    it("needs the field: an entry without it, or with something else in it, is unknown", function()
      for _, value in ipairs({ vim.NIL, "yes", true, -5 }) do
        vim.fn.mkdir(tmp .. "/data", "p")
        vim.fn.writefile(
          { vim.json.encode({ schema = 1, repos = { ["acme/one"] = { id = 1, public_at = value } } }) },
          manifest.path()
        )
        setup()
        assert.same({ "acme/one" }, config.get_repos())
        assert.is_false(manifest.is_public("acme/one", NOW), vim.inspect(value))
      end
    end)

    it("ends with a failed listing, and comes back with the next good one", function()
      assert(manifest.record(listing({ repo("acme/one", 1) }), NOW))
      assert(manifest.record(listing({}, { complete = {}, failed = { "acme" } }), NOW + HOUR))
      assert.is_false(manifest.is_public("acme/one", NOW + HOUR))
      assert.same({ "acme/one" }, config.get_repos(), "it is still tracked")
      assert(manifest.record(listing({ repo("acme/one", 1) }), NOW + 2 * HOUR))
      assert.is_true(manifest.is_public("acme/one", NOW + 2 * HOUR))
    end)

    it("ends when the whole listing no longer names it, and its name leaves the file", function()
      assert(manifest.record(listing({ repo("acme/one", 1), repo("acme/two", 2) }), NOW))
      assert(manifest.record(listing({ repo("acme/two", 2) }), NOW + HOUR))
      assert.is_false(manifest.is_public("acme/one", NOW + HOUR))
      assert.is_nil(file_text():find("acme/one", 1, true))
      assert.is_true(manifest.is_public("acme/two", NOW + HOUR))
    end)

    it("ends for this session also when the file cannot be written", function()
      assert(manifest.record(listing({ repo("acme/one", 1) }), NOW))
      local real_write = json.write
      ---@diagnostic disable-next-line: duplicate-set-field
      json.write = function()
        return false, "disk full"
      end
      local ok, err = manifest.record({ private = { "acme/one" } }, NOW)
      json.write = real_write
      assert.is_false(ok)
      assert.matches("disk full", err)
      assert.is_false(manifest.is_public("acme/one", NOW))
    end)
  end)

  describe("check_explicit", function()
    ---@param repos string[]
    ---@param opts table|nil
    local function check(repos, opts)
      local done
      manifest.check_explicit(repos, opts or {}, function(ok, err)
        done = { ok = ok, err = err }
      end)
      assert.is_true(vim.wait(2000, function()
        return done ~= nil
      end, 5))
      return done
    end

    it("records the public ones and never writes the name of any other", function()
      answers["globex/open"] = { "public", repo("globex/open", 5) }
      answers["globex/secret"] = { "private" }
      answers["globex/gone"] = { "refused" }
      answers["globex/outage"] = { "failed" }
      assert.is_true(check({ "globex/open", "globex/secret", "globex/gone", "globex/outage" }).ok)

      assert.is_true(manifest.is_public("globex/open"))
      for _, name in ipairs({ "secret", "gone", "outage" }) do
        assert.is_false(manifest.is_public("globex/" .. name), name)
        assert.is_nil(file_text():find(name, 1, true), name)
      end
    end)

    it("takes a repository that became private out of the file", function()
      answers["globex/open"] = { "public", repo("globex/open", 5) }
      check({ "globex/open" })
      answers["globex/open"] = { "private" }
      check({ "globex/open" }, { force = true })
      assert.is_false(manifest.is_public("globex/open"))
      assert.is_nil(file_text():find("globex/open", 1, true))
    end)

    it("a failed check ends what was confirmed before", function()
      answers["globex/open"] = { "public", repo("globex/open", 5) }
      check({ "globex/open" })
      answers["globex/open"] = { "failed" }
      check({ "globex/open" }, { force = true })
      assert.is_false(manifest.is_public("globex/open"))
    end)

    it("asks once a day, not at every cycle, and not about what a listing answered", function()
      answers["globex/open"] = { "public", repo("globex/open", 5) }
      answers["globex/secret"] = { "private" }
      check({ "globex/open", "globex/secret" })
      check({ "globex/open", "globex/secret" })
      assert.equals(2, #asked)
      check({ "globex/open" }, { force = true, listing = { found = { repo("globex/open", 5) }, complete = {}, failed = {} } })
      assert.equals(2, #asked)
    end)

    it("asks nothing without a token", function()
      vim.fn.delete(tmp .. "/token")
      check({ "globex/open" })
      assert.equals(0, #asked)
    end)
  end)

  describe("the file", function()
    it("is not written again for a confirmation of the same day", function()
      assert(manifest.record(listing({ repo("acme/one", 1) }), NOW))
      local before = file_text()
      assert(manifest.record(listing({ repo("acme/one", 1) }), NOW + HOUR))
      assert.equals(before, file_text())
      assert(manifest.record(listing({ repo("acme/one", 1) }), NOW + 24 * HOUR))
      assert.are_not.equal(before, file_text())
    end)

    it("is copied aside when it is broken, before a new one takes its place", function()
      vim.fn.mkdir(tmp .. "/data", "p")
      vim.fn.writefile({ "{ half a file" }, manifest.path())
      assert(manifest.record(listing({ repo("acme/one", 1) }), NOW))
      assert.same({ "{ half a file" }, vim.fn.readfile(manifest.path() .. ".corrupt"))
      assert.is_true(manifest.is_public("acme/one", NOW))
    end)

    it("of a newer plugin is neither used nor written over", function()
      vim.fn.mkdir(tmp .. "/data", "p")
      local text = vim.json.encode({ schema = 2, repos = { ["acme/one"] = { public_at = NOW } } })
      vim.fn.writefile({ text }, manifest.path())
      assert.is_false((manifest.record(listing({ repo("acme/one", 1) }), NOW)))
      assert.equals(text, file_text())
      assert.is_false(manifest.is_public("acme/one", NOW))
    end)
  end)

  describe("a renamed repository", function()
    ---@param name string
    ---@param file string
    ---@param days table<string, integer>
    local function write_views(name, file, days)
      local views = {}
      for date, count in pairs(days) do
        views[#views + 1] = { timestamp = date .. "T00:00:00Z", count = count, uniques = 1 }
      end
      local dir = require("github_stats.storage").get_metric_dir(name, "views")
      local stamp = file == "_archive" and "1970-01-01T00:00:00Z" or (file:sub(1, 10) .. "T04:00:00Z")
      assert(json.write(dir .. "/" .. file .. ".json", { timestamp = stamp, data = { views = views } }))
    end

    ---@param name string
    ---@return table<string, integer>
    local function views_of(name)
      local stats = assert(require("github_stats.analytics").query_metric({ repo = name, metric = "views", time_range = "all" }))
      local out = {}
      for date, day in pairs(stats.daily_breakdown) do
        out[date] = day.count
      end
      return out
    end

    it("keeps its older names, through a second rename and back", function()
      assert(manifest.record(listing({ repo("acme/a", 1) }), NOW))
      assert(manifest.record(listing({ repo("acme/b", 1) }), NOW))
      assert.same({ "acme/a" }, manifest.previous_names("acme/b"))
      assert(manifest.record(listing({ repo("acme/c", 1) }), NOW))
      assert.same({ "acme/b", "acme/a" }, manifest.previous_names("acme/c"))
      assert(manifest.record(listing({ repo("acme/a", 1) }), NOW))
      assert.same({ "acme/c", "acme/b" }, manifest.previous_names("acme/a"))
      assert.same({ "acme/a" }, config.get_repos())
    end)

    it("is no rename when only the case differs, or when another repository has the name now", function()
      assert(manifest.record({ public = { repo("Acme/A", 1) }, listing = listing({ repo("acme/a", 1) }).listing }, NOW))
      assert.same({}, manifest.previous_names("acme/a"))
      assert.same({}, manifest.previous_names("Acme/A"))

      assert(manifest.record(listing({ repo("acme/b", 1) }), NOW))
      assert(manifest.record(listing({ repo("acme/b", 1), repo("acme/a", 9), repo("Acme/A", 9) }), NOW))
      assert.same({}, manifest.previous_names("acme/b"))
    end)

    for how, news in pairs({
      ["turns private"] = function()
        return { private = { "acme/new" } }
      end,
      ["is missing from a whole listing"] = function()
        return listing({ repo("acme/other", 2) })
      end,
    }) do
      it("loses the time before the rename when it " .. how .. ", also once it is public again; the files stay", function()
        write_views("acme/old", "2020-02-03T04-00-00", { ["2020-02-01"] = 7 })
        write_views("acme/new", "2020-02-04T04-00-00", { ["2020-02-03"] = 3 })
        assert(manifest.record(listing({ repo("acme/old", 1) }), NOW))
        assert(manifest.record(listing({ repo("acme/new", 1) }), NOW))
        assert.same({ ["2020-02-01"] = 7, ["2020-02-03"] = 3 }, views_of("acme/new"))

        assert(manifest.record(news(), NOW))
        assert.is_nil(file_text():find("acme/new", 1, true))
        assert.is_nil(file_text():find("acme/old", 1, true))
        assert(manifest.record(listing({ repo("acme/new", 1) }), NOW))
        assert.same({ ["2020-02-03"] = 3 }, views_of("acme/new"))
        local dir = require("github_stats.storage").get_metric_dir("acme/old", "views")
        assert.same({ "2020-02-03T04-00-00.json" }, vim.fn.readdir(dir))
      end)
    end

    it("goes on with the history of its old name, whose folder is only read", function()
      write_views("acme/old", "_archive", { ["2020-01-01"] = 5, ["2020-01-02"] = 6 })
      write_views("acme/old", "2020-02-03T04-00-00", { ["2020-02-01"] = 7, ["2020-02-02"] = 1 })
      write_views("acme/new", "2020-02-04T04-00-00", { ["2020-02-02"] = 9, ["2020-02-03"] = 3 })
      assert(manifest.record(listing({ repo("acme/old", 1) }), NOW))
      assert(manifest.record(listing({ repo("acme/new", 1) }), NOW))

      local whole = { ["2020-01-01"] = 5, ["2020-01-02"] = 6, ["2020-02-01"] = 7, ["2020-02-02"] = 9, ["2020-02-03"] = 3 }
      assert.same(whole, views_of("acme/new"))

      local old_dir = require("github_stats.storage").get_metric_dir("acme/old", "views")
      local before = vim.fn.readdir(old_dir)
      local result, err = require("github_stats.retention").compact_metric("acme/new", "views")
      assert.is_nil(err)
      assert.equals(5, result.archived)
      assert.equals(1, result.deleted)
      assert.same(before, vim.fn.readdir(old_dir), "nothing below the old name is deleted")
      assert.same(whole, views_of("acme/new"))

      -- The new archive now holds it all: also without the link nothing is missing.
      vim.fn.delete(manifest.path())
      require("github_stats.storage").invalidate()
      assert.same(whole, views_of("acme/new"))
    end)

    it("is not archived past a file of the old name that cannot be read", function()
      write_views("acme/new", "2020-02-04T04-00-00", { ["2020-02-03"] = 3 })
      local old_dir = require("github_stats.storage").get_metric_dir("acme/old", "views")
      vim.fn.mkdir(old_dir, "p")
      vim.fn.writefile({ "{ broken" }, old_dir .. "/2020-02-03T04-00-00.json")
      assert(manifest.record(listing({ repo("acme/old", 1) }), NOW))
      assert(manifest.record(listing({ repo("acme/new", 1) }), NOW))
      local result, err = require("github_stats.retention").compact_metric("acme/new", "views")
      assert.is_truthy(err)
      assert.equals(0, result.deleted)
    end)
  end)
end)
