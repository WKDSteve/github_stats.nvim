-- TESTS/sheets/ghs-live.sheet.lua -- a live sheet (testing.nvim, docs/SHEETS.md "Live sheets"): the collector against
-- the real GitHub API with the user's own GITHUB_TOKEN. It covers the hand steps of the acceptance task
-- github_stats.nvim/abnahme-feature-sheets-mit-echtem-konto-gegenpruefen-fetch-w that a sheet can see: a forced fetch
-- stores the real traffic, referrers and paths read plausibly, `R` in the dashboard refreshes, and the health check
-- and `:GithubStats debug` report the API connection as OK. The data directory is a throw-away one.
--
-- Runs only with:  testing sheets run --live --sheet ghs.live --root <github_stats.nvim>
-- (into its task instead: --task <the task below> --tasks <vault>; --sheet takes no --tasks)
-- (GITHUB_TOKEN set, with push access to the repository below; never on CI, a skip without --live or the token)
return {
  id = "ghs.live",
  feature = "github_stats.fetch",
  title = "Live: fetch force, referrers, dashboard R and the API health check against the real GitHub API",
  task = "github_stats.nvim/abnahme-feature-sheets-mit-echtem-konto-gegenpruefen-fetch-w",
  live = {
    env = { "GITHUB_TOKEN" },
    hosts = { "api.github.com" },
    programs = { "curl" }, -- the health check probes `curl --version`
    cost = "about ten read-only API requests (the traffic endpoints of one repository), no rate-limit worry",
  },
  sizes = { { rows = 40, cols = 120 } },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
        _G.dir = vim.fn.tempname(); vim.fn.mkdir(_G.dir, "p")
        require("github_stats").setup({ config_dir = _G.dir, repos = { "WKDSteve/github_stats.nvim" },
          token_source = "env", background = { enabled = false } })]],
      note = "github_stats with the real token from the environment and one repository of the account",
    },
    { keys = ":GithubStats fetch force<CR>", note = "the user forces a fetch" },
    {
      wait = [[_G.noted("Successfully fetched 4 metrics")]],
      timeout = 60000,
      note = "all four metrics arrive from the real API",
    },
    {
      expect = [[not _G.noted("Failed") and not _G.noted("401") and not _G.noted("403")]],
      note = "without a failure notification (token valid, push access)",
    },
    {
      expect = [[require("github_stats.storage").read_metric_history("WKDSteve/github_stats.nvim", "clones") and #require("github_stats.storage").read_metric_history("WKDSteve/github_stats.nvim", "clones") > 0]],
      note = "the clones are stored",
    },
    { lua = [[_G.closefloats(); _G.forget()]] },
    { keys = ":GithubStats referrers WKDSteve/github_stats.nvim<CR>", note = "referrers of the real repository" },
    {
      wait = [[_G.floattext():find("referrer", 1, true) or _G.noted("No referrer data available")]],
      timeout = 20000,
      note = "a list comes up, or says there is none yet (a quiet repository is no failure)",
    },
    { lua = [[_G.closefloats()]] },
    { keys = ":GithubStats dashboard<CR>", note = "the dashboard over what was fetched" },
    { wait = [[_G.wintext():find("github_stats.nvim", 1, true)]], note = "it lists the repository" },
    { lua = [[_G.forget()]] },
    { keys = "R", note = "refresh all" },
    {
      wait = [[_G.noted("Successfully fetched")]],
      timeout = 60000,
      note = "R fetches again from the real API",
    },
    { steady = 300, note = "the dashboard redraws with the new numbers" },
    { keys = "q" },
    { keys = ":checkhealth github_stats<CR>", note = "the health check" },
    {
      wait = [[_G.wintext():find("API connectivity confirmed", 1, true)]],
      timeout = 30000,
      note = "reports the API connection as OK",
    },
    { lua = [[vim.cmd("bwipeout!")]] },
    { keys = ":GithubStats debug<CR>" },
    {
      wait = [[_G.floattext():find("Success! Sample data", 1, true)]],
      timeout = 30000,
      note = "debug's own API test succeeds",
    },
  },
  judge = { "the referrers and the dashboard numbers look plausible for the repository (the real traffic of the last 14 days)" },
  manual = {
    "watch_users = { <your account> }: after the start (1 s) your public repositories show up in :GithubStats summary clones",
    "first start after the installation without storage in the spec: the setup guide opens by itself after about 1.5 s (not visible to a sheet: testing.nvim/sheets-das-kind-bekommt-seine-ui-erst-nach-vimenter-startpfa)",
    "setup guide on a first machine (the data repository does not exist yet): creates the repository, sets the secret, starts the workflow",
    "nvim --headless -u NONE -l scripts/github_stats.lua collect with the real token, as the workflow of the data repository runs it",
    ":GithubStats export <repo> both <file>.pdf writes a PDF where a converter is installed",
  },
}
