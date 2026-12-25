---@diagnostic disable: undefined-global, undefined-field
-- Specs for github_stats.watch_filter (`watch_exclude`, `watch_forks`) and where it is applied.

describe("watch_filter", function()
  local filter = require("github_stats.watch_filter")

  it("compares a pattern with a slash with owner/name, one without with the name, ignoring case", function()
    assert.is_true(filter.excluded("Acme/Old-Site", { "acme/old-site" }))
    assert.is_true(filter.excluded("acme/old-site", { "old-*" }))
    assert.is_true(filter.excluded("acme/old-site", { "acme/*" }))
    assert.is_false(filter.excluded("acme/old-site", { "old" }))
    assert.is_false(filter.excluded("acme/old-site", { "acme" }), "the owner alone is no name")
    assert.is_false(filter.excluded("acme/old-site", { "globex/*" }))
  end)

  it("takes everything but * literally, and passes over what is no pattern", function()
    assert.is_true(filter.excluded("acme/a.nvim", { "a.nvim" }))
    assert.is_false(filter.excluded("acme/a-nvim", { "a.nvim" }))
    assert.is_false(filter.excluded("acme/x", { "", 5, "[x" }))
    assert.is_false(filter.excluded("acme/x", nil))
  end)

  it("drops forks only when watch_forks is false: without the key they stay, as before it existed", function()
    assert.is_true(filter.wanted("acme/f", true, {}))
    assert.is_true(filter.wanted("acme/f", true, { watch_forks = true }))
    assert.is_false(filter.wanted("acme/f", true, { watch_forks = false }))
    assert.is_true(filter.wanted("acme/x", false, { watch_forks = false }))
    assert.is_false(filter.wanted("acme/x", false, { watch_exclude = { "x" } }))
  end)
end)

describe("watch_exclude and watch_forks in use", function()
  local tmp, real_api, config

  before_each(function()
    tmp = vim.fn.tempname()
    real_api = package.loaded["github_stats.api"]
    package.loaded["github_stats.api"] = {
      list_user_repos = function(user, cb)
        cb({ user .. "/one", user .. "/old", user .. "/fork" }, nil, {
          { name = user .. "/one", id = 1, fork = false, archived = false },
          { name = user .. "/old", id = 2, fork = false, archived = true },
          { name = user .. "/fork", id = 3, fork = true, archived = false },
        }, true)
      end,
    }
    for _, name in ipairs({ "github_stats.config", "github_stats.repo_discovery" }) do
      package.loaded[name] = nil
    end
    config = require("github_stats.config")
  end)

  after_each(function()
    package.loaded["github_stats.api"] = real_api
    for _, name in ipairs({ "github_stats.config", "github_stats.repo_discovery" }) do
      package.loaded[name] = nil
    end
    vim.fn.delete(tmp, "rf")
  end)

  ---@param opts table
  ---@return string[] names, GHStats.Listing listing
  local function discover(opts)
    assert(config.init(vim.tbl_extend("force", { config_dir = tmp, watch_users = { "acme" } }, opts)))
    local names, listing
    require("github_stats.repo_discovery").discover({ "acme" }, function(n, _, l)
      names, listing = n, l
    end)
    return names, listing
  end

  it("discovery hands on what is tracked, the listing keeps everything GitHub said", function()
    assert.same({ "acme/one", "acme/old", "acme/fork" }, (discover({})))
    local names, listing = discover({ watch_exclude = { "old" }, watch_forks = false })
    assert.same({ "acme/one" }, names)
    assert.equals(3, #listing.found)
    assert.same({ "acme" }, listing.complete)
    assert.same({}, listing.failed)
  end)

  it("never applies to the explicit list, and a changed list counts without a new listing", function()
    local names = discover({ repos = { "acme/old" } })
    config.set_discovered_repos(names)
    config.init({ config_dir = tmp, watch_users = { "acme" }, repos = { "acme/old" }, watch_exclude = { "o*" } })
    assert.same({ "acme/old", "acme/fork" }, config.get_repos())
  end)

  it("are known options that a new config.json does not carry", function()
    discover({ watch_exclude = { "old" }, watch_forks = false })
    assert.same({}, config.issues())
    local written = assert(require("lib.nvim.fs.json").read(tmp .. "/config.json"))
    assert.is_nil(written.watch_exclude)
    assert.is_nil(written.watch_forks)
  end)
end)
