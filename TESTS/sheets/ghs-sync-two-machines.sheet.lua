-- Feature sheet: two machines share the history in a synced folder (local mode, the config folder in a git repository).
-- A fetches and syncs; B, which has an older history and digest, is started after the sync: its digest is rebuilt from
-- A's history at the start, and it asks GitHub nothing, because A's fetch is inside the interval. That a start with a
-- last fetch two days old does fetch is checked on A, with the history B left. `curl` is the stand-in
-- fixtures/fake_github.lua, the shared repository a local bare one.
-- "a" or "b", and whether the synced folder is pulled before the start (start_two_machines.lua)
local START = "luafile TESTS/sheets/fixtures/start_two_machines.lua"

return {
  id = "ghs.sync-two-machines",
  feature = "github_stats.digest",
  title = "Two machines with one synced history: the second rebuilds its digest at the start and does not fetch again",
  task = "github_stats.nvim/traffic-digest-e2e-check",
  sizes = { { rows = 30, cols = 110 } },
  args = { "--cmd", "lua _G.MACHINE = 'b'", "-c", START },
  steps = {
    {
      wait = [[_G.traffic_requests() == 4 and _G.fetched() and _G.digest_d7() == 15]],
      timeout = 30000,
      note = "B's very first start: nothing was fetched yet, so it fetches by itself and writes its digest",
    },
    {
      lua = [[-- B was last used two days ago, and knew one day less
      local path = _G.dir .. "/last_fetch.json"
      local state = vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
      state.timestamp = os.time() - 2 * 86400
      vim.fn.writefile({ vim.json.encode(state) }, path)
      _G.push()]],
      note = "B syncs; its last fetch is now two days old",
    },

    { restart = true, args = { "--cmd", "lua _G.MACHINE, _G.PULL = 'a', true", "-c", START }, note = "machine A takes that over and is started" },
    {
      wait = [[_G.traffic_requests() == 4 and _G.fetched() and _G.digest_d7() == 15]],
      timeout = 30000,
      note = "the last fetch is older than the interval: A fetches by itself",
    },
    {
      lua = [[_G.store("me/proj", "clones", { [_G.day(4)] = 100 })
      _G.push()]],
      note = "A also knows a busy day B has never seen (100 clones), and syncs",
    },

    { restart = true, args = { "--cmd", "lua _G.MACHINE, _G.PULL = 'b', true", "-c", START }, note = "B takes it over and is started" },
    { wait = [[_G.digest_d7() == 115]], timeout = 30000, note = "its digest is rebuilt at the start, the busy day in it" },
    { lua = "vim.wait(3000)", timeout = 6000, note = "time for a fetch that would be started" },
    { expect = [[_G.traffic_requests() == 0]], note = "GitHub was not asked: A's fetch is inside the interval" },
    { expect = [[require("github_stats.digest").stale() == false]], note = "and the digest is not stale" },
  },
}
