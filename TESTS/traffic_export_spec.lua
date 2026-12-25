---@diagnostic disable: undefined-global, undefined-field, need-check-nil
-- Specs for github_stats.traffic_export (`github-traffic/1`): only what GitHub calls public right now gets into the
-- file. Repositories, numbers and the token are made up. TESTS/golden/github-traffic-1 is a document readers can test
-- against; it is compared here value by value.

local ROOT = vim.fn.getcwd()
local NOW = 1798178400 -- 2026-12-25T06:00:00Z
local HOUR = 3600

describe("traffic_export", function()
  local tmp, config, export, json, digest

  local MODULES = {
    "github_stats.config",
    "github_stats.storage",
    "github_stats.analytics",
    "github_stats.popular_history",
    "github_stats.repo_manifest",
    "github_stats.digest",
    "github_stats.traffic_export",
  }

  local function reload(repos)
    for _, name in ipairs(MODULES) do
      package.loaded[name] = nil
    end
    config = require("github_stats.config")
    config.init({ config_dir = tmp .. "/cfg", repos = repos, digest_dir = tmp .. "/digests" })
    digest = require("github_stats.digest")
    export = require("github_stats.traffic_export")
  end

  before_each(function()
    tmp = vim.fn.tempname()
    json = require("lib.nvim.fs.json")
  end)

  after_each(function()
    vim.fn.delete(tmp, "rf")
    for _, name in ipairs(MODULES) do
      package.loaded[name] = nil
    end
  end)

  local function windows(n)
    return { d7 = { count = n, uniques = n }, d30 = { count = 3 * n, uniques = 2 * n }, d90 = { count = 5 * n, uniques = 3 * n } }
  end

  ---@param repo string
  ---@param views integer
  ---@param more? table
  local function write_digest(repo, views, more)
    local d = vim.tbl_extend("force", {
      schema = 1,
      repo = repo,
      generated = "2026-12-25T05:00:00Z",
      fetched = "2026-12-25T04:23:00Z",
      span = { from = "2026-10-01", to = "2026-12-24" },
      views = windows(views),
      clones = windows(100),
      daily = { views = {}, clones = {} },
    }, more or {})
    assert(json.write(digest.digest_file(repo), d))
  end

  ---@param entries table<string, table>
  local function write_manifest(entries)
    local repos = next(entries) and entries or vim.empty_dict()
    assert(json.write(config.get_storage_root() .. "/repos.json", { schema = 1, repos = repos }))
  end

  local function names(doc)
    return vim.tbl_map(function(r)
      return r.repo
    end, doc.repos)
  end

  local function on_disk()
    local fd = io.open(export.path(), "rb")
    local text = fd and fd:read("*a") or nil
    if fd then
      fd:close()
    end
    return text
  end

  ---The checks of JSON Schema that github-traffic/1 uses.
  local function violations(schema, value, root, at, out)
    out, at, root = out or {}, at or "$", root or schema
    if schema["$ref"] then
      violations(root["$defs"][schema["$ref"]:match("[^/]+$")], value, root, at, out)
    end
    local function bad(what)
      out[#out + 1] = at .. ": " .. what
    end
    if schema.const ~= nil and value ~= schema.const then
      bad("not " .. tostring(schema.const))
    end
    local kind = schema.type
    if type(kind) == "table" then
      if value == vim.NIL and vim.tbl_contains(kind, "null") then
        return out
      end
      kind = kind[1]
    end
    if kind == "object" then
      if type(value) ~= "table" or (next(value) ~= nil and vim.islist(value)) then
        bad("no object")
        return out
      end
      for _, key in ipairs(schema.required or {}) do
        if value[key] == nil then
          bad("lacks " .. key)
        end
      end
      for key, item in pairs(value) do
        local sub = schema.properties[key]
        if sub then
          violations(sub, item, root, at .. "." .. key, out)
        elseif schema.additionalProperties == false then
          bad("unknown " .. key)
        end
      end
    elseif kind == "array" then
      if type(value) ~= "table" or not vim.islist(value) then
        bad("no array")
        return out
      end
      for i, item in ipairs(value) do
        violations(schema.items, item, root, at .. "[" .. i .. "]", out)
      end
    elseif kind == "string" then
      if type(value) ~= "string" or (schema.pattern and vim.fn.match(value, "\\v\\C" .. schema.pattern) < 0) then
        bad("no string, or not " .. tostring(schema.pattern))
      end
    elseif kind == "integer" or kind == "number" then
      if type(value) ~= "number" or (kind == "integer" and value % 1 ~= 0) or (schema.minimum and value < schema.minimum) then
        bad("no " .. kind)
      end
    elseif kind == "boolean" and type(value) ~= "boolean" then
      bad("no boolean")
    end
    return out
  end

  describe("who is in it", function()
    local REPOS = {
      "acme/public",
      "acme/secret-private",
      "acme/secret-unknown",
      "acme/secret-stale",
      "acme/secret-future",
    }

    before_each(function()
      reload(REPOS)
      for i, repo in ipairs(REPOS) do
        write_digest(repo, i)
      end
      -- secret-private is not in the manifest at all; secret-unknown has no field (also what a failed check leaves)
      write_manifest({
        ["acme/public"] = { id = 1, public_at = NOW - HOUR, stars = 3 },
        ["acme/secret-unknown"] = { id = 3, stars = 3 },
        ["acme/secret-stale"] = { id = 4, public_at = NOW - 73 * HOUR },
        ["acme/secret-future"] = { id = 5, public_at = NOW + 48 * HOUR },
      })
    end)

    it("is the public repository alone; of the others there is a number and no name", function()
      assert.equals("written", (export.write(NOW)))
      local text = on_disk()
      local doc = vim.json.decode(text)
      assert.same({ "acme/public" }, names(doc))
      assert.equals(4, doc.excluded)
      assert.is_nil(text:find("secret", 1, true))
    end)

    for what, content in pairs({
      missing = false,
      broken = "{ not json",
      ["of a newer version"] = '{ "schema": 9, "repos": { "acme/public": { "public_at": ' .. NOW .. " } } }",
    }) do
      it("is nobody while repos.json is " .. what, function()
        local path = config.get_storage_root() .. "/repos.json"
        vim.fn.delete(path)
        if content then
          vim.fn.writefile({ content }, path)
        end
        local doc = export.build(NOW)
        assert.same({}, doc.repos)
        assert.equals(#REPOS, doc.excluded)
      end)
    end

    it("changes when a public repository turns private: its name is gone from the file", function()
      export.write(NOW)
      assert.is_truthy(on_disk():find("acme/public", 1, true))

      require("github_stats.repo_manifest").record({ private = { "acme/public" } }, NOW)
      assert.equals("written", (export.write(NOW)))
      local doc = vim.json.decode(on_disk())
      assert.same({}, doc.repos)
      assert.equals(#REPOS, doc.excluded)
      assert.is_nil(on_disk():find("acme", 1, true))
    end)

    it("ends by itself when nobody confirms it any more", function()
      export.write(NOW)
      assert.equals("2026-12-28T05:00:00Z", vim.json.decode(on_disk()).valid_until)
      export.write(NOW + 72 * HOUR)
      assert.is_nil(on_disk():find("acme/public", 1, true))
    end)

    it("takes an old file away when the new one cannot be written, and names nobody in the error", function()
      export.write(NOW)
      write_manifest({})
      local real = package.loaded["lib.nvim.fs.write.atomic"]
      package.loaded["lib.nvim.fs.write.atomic"] = function()
        return false, "disk full"
      end
      local ok, outcome, err = pcall(export.write, NOW)
      package.loaded["lib.nvim.fs.write.atomic"] = real
      assert.is_true(ok, tostring(outcome))
      assert.equals("error", outcome)
      assert.equals("disk full", err)
      assert.is_nil(on_disk())
    end)

    it("follows the digests", function()
      write_manifest({ ["acme/public"] = { id = 1, public_at = os.time() } })
      assert.same({}, digest.write_all().errors)
      assert.same({ "acme/public" }, names(vim.json.decode(on_disk())))
    end)
  end)

  it("holds no token, no folder of this machine, and nothing a digest carries beyond the contract", function()
    reload({ "acme/public" })
    write_digest("acme/public", 1, { token = "ghp_made_up", path = tmp, note = "surplus" })
    write_manifest({ ["acme/public"] = { id = 1, public_at = NOW, previous = { "acme/old-name" } } })
    export.write(NOW)
    local text = on_disk()
    for _, needle in ipairs({ "ghp_", tmp, "surplus", "old-name", vim.uv.os_homedir() }) do
      assert.is_nil(text:find(needle, 1, true), needle)
    end
  end)

  it("cleans the text of a digest an older version wrote", function()
    reload({ "acme/public" })
    write_digest("acme/public", 1, {
      referrers = { { referrer = "a\27[31m\226\128\174b", count = 1, uniques = 1 } },
      paths = { { path = "/x\n", title = "t\0", count = 1, uniques = 1 } },
    })
    write_manifest({ ["acme/public"] = { id = 1, public_at = NOW } })
    local repo = export.build(NOW).repos[1]
    assert.equals("a?[31m?b", repo.referrers[1].referrer)
    assert.equals("/x?", repo.paths[1].path)
    assert.equals("t?", repo.paths[1].title)
  end)

  it("says of what it does not know that it does not, never 0", function()
    reload({ "acme/public", "acme/no-digest", "acme/none" })
    write_digest("acme/public", 1, { referrers = "?", fetched = "yesterday" })
    write_digest("acme/none", 2)
    write_manifest({
      ["acme/public"] = { public_at = NOW },
      ["acme/no-digest"] = { public_at = NOW },
      ["acme/none"] = { public_at = NOW, stars = 0 },
    })
    local doc = export.build(NOW)
    assert.same({ "acme/none", "acme/public" }, names(doc))
    assert.equals(0, doc.excluded)
    assert.same({ 0, "2026-12-25T06:00:00Z" }, { doc.repos[1].stars, doc.repos[1].stars_at })
    local repo = doc.repos[2]
    assert.equals(vim.NIL, repo.stars)
    assert.equals(vim.NIL, repo.stars_at)
    assert.is_nil(repo.referrers)
    assert.is_nil(repo.fetched)
    assert.is_nil(repo.views.trend)
  end)

  it("is the golden document, which the schema accepts", function()
    reload({ "example/quiet", "example/demo-app", "example/hidden" })
    write_digest("example/quiet", 2, { referrers = {} })
    local views = windows(42)
    views.trend = 12.5
    write_digest("example/demo-app", 42, {
      views = views,
      referrers = { { referrer = "example.org", count = 9, uniques = 5 }, { referrer = "old.example", count = 3, uniques = 1 } },
      paths = { { path = "/example/demo-app", title = "demo-app", count = 30, uniques = 12 } },
    })
    write_digest("example/hidden", 9)
    write_manifest({
      ["example/quiet"] = { id = 1, archived = true, public_at = NOW },
      ["example/demo-app"] = { id = 2, public_at = NOW - HOUR, stars = 12 },
    })
    local dir = require("github_stats.storage").get_metric_dir("example/demo-app", "referrers")
    for day, list in pairs({
      ["2026-12-01"] = { { referrer = "old.example", count = 3, uniques = 1 } },
      ["2026-12-20"] = {
        { referrer = "old.example", count = 3, uniques = 1 },
        { referrer = "example.org", count = 9, uniques = 5 },
      },
    }) do
      assert(json.write(dir .. "/" .. day .. "T04-00-00.json", { timestamp = day .. "T04:00:00Z", data = list }))
    end
    assert.equals("written", (export.write(NOW)))
    assert.equals("unchanged", (export.write(NOW + 60)))

    local function read(path)
      return vim.json.decode(table.concat(vim.fn.readfile(ROOT .. path), "\n"))
    end
    local doc = vim.json.decode(on_disk())
    assert.same(read("/TESTS/golden/github-traffic-1/github-traffic.json"), doc)

    local schema = read("/schemas/github-traffic/1/github-traffic.schema.json")
    assert.same({}, violations(schema, doc))
    -- and it does refuse
    doc.repos[1].private = true
    doc.repos[2].views.d7.count = -1
    doc.repos[2].stars = "many"
    assert.equals(3, #violations(schema, doc))
  end)
end)
