-- Feature sheet: the keys of the dashboard over stored history: selection and details, sort and range with a count, `m`
-- and `T`, `r` for what another program wrote, `?` with the configured keys, and `q` twice. None of them may fetch.
return {
  id = "ghs.dashboard-keys",
  feature = "github_stats.dashboard",
  title = "The dashboard's keys: j k <CR> s t m T r ? q, without a request",
  prompts = "real",
  sizes = { { rows = 40, cols = 130 } },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
      _G.boot_three({ sort_by = "clones", keybindings = { cycle_sort = "o", force_refresh = "" } })
      _G.shows = function(text) return _G.wintext():find(text, 1, true) ~= nil end]],
      note = "three repositories; sorting is moved to o, f is switched off",
    },
    { keys = ":GithubStats dashboard<CR>", note = "open the dashboard" },
    { wait = [[_G.order() == "alpha gamma beta"]], note = "sorted by clones: 20, 12, 4" },

    { keys = "j", note = "one down" },
    { keys = "<CR>", note = "details" },
    { wait = [[_G.floattext():find("GitHub Stats: me/gamma", 1, true)]], note = "of the second repository" },
    { expect = [[_G.shows("CLONES") and _G.shows("VIEWS")]], note = "with both metrics" },
    { keys = "q", note = "close the details" },
    { wait = [[not _G.shows("GitHub Stats: me/gamma") and not _G.shows("CLONES")]], note = "only the dashboard is left" },
    { keys = "k", note = "one up" },
    { keys = "<CR>", note = "details" },
    { wait = [[_G.floattext():find("GitHub Stats: me/alpha", 1, true)]], note = "of the first repository" },
    { keys = "q", note = "close the details" },
    { wait = [[not _G.shows("CLONES")]], note = "back on the dashboard" },

    { keys = "o", note = "the next order" },
    { wait = [[_G.shows("Sort:views") and _G.order() == "beta gamma alpha"]], note = "views: 18, 2, 1" },
    { keys = "3o", note = "three further" },
    { wait = [[_G.shows("Sort:clones") and _G.order() == "alpha gamma beta"]], note = "name, trend, clones" },
    { keys = "4o", note = "once around" },
    { steady = 300, note = "a redraw would be through" },
    { expect = [[_G.shows("Sort:clones") and _G.order() == "alpha gamma beta"]], note = "changes nothing" },

    { expect = [[_G.shows("Range:30d") and _G.shows("36 clones")]], note = "30 days: 20 + 12 + 4 clones" },
    { keys = "t", note = "the next range" },
    { wait = [[_G.shows("Range:90d") and _G.shows("136 clones")]], note = "90 days, with the 100 of 60 days ago" },
    { keys = "2t", note = "two further" },
    { wait = [[_G.shows("Range:7d") and _G.shows("36 clones")]], note = "max, 7 days" },
    { keys = "m", note = "the whole history" },
    { wait = [[_G.shows("Range:max") and _G.shows("136 clones")]], note = "everything stored" },
    {
      expect = [[_G.noted(("Time range: max (%s to %s, 59 days)"):format(_G.day(60), _G.day(2)))]],
      note = "and the span is named",
    },

    {
      lua = [[-- the day of the month three months back, and the one before it; a month too short for the day ends it
      local t = os.date("!*t")
      local first = os.time({ year = t.year, month = t.month - 3, day = 1, hour = 12 })
      local days_in = os.date("*t", os.time({ year = t.year, month = t.month - 2, day = 0, hour = 12 })).day
      local start = first + (math.min(t.day, days_in) - 1) * 86400
      _G.start = os.date("%Y-%m-%d", start)
      _G.store("me/beta", "clones", { [_G.day(2)] = 4, [_G.start] = 1000,
        [os.date("%Y-%m-%d", start - 86400)] = 5000 }) -- with day 2: files are named by the second, this may replace the first]],
      note = "beta gets 1000 clones on the day three months ago and 5000 on the day before",
    },
    { input = "T", note = "a range of one's own" },
    { input = "<C-u>3m<CR>", note = "three months" },
    {
      wait = [[_G.shows("Range:3m (" .. _G.start .. " ->") and _G.shows("1,136 clones")]],
      note = "start on that very day: the 1000 count, the 5000 do not",
    },
    { input = "T", note = "again" },
    { input = "<C-u>3 moons<CR>", note = "nonsense" },
    { wait = [[_G.noted("Unrecognized time range: '3 moons'")]], note = "is refused" },
    { expect = [[_G.shows("Range:3m (")]], note = "the range stays" },

    {
      lua = [[local path = vim.fs.find(function(name, dir)
        return name:find("%.json$") ~= nil and dir:find("alpha", 1, true) ~= nil and dir:find("clones", 1, true) ~= nil
      end, { path = _G.dir, type = "file" })[1]
      local text = table.concat(vim.fn.readfile(path), "\n")
      local new, n = text:gsub('("count"%s*:%s*)10', "%1500")
      assert(n == 2, text)
      vim.fn.writefile(vim.split(new, "\n"), path)]],
      note = "another program writes 500 clones a day for alpha",
    },
    { keys = "j", note = "moving on redraws" },
    { steady = 300, note = "the redraw is through" },
    { expect = [[_G.shows("1,136 clones")]], note = "from memory, with the old number" },
    { keys = "r", note = "read again" },
    { wait = [[_G.shows("2,116 clones")]], note = "the new number is there: 1000 + 1000 + 112 + 4" },

    { lua = "_G.forget()" },
    { keys = "?", note = "the help" },
    { wait = [[_G.noted("Dashboard Keybindings")]], note = "comes as a message" },
    { expect = [[_G.noted("  o         - Cycle sort criteria")]], note = "with the configured key" },
    { expect = [[not _G.noted("  s         - Cycle sort criteria")]], note = "not the default one" },
    { expect = [[_G.shows("o:sort") and not _G.shows(":force")]], note = "the header names o, and no key for f" },

    { keys = "q", note = "close" },
    { wait = [[_G.order() == ""]], note = "the dashboard is gone" },
    { keys = ":GithubStats dashboard<CR>", note = "open it again" },
    { wait = [[_G.order() ~= ""]], note = "it is there" },
    { keys = "q", note = "close it again" },
    { wait = [[_G.order() == "" and #vim.api.nvim_list_wins() == 1]], note = "gone, with no window left over" },
    { expect = [[vim.v.errmsg == "" and #_G.calls("curl") == 0]], note = "no error, and nothing was fetched" },
  },
  judge = {},
  manual = {},
}
