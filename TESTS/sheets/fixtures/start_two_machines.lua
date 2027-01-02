-- TESTS/sheets/fixtures/start_two_machines.lua -- one start of ghs-sync-two-machines.sheet.lua, as the machine named in
-- `_G.MACHINE` ("a" or "b", set by a `--cmd` before): local mode with the config folder in a git repository the user
-- carries between both (the way a synced Neovim config does). Each machine has its own clone and its own digest folder
-- below the sandbox's data folder, which stays over the restarts of the sheet; the origin is a local bare repository,
-- `curl` the stand-in fake_github.lua.
dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
_G.fake_github()
local base = vim.fs.normalize(vim.fn.stdpath("data")) .. "/two_machines"
local origin = base .. "/origin.git"
_G.dir = base .. "/" .. _G.MACHINE .. "/config"
_G.digest_dir = base .. "/" .. _G.MACHINE .. "/digest"

---Commit what the plugin wrote here and push it / take over what the other machine pushed.
_G.push = function()
  _G.git(_G.dir, { "add", "-A" })
  _G.git(_G.dir, { "commit", "--quiet", "-m", "traffic" })
  _G.git(_G.dir, { "push", "--quiet", "origin", "main" })
end
_G.pull = function()
  _G.git(_G.dir, { "pull", "--quiet", "--ff-only" })
end

if vim.fn.isdirectory(origin) == 0 then
  vim.fn.mkdir(base, "p")
  _G.git(base, { "init", "--quiet", "--bare", "-b", "main", origin })
  for _, machine in ipairs({ "a", "b" }) do
    _G.git(base, { "clone", "--quiet", origin, base .. "/" .. machine .. "/config" })
  end
end
if _G.PULL then
  _G.pull()
end

require("github_stats").setup({
  config_dir = _G.dir,
  digest_dir = _G.digest_dir,
  repos = { "me/proj" },
  token_source = "file",
  token_file = _G.token_file,
})

---The clones of the last 7 days in this machine's digest, nil without one.
_G.digest_d7 = function()
  local ok, lines = pcall(vim.fn.readfile, _G.digest_dir .. "/digest/me_proj.json")
  local doc = ok and vim.json.decode(table.concat(lines, "\n"))
  return doc and doc.clones and doc.clones.d7 and doc.clones.d7.count
end

---How often this start asked GitHub for traffic (one request per metric; what it asks about the repository is not counted).
_G.traffic_requests = function()
  local n = 0
  for _, call in ipairs(_G.calls("curl")) do
    for _, a in ipairs(call.argv) do
      n = n + (a:find("/traffic/", 1, true) and 1 or 0)
    end
  end
  return n
end

---Is a fetch of the last minute complete (its time is noted last)?
_G.fetched = function()
  local ok, lines = pcall(vim.fn.readfile, _G.dir .. "/last_fetch.json")
  local state = ok and vim.json.decode(table.concat(lines, "\n"))
  return state and os.time() - (state.timestamp or 0) < 60
end
