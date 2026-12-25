-- Feature sheet: what fetches from the dashboard. `f` asks for the selected repository only and says why when GitHub
-- refuses it, `:GithubStats! dashboard` asks for all, and `:GithubStats debug` keeps the errors of that fetch. The API
-- is the stand-in fixtures/fake_github.lua, which answers 404 for me/gone.
return {
  id = "ghs.dashboard-fetch",
  feature = "github_stats.dashboard",
  title = "The dashboard fetches: f, :GithubStats! dashboard, and the errors in :GithubStats debug",
  sizes = { { rows = 50, cols = 130 } },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.fake_github()
      _G.dir = vim.fn.tempname()
      require("github_stats").setup({ config_dir = _G.dir, repos = { "me/gone", "me/proj" }, token_source = "file",
        token_file = _G.token_file, background = { enabled = false }, dashboard = { sort_by = "name" } })
      _G.shows = function(text) return _G.wintext():find(text, 1, true) ~= nil end]],
      note = "two repositories, one of them deleted on GitHub",
    },
    { keys = ":GithubStats dashboard<CR>", note = "open the dashboard" },
    { wait = [[_G.order() == "gone proj"]], note = "nothing fetched yet" },
    { keys = "j", note = "select me/proj" },
    { keys = "f", note = "fetch it" },
    { wait = [[_G.shows("21 total")]], timeout = 20000, note = "its views show up (3 days x 7)" },
    { expect = [[#_G.calls("curl") == 4]], note = "four requests" },
    { expect = [[not _G.called("curl", "/me/gone/")]], note = "none for the other repository" },
    { keys = "k", note = "select me/gone" },
    { keys = "f", note = "fetch it" },
    {
      wait = [[_G.noted("Could not refresh me/gone (4 of 4 metrics)") and _G.noted("404")]],
      timeout = 20000,
      note = "the user is told that GitHub does not know it",
    },
    { keys = "q", note = "close" },
    { wait = [[_G.order() == ""]], note = "the dashboard is gone" },

    { lua = [[_G.forget(); _G.before = #_G.calls("curl")]] },
    { keys = ":GithubStats! dashboard<CR>", note = "open it with a bang" },
    { wait = [[_G.order() == "gone proj"]], note = "it is there at once" },
    { wait = [[_G.noted("Fetched 4 metrics, 4 errors")]], timeout = 20000, note = "and everything was fetched again" },
    { expect = [[#_G.calls("curl") == _G.before + 8]], note = "eight requests, although the last fetch is seconds old" },
    { keys = "q", note = "close" },
    { wait = [[_G.order() == ""]], note = "the dashboard is gone" },

    { keys = ":GithubStats debug<CR>", note = "what went wrong?" },
    { wait = [[_G.floattext():find("Last Fetch Summary", 1, true)]], timeout = 20000, note = "debug opens" },
    { expect = [[_G.shows("Successful: 4 metrics") and _G.shows("Errors: 4")]], note = "the numbers of that fetch" },
    {
      expect = [[_G.floattext():find("me/gone/clones: [^\n]*404") ~= nil]],
      note = "each error with its repository, metric and reason",
    },
    { expect = [[not _G.shows("sheet-dummy-token")]], note = "the token is not shown" },
  },
  judge = {},
  manual = {},
}
