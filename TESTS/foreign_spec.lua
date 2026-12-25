---@diagnostic disable: undefined-global, undefined-field, need-check-nil
-- Specs for github_stats.foreign: referrers, paths and titles are other people's text. All names are made up.

describe("foreign", function()
  local REPO = "acme/app"
  -- ESC sequence, newline, C1 control, bidi override, zero-width space, NUL
  local NASTY = "evil\27[31m\n\194\155x\226\128\174y\226\128\139z\0.example"
  local MODULES =
    { "github_stats.config", "github_stats.storage", "github_stats.analytics", "github_stats.digest", "github_stats.foreign" }
  local tmp

  before_each(function()
    tmp = vim.fn.tempname()
    for _, name in ipairs(MODULES) do
      package.loaded[name] = nil
    end
    require("github_stats.config").init({ config_dir = tmp, repos = { REPO }, digest_dir = tmp .. "/digests" })
  end)

  after_each(function()
    vim.fn.delete(tmp, "rf")
    for _, name in ipairs(MODULES) do
      package.loaded[name] = nil
    end
  end)

  local function harmless(text)
    return not text:find("[%z\1-\31\127]") and not text:find("\194[\128-\159]") and not text:find("\226\128[\139-\143\168-\174]")
  end

  it("leaves ordinary text as it is", function()
    local foreign = require("github_stats.foreign")
    for _, text in ipairs({ "news.example.com", "/acme/app/blob/main/Übersicht.md", "日本語 – title" }) do
      assert.equals(text, foreign.text(text))
      assert.equals(text, foreign.key(text))
    end
    assert.is_nil(foreign.text(nil))
    assert.is_nil(foreign.key({}))
  end)

  it("tells two originals that read the same apart by key", function()
    local foreign = require("github_stats.foreign")
    assert.equals(foreign.text("a\1"), foreign.text("a\2"))
    assert.are_not.equals(foreign.key("a\1"), foreign.key("a\2"))
    assert.are_not.equals(foreign.key("a\0\1"), foreign.key("a\\0\1"))
    assert.is_true(harmless(foreign.key(NASTY)))
  end)

  it("is what the commands and the digest get, without an entry less", function()
    local analytics, storage = require("github_stats.analytics"), require("github_stats.storage")
    assert(storage.write_metric(REPO, "referrers", {
      { referrer = NASTY, count = 5, uniques = 1 },
      { referrer = "a\1", count = 4, uniques = 1 },
      { referrer = "a\2", count = 3, uniques = 1 },
    }))
    assert(storage.write_metric(REPO, "paths", { { path = "/" .. NASTY, title = NASTY, count = 5, uniques = 1 } }))

    local referrers, path = analytics.get_top_referrers(REPO, 10), analytics.get_top_paths(REPO, 10)[1]
    assert.equals(3, #referrers)
    assert.is_true(harmless(referrers[1].referrer))
    assert.is_true(harmless(path.path))
    assert.is_true(harmless(path.title))

    local d = assert(require("github_stats.digest").build(REPO))
    assert.equals(1, d.schema)
    assert.equals(3, #d.referrers)
    assert.is_true(harmless(d.referrers[1].referrer))
    assert.is_true(harmless(d.paths[1].path))
    assert.is_true(harmless(d.paths[1].title))
  end)
end)
