-- Feature sheet: the setup guide on the very first machine, where the data repository does not exist yet: it asks what
-- to track, creates the private repository, sets the workflow's secret from the plugin's token and starts the workflow,
-- and the plugin reads the clone from then on. `gh` is the stand-in fixtures/fake_github.lua, the repository it
-- "creates" a local bare one (nothing reaches GitHub). ghs-setup-guide.sheet.lua is the second machine.
return {
  id = "ghs.setup-guide-first",
  feature = "github_stats.setup-guide",
  title = "The setup guide on the first machine: create the data repository, set the secret, start the workflow",
  task = "github_stats.nvim/abnahme-feature-sheets-mit-echtem-konto-gegenpruefen-fetch-w",
  sizes = { { rows = 30, cols = 120 } },
  args = { "-c", "luafile TESTS/sheets/fixtures/start_setup_first.lua" },
  ui = "before-enter",
  steps = {
    {
      wait = [[_G.floattext():find("Where should the GitHub traffic history live?", 1, true)]],
      timeout = 10000,
      note = "on the first start the guide opens by itself, no key was pressed",
    },
    { keys = "<CR>", note = "remote" },
    { wait = [[_G.floattext():find("me/github-stats-vault", 1, true)]], timeout = 20000 },
    { input = "<CR>", note = "accept the suggested name" },
    {
      wait = [[_G.floattext():find("Which repositories should the workflow track?", 1, true)]],
      timeout = 20000,
      note = "gh does not know the repository: what should a new one track?",
    },
    { keys = "<CR>", note = "all public repositories of the login" },
    {
      wait = [[_G.floattext():find("Create the private repository me/github-stats-vault", 1, true)]],
      timeout = 20000,
      note = "it asks before it creates anything",
    },
    { expect = [[not _G.called("gh", "create")]], note = "nothing was created so far" },
    { keys = "y" },
    {
      wait = [[_G.floattext():find("Set the secret GH_STATS_TOKEN of me/github-stats-vault", 1, true)]],
      timeout = 30000,
      note = "created; the secret is missing, and the guide offers the plugin's token",
    },
    { lua = "vim.wait(600)", note = "a question takes no key in its first half second" },
    { keys = "<CR>", note = "use my token" },
    {
      wait = [[_G.floattext():find("Start the workflow now", 1, true)]],
      timeout = 30000,
      note = "the secret is set: the guide offers the first run",
    },
    { keys = "y" },
    {
      wait = [[_G.floattext():find("Remote mode is set up: me/github-stats-vault", 1, true)]],
      timeout = 20000,
      note = "it says what is set up",
    },
    {
      expect = [[(function()
        local at, n = {}, 0
        for i, call in ipairs(_G.calls("gh")) do
          local verb = call.argv[1] .. " " .. tostring(call.argv[2])
          at[verb], n = at[verb] or i, n + 1
          if verb == "repo create" and not vim.tbl_contains(call.argv, "--private") then error("the repository is not private", 0) end
          if table.concat(call.argv, " "):find("sheet-dummy-token", 1, true) then error("the token is on the command line of " .. verb, 0) end
        end
        local create, secret, run = at["repo create"], at["secret set"], at["workflow run"]
        return create and secret and run and create < secret and secret < run or error(vim.inspect(at), 0)
      end)()]],
      note = "gh repo create (private), gh secret set and gh workflow run, in this order, the token on no command line",
    },
    {
      expect = [[vim.trim(table.concat(vim.fn.readfile(_G.fake_state .. "/secret.txt"), "\n")) == "sheet-dummy-token"]],
      note = "the secret got the token through its standard input",
    },
    {
      expect = [[(function()
        local files = vim.system({ "git", "-C", _G.origin, "ls-tree", "-r", "--name-only", "main" }, { text = true }):wait().stdout or ""
        for _, name in ipairs({ ".github/workflows/collect.yml", "config.json", "README.md" }) do
          if not files:find(name, 1, true) then error(name .. " is missing in:\n" .. files, 0) end
        end
        return not files:find("token", 1, true)
      end)()]],
      note = "the new repository holds the workflow and config.json, and no token file",
    },
    {
      expect = [[require("github_stats.remote").active()
        and vim.deep_equal(require("github_stats.config").get().watch_users, { "me" })]],
      note = "and the plugin reads its configuration from the clone now",
    },
  },
}
