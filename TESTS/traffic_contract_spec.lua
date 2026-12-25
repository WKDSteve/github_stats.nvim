---@diagnostic disable: undefined-global, undefined-field, need-check-nil
-- The contract readers of `github-traffic/1` test against: every document in schemas/github-traffic/1/examples fits the
-- schema, and the checker does refuse what does not. That the export really writes them is in traffic_export_spec.lua.

local ROOT = vim.fn.getcwd()
local DIR = ROOT .. "/schemas/github-traffic/1"
local CLOCK = "2026-12-25T06:00:00Z" -- the one docs/FEATURES/TRAFFIC-EXPORT.md tells readers to use

local violations = dofile(ROOT .. "/TESTS/json_schema.lua").violations

local function read(path)
  return vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
end

describe("the github-traffic/1 contract", function()
  local schema = read(DIR .. "/github-traffic.schema.json")
  local files = vim.fn.readdir(DIR .. "/examples", function(name)
    return name:match("%.json$") and 1 or 0
  end)

  it("has its examples", function()
    for _, name in ipairs({ "empty.json", "expired.json", "full.json", "texts-and-nulls.json" }) do
      assert.is_true(vim.tbl_contains(files, name), name .. " is missing")
    end
  end)

  for _, name in ipairs(files) do
    describe(name, function()
      local doc = read(DIR .. "/examples/" .. name)

      it("fits the schema", function()
        assert.same({}, violations(schema, doc))
      end)

      it("keeps what the schema cannot say", function()
        local foreign = require("github_stats.foreign")
        assert.is_true(doc.generated_at < doc.valid_until)
        assert.equals(vim.startswith(name, "expired"), doc.valid_until <= CLOCK)
        local before
        for _, repo in ipairs(doc.repos) do
          assert.equals("example-owner", repo.repo:match("^[^/]+"))
          assert.equals(repo.stars == vim.NIL, repo.stars_at == vim.NIL)
          assert.is_true(not before or before >= repo.views.d30.count, "most views first")
          before = repo.views.d30.count
          for _, item in ipairs(vim.list_extend(vim.deepcopy(repo.referrers or {}), repo.paths or {})) do
            for _, text in ipairs({ item.referrer or item.path, item.title }) do
              assert.equals(foreign.text(text), text)
            end
          end
        end
      end)
    end)
  end

  describe("schema", function()
    ---@param change fun(doc: table)
    ---@return string[]
    local function after(change)
      local doc = read(DIR .. "/examples/full.json")
      change(doc)
      return violations(schema, doc)
    end

    it("accepts 0 stars as well as unknown ones", function()
      assert.same(
        {},
        after(function(doc)
          doc.repos[1].stars = 0
        end)
      )
      assert.same(
        {},
        after(function(doc)
          doc.repos[1].stars, doc.repos[1].stars_at = vim.NIL, vim.NIL
        end)
      )
    end)

    for what, case in pairs({
      ["a missing field"] = {
        "$: lacks valid_until",
        function(doc)
          doc.valid_until = nil
        end,
      },
      ["a missing field of a repository"] = {
        "$.repos[1]: lacks stars",
        function(doc)
          doc.repos[1].stars = nil
        end,
      },
      ["a wrong type"] = {
        "$.repos[1].stars: is no integer or null",
        function(doc)
          doc.repos[1].stars = "12"
        end,
      },
      ["null where it is not allowed"] = {
        "$.excluded: is no integer",
        function(doc)
          doc.excluded = vim.NIL
        end,
      },
      ["an object for a list"] = {
        "$.repos: is no array",
        function(doc)
          doc.repos = vim.empty_dict()
        end,
      },
      ["a list for an object"] = {
        "$.notes: is no object",
        function(doc)
          doc.notes = {}
        end,
      },
      ["a negative number"] = {
        "$.repos[2].views.d7.count: is below 0",
        function(doc)
          doc.repos[2].views.d7.count = -1
        end,
      },
      ["another schema"] = {
        "$.schema: is not github-traffic/1",
        function(doc)
          doc.schema = "github-traffic/2"
        end,
      },
      -- it describes exactly what this version writes; a reader ignores what it does not know
      ["a field nobody listed"] = {
        "$.repos[1]: has the unknown field private",
        function(doc)
          doc.repos[1].private = true
        end,
      },
    }) do
      it("refuses " .. what, function()
        assert.same({ case[1] }, after(case[2]))
      end)
    end

    it("refuses a time that is none", function()
      assert.equals(1, #after(function(doc)
        doc.generated_at = "yesterday"
      end))
    end)

    it("is not waved through when it uses a keyword the checker does not know", function()
      assert.is_false((pcall(violations, { maxLength = 3 }, "text")))
    end)
  end)
end)
