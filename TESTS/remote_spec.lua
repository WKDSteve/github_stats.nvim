---@diagnostic disable: undefined-global
-- The specs replace module functions with stand-ins (state_file, invalidate, get_token, vim.fn.executable, ...) and
-- put the real ones back afterwards: LuaLS reads each replacement as a second definition of the field.
---@diagnostic disable: duplicate-set-field

-- Specs for github_stats.remote (where the history lives), remote.create (a new data repository) and
-- remote.wizard (the setup guide).
--
-- No process is started: `remote.proc.exec` is replaced by a script of answers, keyed by the command line. The state
-- file and the clone folder live below a temp folder (`remote.state_file`/`default_dir` are replaced too).

describe("remote", function()
  local remote, proc, tmp
  local real_exec, real_git, real_state_file, real_default_dir
  local real_stamp_file, real_now, clock
  local calls, answers

  ---Answer a command whose line starts with `prefix` (joined by spaces).
  ---@param prefix string
  ---@param res table|fun(cmd: string[], opts: table|nil): table
  local function answer(prefix, res)
    answers[#answers + 1] = { prefix = prefix, res = res }
  end

  ---@param cmd string[]
  ---@return string
  local function line(cmd)
    return table.concat(cmd, " ")
  end

  local function fake_exec(cmd, opts, on_done)
    calls[#calls + 1] = { cmd = cmd, opts = opts }
    local text = line(cmd)
    for i = #answers, 1, -1 do
      local a = answers[i]
      if text:sub(1, #a.prefix) == a.prefix then
        local res = type(a.res) == "function" and a.res(cmd, opts) or a.res
        on_done(vim.tbl_extend("force", { ok = true, code = 0, stdout = "", stderr = "" }, res))
        return
      end
    end
    on_done({ ok = true, code = 0, stdout = "", stderr = "" })
  end

  ---@param prefix string
  ---@return table|nil
  local function call_of(prefix)
    for _, c in ipairs(calls) do
      if line(c.cmd):sub(1, #prefix) == prefix then
        return c
      end
    end
    return nil
  end

  -- The file a data repository carries until its creation is finished, spelled out: a renamed one would no longer
  -- protect the folders an older version left.
  local MARKER = "/.git/github_stats-creating"

  ---A clone folder whose creation was cut off after `git init`.
  local function leave_unfinished()
    vim.fn.mkdir(tmp .. "/vault/.git", "p")
    vim.fn.writefile({ "x" }, tmp .. "/vault" .. MARKER)
  end

  ---@return string the command line that asks the clone folder's own `.git` for its origin
  local function own_origin()
    return "git --git-dir=" .. tmp .. "/vault/.git remote get-url origin"
  end

  ---@return string the start of the push from the clone folder's own `.git`
  local function own_push()
    return "git --git-dir=" .. tmp .. "/vault/.git --work-tree=" .. tmp .. "/vault push"
  end

  before_each(function()
    for _, name in ipairs({
      "github_stats.remote",
      "github_stats.remote.proc",
      "github_stats.remote.create",
      "github_stats.remote.wizard",
    }) do
      package.loaded[name] = nil
    end
    tmp = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(tmp, "p")
    proc = require("github_stats.remote.proc")
    remote = require("github_stats.remote")
    real_exec = proc.exec
    real_state_file, real_default_dir = remote.state_file, remote.default_dir
    remote.state_file = function()
      return tmp .. "/state.json"
    end
    remote.default_dir = function()
      return tmp .. "/vault"
    end
    real_stamp_file, real_now = remote.stamp_file, remote.now
    remote.stamp_file = function()
      return tmp .. "/state/last-sync.json"
    end
    clock = 1000000
    remote.now = function()
      return clock
    end
    calls, answers = {}, {}
    proc.exec = fake_exec
    -- lib.nvim.git, routed through the same scripted answers (and the same command lines) as everything else; the
    -- real one runs in "against a real repository" below.
    real_git = remote.git
    remote.git = {
      pull_async = function(opts, cb)
        proc.exec({ "git", "-C", opts.dir, "rev-parse", "HEAD" }, nil, function(before)
          proc.exec({ "git", "-C", opts.dir, "pull", "--ff-only", "--quiet" }, nil, function(res)
            if not res.ok then
              cb(false, proc.reason(res))
              return
            end
            proc.exec({ "git", "-C", opts.dir, "rev-parse", "HEAD" }, nil, function(after)
              cb(true, nil, before.stdout ~= after.stdout)
            end)
          end)
        end)
      end,
      run_async = function(args, opts, cb)
        local cmd = { "git", "-C", opts.dir }
        vim.list_extend(cmd, args)
        proc.exec(cmd, nil, cb)
      end,
      push_async = function(opts, cb)
        proc.exec({ "git", "-C", opts.dir, "push", "--quiet" }, nil, function(r)
          cb(r.ok, r.ok and nil or proc.reason(r))
        end)
      end,
      remote_url = function(_, opts)
        local r = proc.run({ "git", "-C", opts.dir, "remote", "get-url", "origin" })
        return (r.ok and r.stdout ~= "") and r.stdout or nil
      end,
    }
  end)

  after_each(function()
    proc.exec = real_exec
    remote.git = real_git
    remote.state_file, remote.default_dir = real_state_file, real_default_dir
    remote.stamp_file, remote.now = real_stamp_file, real_now
    remote.set_current(nil)
    vim.fn.delete(tmp, "rf")
  end)

  describe("resolve", function()
    it("is remote by default, and unset while no repository is known", function()
      local s, err = remote.resolve({}, {})
      assert.is_nil(err)
      assert.equals("remote", s.mode)
      assert.is_false(s.explicit_mode)
      assert.equals(tmp .. "/vault", s.dir)
      assert.equals(60, s.pull_interval_minutes)
      assert.equals("unset", remote.status(s))
    end)

    it("takes the mode alone as a string, or a table", function()
      assert.equals("local", remote.resolve({ storage = "local" }, {}).mode)
      local s = remote.resolve({ storage = { mode = "remote", repo = "me/data", pull_interval_minutes = 5 } }, {})
      assert.equals("remote", s.mode)
      assert.is_true(s.explicit_mode)
      assert.equals("me/data", s.repo)
      assert.equals(5, s.pull_interval_minutes)
      assert.equals("clone", remote.status(s))
    end)

    it("is local when setup() names its own folders (the user manages them)", function()
      assert.equals("local", remote.resolve({ config_dir = tmp .. "/cfg" }, {}).mode)
      assert.equals("local", remote.resolve({ data_dir = tmp .. "/data" }, {}).mode)
      assert.equals("remote", remote.resolve({ config_dir = tmp .. "/cfg", storage = "remote" }, {}).mode)
    end)

    it("falls back to the answer of the guide, below what setup() says", function()
      local state = { mode = "local", repo = "me/data", dir = tmp .. "/elsewhere", deferred = true }
      local s = remote.resolve({}, state)
      assert.equals("local", s.mode)
      assert.equals("me/data", s.repo)
      assert.equals(tmp .. "/elsewhere", s.dir)
      assert.is_true(s.deferred)
      assert.equals("remote", remote.resolve({ storage = "remote" }, state).mode)
    end)

    it("reports and ignores a wrong mode, repository or type", function()
      local s, err = remote.resolve({ storage = "cloud" }, {})
      assert.equals("remote", s.mode)
      assert.matches("storage.mode", err)
      local s2, err2 = remote.resolve({ storage = { repo = "no slash" } }, {})
      assert.is_nil(s2.repo)
      assert.matches("owner/name", err2)
      local _, err3 = remote.resolve({ storage = 42 }, {})
      assert.matches("string or a table", err3)
      assert.is_nil(remote.resolve({}, { repo = "bad repo" }).repo)
    end)

    it("is ready once the clone exists", function()
      vim.fn.mkdir(tmp .. "/vault/.git", "p")
      local s = remote.resolve({}, {})
      assert.equals("ready", remote.status(s))
      remote.set_current(s)
      assert.is_true(remote.active())
      remote.set_current(remote.resolve({ storage = "local" }, {}))
      assert.is_false(remote.active())
    end)

    it("does not take a folder whose creation was cut off for a clone, with or without a repository", function()
      leave_unfinished()
      for _, s in ipairs({ remote.resolve({}, {}), remote.resolve({}, { repo = "me/data" }) }) do
        assert.equals("interrupted", remote.status(s))
        remote.set_current(s)
        assert.is_false(remote.active())
      end
    end)
  end)

  describe("sync on start", function()
    local function storage(sync_on_start)
      return remote.resolve({ storage = { repo = "me/data", sync_on_start = sync_on_start } }, {})
    end

    it("follows the pull interval by default; true is every start, false never, a number is minutes", function()
      assert.equals(60, storage(nil).sync_on_start)
      assert.equals(15, remote.resolve({ storage = { pull_interval_minutes = 15 } }, {}).sync_on_start)
      assert.equals(0, storage(true).sync_on_start)
      assert.is_false(storage(false).sync_on_start)
      assert.equals(240, storage(240.7).sync_on_start)
      assert.equals(0, storage(0).sync_on_start)
    end)

    it("reports and ignores a wrong value", function()
      local s, err = remote.resolve({ storage = { sync_on_start = "hourly" } }, {})
      assert.equals(60, s.sync_on_start)
      assert.matches("sync_on_start", err)
      local s2, err2 = remote.resolve({ storage = { sync_on_start = -1 } }, {})
      assert.equals(60, s2.sync_on_start)
      assert.matches("sync_on_start", err2)
    end)

    it("is due without a stamp, and again once the stamp is sync_on_start minutes old", function()
      local s = storage(60)
      assert.is_true(remote.start_sync_due(s))
      remote.mark_synced(s)
      assert.is_false(remote.start_sync_due(s))
      clock = clock + 59 * 60
      assert.is_false(remote.start_sync_due(s))
      clock = clock + 60
      assert.is_true(remote.start_sync_due(s))
    end)

    it("is always due with true (0), never with false, whatever the stamp says", function()
      local always, never = storage(true), storage(false)
      remote.mark_synced(always)
      assert.is_true(remote.start_sync_due(always))
      assert.is_false(remote.start_sync_due(never))
      vim.fn.delete(tmp .. "/state", "rf")
      assert.is_false(remote.start_sync_due(never))
    end)

    it("is due for a stamp of another clone, a stamp from the future, and a broken stamp", function()
      local s = storage(60)
      remote.mark_synced(remote.resolve({ storage = { dir = tmp .. "/other" } }, {}))
      assert.is_true(remote.start_sync_due(s))

      remote.mark_synced(s)
      clock = clock - 10
      assert.is_true(remote.start_sync_due(s))

      local fd = assert(io.open(remote.stamp_file(), "wb"))
      fd:write("not json")
      fd:close()
      assert.is_true(remote.start_sync_due(s))
    end)
  end)

  describe("state file", function()
    it("merges, and a false value removes a key (deferred keeps false)", function()
      remote.write_state({ mode = "remote", repo = "me/data", deferred = true })
      remote.write_state({ repo = false, deferred = false })
      assert.same({ mode = "remote", deferred = false }, remote.read_state())
    end)

    ---@param path string
    ---@param text string
    local function put(path, text)
      local fd = assert(io.open(path, "wb"))
      fd:write(text)
      fd:close()
    end
    ---@param path string
    ---@return string
    local function bytes(path)
      local fd = assert(io.open(path, "rb"))
      local text = fd:read("*a")
      fd:close()
      return text
    end

    it("keeps every broken version before a new file replaces it", function()
      local path = remote.state_file()
      put(path, "{ first")
      local ok, _, backup = remote.write_state({ mode = "local" })
      assert.is_true(ok)
      assert.equals(path .. ".corrupt", backup)
      put(path, '["second"]')
      ok, _, backup = remote.write_state({ mode = "remote" })
      assert.is_true(ok)
      assert.equals(path .. ".corrupt.2", backup)
      assert.equals("{ first", bytes(path .. ".corrupt"))
      assert.equals('["second"]', bytes(path .. ".corrupt.2"))
      assert.same({ mode = "remote" }, remote.read_state())
    end)

    it("takes a file with a UTF-8 BOM for what it is", function()
      put(remote.state_file(), "\239\187\191" .. '{"repo": "me/data"}')
      local ok, _, backup = remote.write_state({ mode = "remote" })
      assert.is_true(ok)
      assert.is_nil(backup)
      assert.same({ mode = "remote", repo = "me/data" }, remote.read_state())
    end)

    it("is not replaced when it cannot be copied, or not be read", function()
      local path = remote.state_file()
      local saved = package.loaded["lib.nvim.fs.quarantine"]
      package.loaded["lib.nvim.fs.quarantine"] = function(p)
        return p .. ".corrupt", false, "ENOSPC"
      end
      put(path, "{ no room for a copy")
      local ok, err = remote.write_state({ mode = "local" })
      package.loaded["lib.nvim.fs.quarantine"] = saved
      assert.is_false(ok)
      assert.matches("ENOSPC", err)
      assert.equals("{ no room for a copy", bytes(path))

      local good = '{"mode": "remote", "repo": "me/data"}'
      put(path, good)
      local real_read = package.loaded["lib.nvim.fs.read"]
      package.loaded["lib.nvim.fs.read"] = function()
        return nil, "open failed: Permission denied"
      end
      ok, err = remote.write_state({ mode = "local" })
      package.loaded["lib.nvim.fs.read"] = real_read
      assert.is_false(ok)
      assert.matches("Permission denied", err)
      assert.equals(good, bytes(path))
    end)
  end)

  describe("proc.run", function()
    it("blocks outside a coroutine and hands back the result", function()
      answer("git status", { stdout = "M config.json\n" })
      local res = proc.run({ "git", "status" })
      assert.is_true(res.ok)
      assert.equals("M config.json\n", res.stdout)
    end)

    it("suspends a kit.async coroutine until the command is done", function()
      answer("gh api", { stdout = "me\n" })
      local got
      proc.flow(function()
        got = proc.run({ "gh", "api", "user" }).stdout
      end)
      assert.equals("me\n", got)
    end)

    -- An autocommand runs like this since Neovim 0.13. Before, it had a coroutine of its own; `gsub` calls its callback
    -- in the running one on every version.
    it("blocks in a callback that a C function calls inside the flow", function()
      proc.exec = function(_, _, on_done)
        vim.schedule(function()
          on_done({ ok = true, code = 0, stdout = "me\n", stderr = "" })
        end)
      end
      local ok, err, got
      proc.flow(function()
        ok, err = pcall(string.gsub, "x", "x", function()
          got = proc.run({ "gh", "api", "user" }).stdout
        end)
      end)
      proc.exec = fake_exec
      assert.is_true(ok, tostring(err))
      assert.equals("me\n", got)
    end)

    it("runs a real process: exit code, stdout and stderr arrive (the stub-free path)", function()
      proc.exec = real_exec
      local script = tmp .. "/echo.lua"
      vim.fn.writefile({
        "local got = io.stdin:read('*a')",
        "io.stdout:write('in=' .. got)",
        "io.stderr:write('err')",
        "os.exit(got == 'fail' and 3 or 0)",
      }, script)
      local cmd = { vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "-n", "-l", script }
      local bad = proc.run(cmd, { input = "fail", timeout_ms = 30000 })
      local fine = proc.run(cmd, { input = "secret", timeout_ms = 30000 })
      proc.exec = fake_exec
      assert.is_false(bad.ok)
      assert.equals(3, bad.code)
      assert.matches("err", bad.stderr)
      assert.is_true(fine.ok, fine.stderr)
      assert.equals("in=secret", fine.stdout)
    end)

    it("names the first line of what a failed command said", function()
      assert.equals("fatal: no", proc.reason({ ok = false, code = 1, stdout = "", stderr = "fatal: no\nmore" }))
      assert.equals("exit code 3", proc.reason({ ok = false, code = 3, stdout = "", stderr = "" }))
    end)
  end)

  describe("sync", function()
    local real_invalidate, real_refresh, invalidated

    before_each(function()
      vim.fn.mkdir(tmp .. "/vault/.git", "p")
      remote.set_current(remote.resolve({ storage = { repo = "me/data" } }, {}))
      local storage = require("github_stats.storage")
      real_invalidate = storage.invalidate
      invalidated = 0
      storage.invalidate = function()
        invalidated = invalidated + 1
      end
      local digest = require("github_stats.digest")
      real_refresh = digest.refresh_if_stale
      digest.refresh_if_stale = function() end
    end)

    after_each(function()
      require("github_stats.storage").invalidate = real_invalidate
      require("github_stats.digest").refresh_if_stale = real_refresh
    end)

    it("pulls fast-forward only, and drops what was read when something arrived", function()
      local head = 0
      answer("git -C " .. tmp .. "/vault rev-parse HEAD", function()
        head = head + 1
        return { stdout = "sha" .. head }
      end)
      local result
      remote.sync(function(ok, err, changed)
        result = { ok = ok, err = err, changed = changed }
      end, true)
      assert.same({ ok = true, changed = true }, result)
      assert.is_not_nil(call_of("git -C " .. tmp .. "/vault pull --ff-only"))
      assert.is_nil(call_of("git -C " .. tmp .. "/vault commit"))
      assert.equals(1, invalidated)
    end)

    it("commits and pushes a changed config.json first, rebased onto the workflow's commits", function()
      answer("git -C " .. tmp .. "/vault status --porcelain -- config.json", { stdout = " M config.json\n" })
      local done
      remote.sync(function(ok)
        done = ok
      end, true)
      assert.is_true(done)
      local commit = assert(call_of("git -C " .. tmp .. "/vault commit"))
      assert.equals("config.json", commit.cmd[#commit.cmd])
      assert.is_not_nil(call_of("git -C " .. tmp .. "/vault pull --rebase"))
      assert.is_not_nil(call_of("git -C " .. tmp .. "/vault push"))
      assert.equals(0, invalidated)
    end)

    it("stamps a successful sync, so the next start within sync_on_start does not pull again", function()
      local s = remote.current() --[[@as GHStats.Storage]]
      assert.is_nil(remote.last_sync(s))
      remote.sync(nil, true)
      assert.equals(clock, remote.last_sync(s))
      assert.is_false(remote.start_sync_due(s))
    end)

    it("stamps a failed pull too: a pull that always fails does not cost every start again", function()
      answer("git -C " .. tmp .. "/vault pull", { ok = false, code = 1, stderr = "error: untracked files; Aborting" })
      remote.sync(nil, true)
      assert.equals(clock, remote.last_sync(remote.current() --[[@as GHStats.Storage]]))
    end)

    it("does not stamp without a data repository: nothing was attempted", function()
      remote.set_current(nil)
      remote.sync(nil, true)
      assert.is_nil(remote.last_sync(remote.resolve({ storage = { repo = "me/data" } }, {})))
    end)

    it("reports a failed pull and keeps what was there", function()
      answer("git -C " .. tmp .. "/vault pull", { ok = false, code = 1, stderr = "fatal: not possible to fast-forward" })
      local result
      remote.sync(function(ok, err)
        result = { ok = ok, err = err }
      end, true)
      assert.is_false(result.ok)
      assert.matches("fast%-forward", result.err)
      assert.equals(0, invalidated)
    end)

    it("runs one sync at a time: a second caller gets the running one's result, git is asked once", function()
      local pending
      answer("git -C " .. tmp .. "/vault pull", function()
        return { held = true }
      end)
      local real = proc.exec
      proc.exec = function(cmd, opts, on_done)
        if line(cmd):find(" pull ", 1, true) and not pending then
          calls[#calls + 1] = { cmd = cmd, opts = opts }
          pending = function()
            on_done({ ok = true, code = 0, stdout = "", stderr = "" })
          end
          return
        end
        real(cmd, opts, on_done)
      end
      local results = {}
      remote.sync(function(ok)
        results[#results + 1] = ok
      end, true)
      remote.sync(function(ok)
        results[#results + 1] = ok
      end, true)
      assert.same({}, results)
      pending()
      assert.same({ true, true }, results)
      local pulls = 0
      for _, c in ipairs(calls) do
        if line(c.cmd):find(" pull ", 1, true) then
          pulls = pulls + 1
        end
      end
      assert.equals(1, pulls)
      -- and the next one starts afresh
      remote.sync(function(ok)
        results[#results + 1] = ok
      end, true)
      assert.equals(3, #results)
    end)

    it("leaves compacting to the workflow: :GithubStats compact only runs as a dry run", function()
      local retention = require("github_stats.retention")
      local real_run = retention.run_all
      local runs = {}
      retention.run_all = function(opts)
        runs[#runs + 1] = opts.dry_run
        return { archived = 0, compacted_deleted = 0, pruned_deleted = 0, freed_bytes = 0, errors = {} }
      end
      package.loaded["github_stats.bindings.usrcmds.compact"] = nil
      local compact = require("github_stats.bindings.usrcmds.compact")
      compact.execute({ args = "" })
      compact.execute({ args = "dry-run" })
      retention.run_all = real_run
      assert.same({ true }, runs)
    end)

    it("refuses without a data repository", function()
      remote.set_current(remote.resolve({ storage = "local" }, {}))
      local result
      remote.sync(function(ok, err)
        result = { ok = ok, err = err }
      end, true)
      assert.is_false(result.ok)
      assert.matches("setup", result.err)
    end)
  end)

  describe("against a real repository (lib.nvim.git, no network)", function()
    -- The fixture's own commits run with an empty global and no system git config: no signing key, no hooks, no
    -- user identity of the machine, the same on every runner.
    local env

    ---@param args string[]
    ---@param cwd? string
    local function git(args, cwd)
      local cmd = { "git", "-c", "user.name=spec", "-c", "user.email=spec@example.invalid" }
      vim.list_extend(cmd, args)
      local res = vim.system(cmd, { cwd = cwd, env = env, text = true }):wait(30000)
      assert(res.code == 0, table.concat(cmd, " ") .. ": " .. tostring(res.stderr))
    end

    before_each(function()
      proc.exec = real_exec
      remote.git = real_git
      vim.fn.writefile({}, tmp .. "/empty.gitconfig")
      env = { GIT_CONFIG_GLOBAL = tmp .. "/empty.gitconfig", GIT_CONFIG_NOSYSTEM = "1", GIT_TERMINAL_PROMPT = "0" }
      git({ "init", "--quiet", "--bare", "-b", "main", tmp .. "/origin.git" })
      git({ "clone", "--quiet", tmp .. "/origin.git", tmp .. "/writer" })
      vim.fn.writefile({ "{}" }, tmp .. "/writer/config.json")
      git({ "add", "config.json" }, tmp .. "/writer")
      git({ "commit", "--quiet", "-m", "init" }, tmp .. "/writer")
      git({ "push", "--quiet", "origin", "HEAD:main" }, tmp .. "/writer")
      git({ "clone", "--quiet", tmp .. "/origin.git", tmp .. "/vault" })
      remote.set_current(remote.resolve({ storage = { repo = "me/data" } }, {}))
    end)

    ---@return table
    local function sync()
      local result
      remote.sync(function(ok, err, changed)
        result = { ok = ok, err = err, changed = changed }
      end, true)
      vim.wait(30000, function()
        return result ~= nil
      end, 20)
      return assert(result, "sync never answered")
    end

    it("moves an older workflow pin to COLLECT_REF: commit, rebase, push, for real", function()
      -- The plugin's own git calls inherit the process environment: the same empty config, plus an identity in the clone.
      local saved = { vim.env.GIT_CONFIG_GLOBAL, vim.env.GIT_CONFIG_NOSYSTEM }
      vim.env.GIT_CONFIG_GLOBAL, vim.env.GIT_CONFIG_NOSYSTEM = env.GIT_CONFIG_GLOBAL, "1"
      git({ "config", "user.name", "spec" }, tmp .. "/vault")
      git({ "config", "user.email", "spec@example.invalid" }, tmp .. "/vault")
      local s = remote.current() --[[@as GHStats.Storage]]
      vim.fn.mkdir(tmp .. "/vault/.github/workflows", "p")
      vim.fn.writefile({ "env:", '  PLUGIN_REF: "main"' }, remote.workflow_path(s))
      git({ "add", "." }, tmp .. "/vault")
      git({ "commit", "--quiet", "-m", "old workflow" }, tmp .. "/vault")
      git({ "push", "--quiet", "origin", "HEAD:main" }, tmp .. "/vault")
      assert.is_true((remote.workflow_outdated(s)))

      local result
      remote.update_workflow(s, function(ok, err, pushed)
        result = { ok = ok, err = err, pushed = pushed }
      end)
      vim.wait(30000, function()
        return result ~= nil
      end, 20)
      vim.env.GIT_CONFIG_GLOBAL, vim.env.GIT_CONFIG_NOSYSTEM = saved[1], saved[2]

      assert.is_true(result.ok, result.err)
      assert.is_true(result.pushed)
      assert.equals(remote.COLLECT_REF, remote.workflow_ref(s))
      assert.is_false((remote.workflow_outdated(s)))
      git({ "pull", "--quiet", "origin", "main" }, tmp .. "/writer")
      local pushed = table.concat(vim.fn.readfile(tmp .. "/writer/.github/workflows/collect.yml"), "|")
      assert.truthy(pushed:find('PLUGIN_REF: "' .. remote.COLLECT_REF .. '"', 1, true))
    end)

    it("pulls what the workflow pushed, and says when nothing came", function()
      assert.equals("ready", remote.status(remote.current() --[[@as GHStats.Storage]]))
      vim.fn.mkdir(tmp .. "/writer/data", "p")
      vim.fn.writefile({ "{}" }, tmp .. "/writer/data/new.json")
      git({ "add", "data/new.json" }, tmp .. "/writer")
      git({ "commit", "--quiet", "-m", "collect" }, tmp .. "/writer")
      git({ "push", "--quiet", "origin", "HEAD:main" }, tmp .. "/writer")

      local first = sync()
      assert.is_true(first.ok, first.err)
      assert.is_true(first.changed)
      assert.equals(1, vim.fn.filereadable(tmp .. "/vault/data/new.json"))

      local second = sync()
      assert.is_true(second.ok, second.err)
      assert.is_false(second.changed)
    end)

    describe("a clone an interrupted pull left untracked files in", function()
      local saved_env, real_notify, notes

      before_each(function()
        -- The plugin's own git calls inherit the process environment: the fixture's empty config, not the machine's.
        saved_env = { vim.env.GIT_CONFIG_GLOBAL, vim.env.GIT_CONFIG_NOSYSTEM }
        vim.env.GIT_CONFIG_GLOBAL, vim.env.GIT_CONFIG_NOSYSTEM = env.GIT_CONFIG_GLOBAL, "1"
        local config = require("github_stats.config")
        real_notify, notes = config.notify, {}
        config.notify = function(msg, level)
          notes[#notes + 1] = { msg = msg, level = level }
        end
        -- The workflow's collect: two new data files on origin.
        vim.fn.mkdir(tmp .. "/writer/data/me_x/clones", "p")
        vim.fn.writefile({ '{"count":1}' }, tmp .. "/writer/data/me_x/clones/a.json")
        vim.fn.writefile({ '{"count":2}' }, tmp .. "/writer/data/me_x/clones/b.json")
        git({ "add", "data" }, tmp .. "/writer")
        git({ "commit", "--quiet", "-m", "collect" }, tmp .. "/writer")
        git({ "push", "--quiet", "origin", "HEAD:main" }, tmp .. "/writer")
        -- What a pull killed while checking out leaves: origin fetched, HEAD unmoved, its files in the tree untracked.
        git({ "fetch", "--quiet" }, tmp .. "/vault")
        vim.fn.mkdir(tmp .. "/vault/data/me_x/clones", "p")
        vim.fn.writefile({ '{"count":1}' }, tmp .. "/vault/data/me_x/clones/a.json")
        vim.fn.writefile({ '{"count":2}' }, tmp .. "/vault/data/me_x/clones/b.json")
      end)

      after_each(function()
        vim.env.GIT_CONFIG_GLOBAL, vim.env.GIT_CONFIG_NOSYSTEM = saved_env[1], saved_env[2]
        require("github_stats.config").notify = real_notify
      end)

      it("removes them when every one is identical with origin, pulls again and says so", function()
        local s = remote.current() --[[@as GHStats.Storage]]
        local stray = assert(remote.stray_files(s))
        assert.same({ "data/me_x/clones/a.json", "data/me_x/clones/b.json" }, stray.identical)
        assert.same({}, stray.differing)

        local result = sync()
        assert.is_true(result.ok, result.err)
        assert.is_true(result.changed)
        -- tracked now: nothing untracked is left in the way
        local after = assert(remote.stray_files(s))
        assert.same({}, after.identical)
        assert.equals('{"count":2}', vim.fn.readfile(tmp .. "/vault/data/me_x/clones/b.json")[1])
        local said = vim.tbl_map(function(n)
          return n.msg
        end, notes)
        assert.matches("Removed 2 untracked file%(s%)", table.concat(said, "|"))
      end)

      it("removes nothing when one of them differs, and names it", function()
        vim.fn.writefile({ '{"count":99}' }, tmp .. "/vault/data/me_x/clones/b.json")
        -- an untracked file origin does not have is no obstacle and stays out of the count
        vim.fn.writefile({ "mine" }, tmp .. "/vault/notes.txt")
        local s = remote.current() --[[@as GHStats.Storage]]
        local stray = assert(remote.stray_files(s))
        assert.same({ "data/me_x/clones/a.json" }, stray.identical)
        assert.same({ "data/me_x/clones/b.json" }, stray.differing)

        local result = sync()
        assert.is_false(result.ok)
        assert.matches("1 untracked file%(s%)", result.err)
        assert.matches("data/me_x/clones/b.json", result.err, 1, true)
        assert.equals(1, vim.fn.filereadable(tmp .. "/vault/data/me_x/clones/a.json"))
        assert.equals('{"count":99}', vim.fn.readfile(tmp .. "/vault/data/me_x/clones/b.json")[1])
        assert.equals(1, vim.fn.filereadable(tmp .. "/vault/notes.txt"))
      end)

      describe("overlaid by an app's private copy (the Claude app's AppData redirection)", function()
        local saved_base, copy, pulls

        before_each(function()
          saved_base = vim.env.LOCALAPPDATA
          -- The clone lies below LOCALAPPDATA, and a packaged app keeps its own copy of it with an older .git.
          vim.env.LOCALAPPDATA = tmp
          copy = tmp .. "/Packages/Some.App_abc123/LocalCache/Local/vault"
          vim.fn.mkdir(copy .. "/.git", "p")
          pulls = 0
          local git_client = remote.git
          remote.git = setmetatable({
            pull_async = function(...)
              pulls = pulls + 1
              return git_client.pull_async(...)
            end,
          }, { __index = git_client })
        end)

        after_each(function()
          vim.env.LOCALAPPDATA = saved_base
        end)

        it("is found below LOCALAPPDATA in any letter case, and only there", function()
          local s = remote.current() --[[@as GHStats.Storage]]
          assert.equals(copy, remote.shadow(s))
          if vim.fn.has("win32") == 1 then
            -- Windows paths ignore case: the clone's own spelling of the folder still finds the copy
            assert.truthy(remote.shadow(vim.tbl_extend("force", s, { dir = s.dir:upper() })))
          end
          assert.is_nil(remote.shadow(vim.tbl_extend("force", s, { dir = tmp .. "/elsewhere" })))
          vim.env.LOCALAPPDATA = nil
          assert.is_nil(remote.shadow(s))
        end)

        it("refuses to sync: no pull, nothing removed, and says which copy", function()
          local result = sync()
          assert.is_false(result.ok)
          assert.matches("private copy", result.err)
          assert.truthy(result.err:find(copy, 1, true))
          assert.equals(0, pulls)
          assert.equals(1, vim.fn.filereadable(tmp .. "/vault/data/me_x/clones/a.json"))
          local said = table.concat(
            vim.tbl_map(function(n)
              return n.level .. " " .. n.msg
            end, notes),
            "|"
          )
          assert.matches("warn %[github%-stats%] .*private copy", said)
        end)

        it("never heals under it, even when the pull is started directly: the files are the real clone's", function()
          local result
          remote.pull(remote.current() --[[@as GHStats.Storage]], function(ok, err)
            result = { ok = ok, err = err }
          end)
          vim.wait(30000, function()
            return result ~= nil
          end, 20)
          assert(result, "pull never answered")
          assert.is_false(result.ok)
          assert.matches("private copy", result.err)
          assert.equals(1, pulls)
          assert.equals(1, vim.fn.filereadable(tmp .. "/vault/data/me_x/clones/a.json"))
          assert.equals(1, vim.fn.filereadable(tmp .. "/vault/data/me_x/clones/b.json"))
        end)
      end)

      it("only reports an index lock a killed git left, and removes nothing", function()
        vim.fn.delete(tmp .. "/vault/data", "rf")
        vim.fn.writefile({}, tmp .. "/vault/.git/index.lock")
        local s = remote.current() --[[@as GHStats.Storage]]
        assert.equals(tmp .. "/vault/.git/index.lock", remote.index_lock(s))

        local result = sync()
        assert.is_false(result.ok)
        assert.matches("remove .*index%.lock by hand", result.err)
        assert.equals(1, vim.fn.filereadable(tmp .. "/vault/.git/index.lock"))
      end)
    end)

    it("reads the repository's name from the clone's origin when the state has none", function()
      local s = remote.resolve({}, {})
      assert.is_nil(s.repo)
      -- a local path, not github.com: no name to find
      assert.is_nil(remote.repo_of(s))
    end)

    describe("a changed config.json", function()
      local saved

      before_each(function()
        saved = { vim.env.GIT_CONFIG_GLOBAL, vim.env.GIT_CONFIG_NOSYSTEM }
        vim.env.GIT_CONFIG_GLOBAL, vim.env.GIT_CONFIG_NOSYSTEM = env.GIT_CONFIG_GLOBAL, "1"
        git({ "config", "user.name", "spec" }, tmp .. "/vault")
        git({ "config", "user.email", "spec@example.invalid" }, tmp .. "/vault")
      end)

      after_each(function()
        vim.env.GIT_CONFIG_GLOBAL, vim.env.GIT_CONFIG_NOSYSTEM = saved[1], saved[2]
      end)

      ---@param file string
      ---@param text string
      local function workflow_pushes(file, text)
        vim.fn.mkdir(vim.fs.dirname(tmp .. "/writer/" .. file), "p")
        vim.fn.writefile({ text }, tmp .. "/writer/" .. file)
        git({ "add", file }, tmp .. "/writer")
        git({ "commit", "--quiet", "-m", "from elsewhere" }, tmp .. "/writer")
        git({ "push", "--quiet", "origin", "HEAD:main" }, tmp .. "/writer")
      end

      it("is pushed by the next sync when the network was away the first time", function()
        vim.fn.writefile({ '{"repos":["me/a"]}' }, tmp .. "/vault/config.json")
        assert(vim.uv.fs_rename(tmp .. "/origin.git", tmp .. "/offline.git"))
        assert.is_false(sync().ok)
        assert(vim.uv.fs_rename(tmp .. "/offline.git", tmp .. "/origin.git"))
        workflow_pushes("data/new.json", "{}")

        local second = sync()

        assert.is_true(second.ok, second.err)
        assert.equals(1, vim.fn.filereadable(tmp .. "/vault/data/new.json"))
        git({ "pull", "--quiet", "origin", "main" }, tmp .. "/writer")
        assert.equals('{"repos":["me/a"]}', vim.trim(vim.fn.readfile(tmp .. "/writer/config.json")[1]))
      end)

      it("is left alone while a rebase waits for the user", function()
        local vault = tmp .. "/vault"
        vim.fn.writefile({ '{"repos":["me/a"]}' }, vault .. "/config.json")
        git({ "commit", "--quiet", "-am", "own" }, vault)
        workflow_pushes("config.json", '{"repos":["me/b"]}')
        local pull = vim.system({ "git", "pull", "--quiet", "--rebase" }, { cwd = vault, env = env, text = true }):wait(30000)
        assert.are_not.equal(0, pull.code)
        vim.fn.writefile({ '{"repos":["me/a","me/b"]}' }, vault .. "/config.json")

        assert.is_false(sync().ok)

        assert.same({ '{"repos":["me/a","me/b"]}' }, vim.fn.readfile(vault .. "/config.json"))
        assert.equals(1, vim.fn.isdirectory(vault .. "/.git/rebase-merge"))
      end)

      it("does not abort a rebase the user started after the sync looked for one", function()
        local vault = tmp .. "/vault"
        vim.fn.writefile({ '{"repos":["me/a"]}' }, vault .. "/config.json")
        git({ "commit", "--quiet", "-am", "own" }, vault)
        workflow_pushes("config.json", '{"repos":["me/b"]}')
        local started
        remote.git = setmetatable({
          run_async = function(args, opts, on_done)
            return real_git.run_async(args, opts, function(res)
              if args[1] == "rev-list" and not started then
                started = vim.system({ "git", "pull", "--quiet", "--rebase" }, { cwd = vault, env = env }):wait(30000).code
              end
              on_done(res)
            end)
          end,
        }, { __index = real_git })

        assert.is_false(sync().ok)

        assert.are_not.equal(0, started or 0)
        assert.equals(1, vim.fn.isdirectory(vault .. "/.git/rebase-merge"))
      end)

      it("stays readable when another machine changed the same line", function()
        vim.fn.writefile({ '{"repos":["me/a"]}' }, tmp .. "/vault/config.json")
        workflow_pushes("config.json", '{"repos":["me/b"]}')

        local result = sync()

        assert.is_false(result.ok)
        assert.same({ '{"repos":["me/a"]}' }, vim.fn.readfile(tmp .. "/vault/config.json"))
        assert.equals(0, vim.fn.isdirectory(tmp .. "/vault/.git/rebase-merge"))
        local branch = vim.fn.readfile(tmp .. "/vault/.git/HEAD")[1]
        assert.equals("ref: refs/heads/main", branch)
      end)
    end)
  end)

  describe("fetcher in remote mode", function()
    it("pulls instead of fetching: no request, an empty summary", function()
      vim.fn.mkdir(tmp .. "/vault/.git", "p")
      remote.set_current(remote.resolve({ storage = { repo = "me/data" } }, {}))
      local real_api = package.loaded["github_stats.api"]
      local requests = 0
      package.loaded["github_stats.api"] = {
        fetch_metric_async = function()
          requests = requests + 1
        end,
      }
      package.loaded["github_stats.fetcher"] = nil
      local fetcher = require("github_stats.fetcher")
      local summary, repo_result
      fetcher.fetch_all(true, function(s)
        summary = s
      end)
      fetcher.fetch_repo("me/x", function(success, errors)
        repo_result = { success, errors }
      end)
      package.loaded["github_stats.api"] = real_api
      package.loaded["github_stats.fetcher"] = nil
      assert.equals(0, requests)
      assert.same({}, summary.success)
      assert.same({ {}, {} }, repo_result)
      assert.is_not_nil(call_of("git -C " .. tmp .. "/vault pull --ff-only"))
    end)
  end)

  describe("create.scaffold", function()
    it("writes the workflow with every placeholder filled, and takes a history over without its .git", function()
      local seed = tmp .. "/seed"
      vim.fn.mkdir(seed .. "/data/me_x/clones", "p")
      vim.fn.mkdir(seed .. "/.git", "p")
      vim.fn.writefile({ "{}" }, seed .. "/data/me_x/clones/2026-11-01T00-00-00.json")
      vim.fn.writefile({ '{"repos":["me/x"]}' }, seed .. "/config.json")
      vim.fn.writefile({ "x" }, seed .. "/.git/HEAD")
      vim.fn.writefile({ "# mine" }, seed .. "/README.md")

      local dir = tmp .. "/new"
      local ok, err, copied = require("github_stats.remote.create").scaffold(dir, { repo = "me/data", seed_dir = seed })
      assert.is_true(ok, err)
      assert.equals(3, copied)
      assert.equals(0, vim.fn.isdirectory(dir .. "/.git"))
      assert.equals(1, vim.fn.filereadable(dir .. "/data/me_x/clones/2026-11-01T00-00-00.json"))
      assert.same({ '{"repos":["me/x"]}' }, vim.fn.readfile(dir .. "/config.json"))
      assert.same({ "# mine" }, vim.fn.readfile(dir .. "/README.md"))

      local workflow = table.concat(vim.fn.readfile(dir .. "/.github/workflows/collect.yml"), "\n")
      -- Our placeholders are {{UPPER_CASE}}; GitHub's own expressions (${{ secrets.X }}) stay.
      assert.is_nil(workflow:find("{{[%u_]+}}"))
      assert.matches("%${{ secrets%.GH_STATS_TOKEN }}", workflow)
      assert.matches("github_stats%.nvim%.git", workflow)
      assert.matches("%-%-token%-env=GH_STATS_TOKEN", workflow)
      assert.matches("secrets%.GH_STATS_TOKEN", workflow)
      -- pinned, not main: the code that runs with the secret is a tag (and so is the action)
      assert.truthy(workflow:find('PLUGIN_REF: "' .. remote.COLLECT_REF .. '"', 1, true))
      assert.truthy(workflow:find('LIB_REF: "' .. remote.COLLECT_REF .. '"', 1, true))
      assert.truthy(workflow:find("rhysd/action-setup-vim@febef33995d6649302e9d88dda81e071b68f16a7 # v1.6.1", 1, true))
      assert.equals(remote.COLLECT_REF, remote.workflow_ref({ dir = dir }))
    end)

    it("writes a default config.json and the README with the repository's name when there is no history", function()
      local dir = tmp .. "/empty"
      local ok = require("github_stats.remote.create").scaffold(dir, { repo = "me/data" })
      assert.is_true(ok)
      assert.equals("table", type(vim.json.decode(table.concat(vim.fn.readfile(dir .. "/config.json"), "\n")).repos))
      assert.matches("me/data", table.concat(vim.fn.readfile(dir .. "/README.md"), "\n"))
    end)

    it("writes through lib.nvim.fs.write.atomic and leaves no temp file next to the workflow", function()
      local atomic = require("lib.nvim.fs.write.atomic")
      local seen
      package.loaded["lib.nvim.fs.write.atomic"] = function(path, content, opts)
        seen = { path = path, mkdirp = opts and opts.mkdirp }
        return atomic(path, content, opts)
      end
      local dir = tmp .. "/atomic"
      local ok, err = require("github_stats.remote.create").write_workflow(dir, "me/data")
      package.loaded["lib.nvim.fs.write.atomic"] = atomic
      assert.is_true(ok, err)
      assert.equals(dir .. "/.github/workflows/collect.yml", seen and seen.path)
      assert.is_true(seen and seen.mkdirp)
      assert.same({ "collect.yml" }, vim.fn.readdir(dir .. "/.github/workflows"))
    end)

    it("refuses a name that is not owner/name", function()
      local ok, err = require("github_stats.remote.create").scaffold(tmp .. "/x", { repo = "data" })
      assert.is_false(ok)
      assert.matches("not a repository name", assert(err))
    end)
  end)

  describe("create.copy_tree", function()
    local create, seed, dir

    before_each(function()
      create = require("github_stats.remote.create")
      seed, dir = tmp .. "/seed", tmp .. "/new"
      vim.fn.mkdir(seed .. "/data", "p")
      vim.fn.mkdir(dir .. "/data", "p")
      vim.fn.writefile({ "new" }, seed .. "/data/a.json")
    end)

    it("leaves the old file, or none, when a copy breaks off", function()
      local loop = vim.uv or vim.loop
      local real = loop.fs_copyfile
      for _, old in ipairs({ true, false }) do
        os.remove(dir .. "/data/a.json")
        if old then
          vim.fn.writefile({ "old" }, dir .. "/data/a.json")
        end
        -- a disk that is full after the first bytes
        loop.fs_copyfile = function(_, target)
          vim.fn.writefile({ "n" }, target, "b")
          return nil, "ENOSPC: no space left on device", "ENOSPC"
        end
        local ran, copied, err = pcall(create.copy_tree, seed, dir)
        loop.fs_copyfile = real
        assert.is_true(ran, copied)
        assert.equals(0, copied)
        assert.matches("copying data/a%.json failed: ENOSPC", err)
        assert.same(old and { "a.json" } or {}, vim.fn.readdir(dir .. "/data"))
        if old then
          assert.same({ "old" }, vim.fn.readfile(dir .. "/data/a.json"))
        end
      end
    end)

    it("replaces a file that is there, with the mode of the new one, and keeps a link one", function()
      vim.fn.writefile({ "linked" }, seed .. "/data/b.json")
      vim.fn.writefile({ "old" }, dir .. "/data/a.json")
      vim.fn.writefile({ "old" }, dir .. "/real.json")
      local loop = vim.uv or vim.loop
      loop.fs_chmod(seed .. "/data/a.json", 384) -- 0600
      local linked = loop.fs_symlink(dir .. "/real.json", dir .. "/data/b.json")
      assert.equals(2, (create.copy_tree(seed, dir)))
      assert.same({ "new" }, vim.fn.readfile(dir .. "/data/a.json"))
      if vim.fn.has("win32") == 0 then
        assert.equals(384, loop.fs_stat(dir .. "/data/a.json").mode % 512)
      end
      if linked then -- Windows makes links for an administrator only
        assert.equals("link", loop.fs_lstat(dir .. "/data/b.json").type)
        assert.same({ "linked" }, vim.fn.readfile(dir .. "/real.json"))
      end
    end)
  end)

  describe("create.scaffold with a token file in the folder to take over", function()
    it("copies the history but no token: not the configured token_file, not a file named like one", function()
      local seed, dir = tmp .. "/seed", tmp .. "/new"
      vim.fn.mkdir(seed .. "/data/me_api_token/clones", "p")
      vim.fn.writefile({ "{}" }, seed .. "/data/me_api_token/clones/2026-11-01T00-00-00.json")
      for _, name in ipairs({ "secret.txt", ".github_token", "gh.token", "work_token", "GitHub-Token.txt", ".env", ".env.local" }) do
        vim.fn.writefile({ "invented-not-a-token" }, seed .. "/" .. name)
      end
      local config = require("github_stats.config")
      config.init({ config_dir = seed, token_source = "file", token_file = seed .. "/secret.txt" })

      local ok, err, copied = require("github_stats.remote.create").scaffold(dir, { repo = "me/data", seed_dir = seed })

      config.init({ config_dir = tmp .. "/cfg" })
      assert.is_true(ok, err)
      assert.equals(1, vim.fn.filereadable(dir .. "/data/me_api_token/clones/2026-11-01T00-00-00.json"))
      for _, name in ipairs({ "secret.txt", ".github_token", "gh.token", "work_token", "GitHub-Token.txt", ".env", ".env.local" }) do
        assert.equals(0, vim.fn.filereadable(dir .. "/" .. name), name .. " was copied into the data repository")
      end
      assert.equals(2, copied, "the history file and the config.json of the seed")
    end)
  end)

  describe("create.create", function()
    it("commits and creates the private repository with gh, pushing the first commit", function()
      local dir = tmp .. "/made"
      local ok, err = require("github_stats.remote.create").create({ repo = "me/data", dir = dir })
      assert.is_true(ok, err)
      local gh = assert(call_of("gh repo create me/data"))
      assert.truthy(vim.tbl_contains(gh.cmd, "--private"))
      assert.truthy(vim.tbl_contains(gh.cmd, "--push"))
      assert.is_not_nil(call_of("git -C " .. dir .. " commit"))
      assert.is_nil(vim.uv.fs_stat(dir .. MARKER), "a finished repository carries no marker")
    end)

    it("marks the folder before git init, so a quit while gh runs leaves no clone that reads as ready", function()
      local dir = tmp .. "/vault"
      local marked_at_init
      answer("git -C " .. dir .. " init", function()
        marked_at_init = vim.uv.fs_stat(dir .. MARKER) ~= nil
        vim.fn.mkdir(dir .. "/.git", "p")
        return {}
      end)
      -- gh never answers: the editor is gone, nothing after it runs
      local asked = false
      proc.exec = function(cmd, opts, on_done)
        if cmd[1] == "gh" then
          asked = true
          return
        end
        fake_exec(cmd, opts, on_done)
      end
      local returned = false
      proc.flow(function()
        require("github_stats.remote.create").create({ repo = "me/data", dir = dir })
        returned = true
      end)
      proc.exec = fake_exec

      assert.is_true(asked)
      assert.is_false(returned)
      assert.is_true(marked_at_init)
      assert.equals("interrupted", remote.status(remote.resolve({}, {})))
    end)

    it("refuses a folder that already has files", function()
      vim.fn.mkdir(tmp .. "/full", "p")
      vim.fn.writefile({ "x" }, tmp .. "/full/x")
      local ok, err = require("github_stats.remote.create").create({ repo = "me/data", dir = tmp .. "/full" })
      assert.is_false(ok)
      assert.matches("not empty", assert(err))
      assert.is_nil(call_of("gh repo create"))
    end)

    it("leaves no folder that reads as a clone in use when gh cannot create the repository", function()
      local seed = tmp .. "/seed"
      vim.fn.mkdir(seed .. "/data", "p")
      vim.fn.writefile({ "{}" }, seed .. "/data/day.json")
      local dir = tmp .. "/vault"
      answer("git -C " .. dir .. " init", function()
        vim.fn.mkdir(dir .. "/.git/objects", "p")
        vim.fn.writefile({ "x" }, dir .. "/.git/objects/blob")
        assert(vim.uv.fs_chmod(dir .. "/.git/objects/blob", 292)) -- 0444: git's objects are read-only
        return {}
      end)
      answer(own_origin(), { ok = false, code = 2, stderr = "error: No such remote 'origin'" })
      answer("gh repo create", { ok = false, code = 1, stderr = "GraphQL: Name already exists" })

      local ok, err = require("github_stats.remote.create").create({ repo = "me/data", dir = dir, seed_dir = seed })

      assert.is_false(ok)
      assert.matches("Name already exists", assert(err))
      assert.equals("unset", remote.status(remote.resolve({}, {})))
      assert.equals(0, vim.fn.isdirectory(dir))
      assert.equals(1, vim.fn.filereadable(seed .. "/data/day.json"))
    end)

    it("takes back only what it wrote: a file added or changed while gh ran stays", function()
      local dir = tmp .. "/vault"
      vim.fn.mkdir(dir, "p")
      answer(own_origin(), { ok = false, code = 2, stderr = "error: No such remote 'origin'" })
      answer("gh repo create", function()
        vim.fn.mkdir(dir .. "/.git", "p")
        vim.fn.writefile({ "mine" }, dir .. "/.github/notes.txt")
        vim.fn.writefile({ '{"repos":["me/changed-by-hand"]}' }, dir .. "/config.json")
        return { ok = false, code = 1, stderr = "HTTP 401" }
      end)

      assert.is_false((require("github_stats.remote.create").create({ repo = "me/data", dir = dir })))

      assert.same({ "mine" }, vim.fn.readfile(dir .. "/.github/notes.txt"))
      assert.same({ '{"repos":["me/changed-by-hand"]}' }, vim.fn.readfile(dir .. "/config.json"))
      local left = vim.fn.readdir(dir)
      table.sort(left)
      assert.same({ ".github", "config.json" }, left)
      assert.same({ "notes.txt" }, vim.fn.readdir(dir .. "/.github"))
    end)

    it("leaves an empty folder that was there before", function()
      local dir = tmp .. "/vault"
      vim.fn.mkdir(dir, "p")
      answer(own_origin(), { ok = false, code = 2, stderr = "error: No such remote 'origin'" })
      answer("gh repo create", { ok = false, code = 1, stderr = "HTTP 401" })

      assert.is_false((require("github_stats.remote.create").create({ repo = "me/data", dir = dir })))

      assert.equals(1, vim.fn.isdirectory(dir))
      assert.same({}, vim.fn.readdir(dir))
    end)

    it("keeps the folder when only the push failed: the repository exists", function()
      local dir = tmp .. "/vault"
      answer(own_origin(), { stdout = "https://github.com/me/data.git" })
      answer("gh repo create", { ok = false, code = 1, stderr = "failed to push" })

      assert.is_false((require("github_stats.remote.create").create({ repo = "me/data", dir = dir })))

      assert.equals(1, vim.fn.filereadable(dir .. "/config.json"))
      -- not pushed, so not in use yet: the guide finishes it
      assert.equals("interrupted", remote.status(remote.resolve({}, {})))
    end)
  end)

  describe("wizard", function()
    local wizard, notes, questions, picks, real_reload, reloads, real_token, real_executable

    before_each(function()
      wizard = require("github_stats.remote.wizard")
      notes, questions, picks, reloads = {}, {}, {}, 0
      wizard.ui = {
        select = function(opts)
          questions[#questions + 1] = opts.title
          local idx = table.remove(picks, 1)
          return idx and opts.selection[idx] or nil, idx
        end,
        input = function(opts)
          questions[#questions + 1] = opts.prompt
          return opts.default, false
        end,
        confirm = function(opts)
          questions[#questions + 1] = opts.question
          local a = table.remove(picks, 1)
          return a
        end,
        note = function(opts)
          notes[#notes + 1] = table.concat(opts.message, "\n")
        end,
      }
      local gs = require("github_stats")
      real_reload = gs.reload_storage
      gs.reload_storage = function()
        reloads = reloads + 1
      end
      local config = require("github_stats.config")
      real_token = config.get_token
      config.get_token = function()
        return "tok-123", nil
      end
      real_executable = vim.fn.executable
      vim.fn.executable = function(name)
        if name == "gh" then
          return 1
        end
        return real_executable(name)
      end
      answer("gh api user", { stdout = "me\n" })
      remote.set_current(remote.resolve({}, {}))
    end)

    after_each(function()
      require("github_stats").reload_storage = real_reload
      require("github_stats.config").get_token = real_token
      vim.fn.executable = real_executable
    end)

    it("remembers 'later' and does not open by itself again", function()
      picks = { 3 }
      wizard.open({ auto = true })
      assert.is_true(remote.read_state().deferred)
      assert.is_false(wizard.should_auto_open(remote.resolve({}, nil)))
    end)

    it("does not take a gh of the current folder for an installed one", function()
      -- `executable()` says yes for it on Windows (as the stand-in above does), lib.nvim never starts it
      local lib = "lib.nvim.cross.executable"
      local real = package.loaded[lib]
      package.loaded[lib] = setmetatable({
        installed = function(name)
          return name ~= "gh"
        end,
      }, { __index = require(lib) })
      local ok, err = pcall(function()
        picks = { 1 }
        wizard.open()
        assert.matches("cli.github.com", notes[#notes])

        remote.set_current(remote.resolve({ storage = { repo = "me/data", dir = tmp .. "/vault" } }, {}))
        local message
        remote.dispatch(function(_, why)
          message = why
        end)
        assert.matches("not installed", message)

        remote.clone({ repo = "me/data", dir = tmp .. "/fresh/vault" }, function() end)
      end)
      package.loaded[lib] = real
      assert(ok, err)
      assert.is_nil(call_of("gh"))
      assert.is_not_nil(call_of("git clone --quiet https://github.com/me/data.git"))
    end)

    it("switches this machine to local mode", function()
      picks = { 2 }
      wizard.open()
      assert.equals("local", remote.read_state().mode)
      assert.equals(1, reloads)
      assert.is_nil(call_of("gh"))
    end)

    it("says when the answer cannot be saved, and changes nothing", function()
      vim.fn.mkdir(remote.state_file(), "p") -- a folder where the file should be
      picks = { 2 }
      wizard.open()
      assert.equals(0, reloads)
      assert.matches("could not be saved", notes[#notes])
    end)

    it("clones an existing data repository, sets the secret through stdin, starts the workflow", function()
      answer("gh repo view me/" .. remote.DEFAULT_REPO_NAME, { ok = true })
      answer("gh secret list", { stdout = "[]" })
      answer("gh repo clone", function(cmd)
        vim.fn.mkdir(cmd[5] .. "/.git", "p")
        return {}
      end)
      picks = { 1, true, "Use my token", true }
      wizard.open()

      local state = remote.read_state()
      assert.equals("remote", state.mode)
      assert.equals("me/" .. remote.DEFAULT_REPO_NAME, state.repo)
      assert.equals(1, reloads)

      local secret = assert(call_of("gh secret set " .. remote.SECRET_NAME))
      assert.equals("tok-123", secret.opts.input)
      assert.is_nil(line(secret.cmd):find("tok-123", 1, true))
      assert.is_not_nil(call_of("gh workflow run " .. remote.WORKFLOW_FILE))
      assert.matches("Remote mode is set up", notes[#notes])
    end)

    ---@return table
    local function written_config()
      return vim.json.decode(table.concat(vim.fn.readfile(tmp .. "/vault/config.json"), "\n"))
    end

    it("creates a new data repository that tracks the login's public repositories, not the plugin author's", function()
      answer("gh repo view", { ok = false, code = 1, stderr = "not found" })
      picks = { 1, 1, true, "I set it myself" }
      wizard.open()
      assert.is_not_nil(call_of("gh repo create me/" .. remote.DEFAULT_REPO_NAME))
      local cfg = written_config()
      assert.same({ "me" }, cfg.watch_users)
      assert.is_false(cfg.watch_forks, "a new data repository starts without forks")
      assert.same({}, cfg.repos)
      assert.equals("remote", remote.read_state().mode)
    end)

    it("creates one with a typed list, and refuses a name that is not owner/name", function()
      answer("gh repo view", { ok = false, code = 1, stderr = "not found" })
      local typed = "me/a, me/b"
      local default_input = wizard.ui.input
      wizard.ui.input = function(opts)
        if opts.prompt:find("comma", 1, true) then
          return typed, false
        end
        return default_input(opts)
      end
      picks = { 1, 2, true, "I set it myself" }
      wizard.open()
      assert.same({ "me/a", "me/b" }, written_config().repos)

      vim.fn.delete(tmp .. "/vault", "rf")
      remote.write_state({ mode = false, repo = false, dir = false })
      calls = {}
      typed = "me/a, nonsense"
      picks = { 1, 2 }
      wizard.open()
      assert.matches("Not owner/name: nonsense", notes[#notes])
      assert.is_nil(call_of("gh repo create"))
    end)

    it("finishes an interrupted setup whose folder has its origin: push, never forced", function()
      leave_unfinished()
      answer(own_origin(), { stdout = "https://github.com/me/data.git" })
      answer("git -C " .. tmp .. "/vault remote get-url origin", { stdout = "https://github.com/me/data.git" })
      answer("gh secret list", { stdout = '[{"name":"GH_STATS_TOKEN"}]' })
      picks = { 1, false }
      wizard.open()

      local push = assert(call_of(own_push()))
      assert.equals(own_push() .. " --quiet -u origin main", line(push.cmd))
      assert.is_nil(call_of("gh repo create"))
      assert.equals(0, vim.fn.filereadable(tmp .. "/vault" .. MARKER))
      assert.equals("me/data", remote.read_state().repo)
    end)

    it("keeps the marker when that push fails, and remembers nothing", function()
      leave_unfinished()
      answer(own_origin(), { stdout = "https://github.com/me/data.git" })
      answer(own_push(), { ok = false, code = 1, stderr = "remote rejected" })
      picks = { 1 }
      wizard.open()

      assert.equals(1, vim.fn.filereadable(tmp .. "/vault" .. MARKER))
      assert.is_nil(remote.read_state().repo)
      assert.matches("remote rejected", notes[#notes])
    end)

    it("offers to set the folder aside when the push can never work, and deletes nothing", function()
      leave_unfinished()
      vim.fn.writefile({ "mine" }, tmp .. "/vault/notes.txt")
      answer(own_origin(), { stdout = "https://github.com/me/data.git" })
      answer(own_push(), { ok = false, code = 1, stderr = "repository not found" })
      answer("gh repo view", { ok = false, code = 1, stderr = "not found" })
      picks = { 1, true, 1, true, "I set it myself" }
      wizard.open()

      assert.same({ "mine" }, vim.fn.readfile(tmp .. "/vault.interrupted/notes.txt"))
      assert.equals(1, vim.fn.filereadable(tmp .. "/vault.interrupted" .. MARKER))
      assert.is_not_nil(call_of("gh repo create me/" .. remote.DEFAULT_REPO_NAME))
    end)

    it("sets an interrupted setup without an origin aside, deletes nothing, and creates anew", function()
      leave_unfinished()
      vim.fn.writefile({ "mine" }, tmp .. "/vault/notes.txt")
      vim.fn.mkdir(tmp .. "/vault.interrupted", "p") -- from an earlier time: not to be touched
      answer(own_origin(), { ok = false, code = 2, stderr = "error: No such remote 'origin'" })
      answer("gh repo view", { ok = false, code = 1, stderr = "not found" })
      picks = { 1, true, 1, true, "I set it myself" }
      wizard.open()

      assert.same({ "mine" }, vim.fn.readfile(tmp .. "/vault.interrupted.2/notes.txt"))
      assert.equals(1, vim.fn.filereadable(tmp .. "/vault.interrupted.2" .. MARKER))
      assert.same({}, vim.fn.readdir(tmp .. "/vault.interrupted"))
      assert.is_not_nil(call_of("gh repo create me/" .. remote.DEFAULT_REPO_NAME))
      assert.equals("ready", remote.status(remote.resolve({}, nil)))
    end)

    it("leaves an interrupted setup where it is when the user says no, also on a machine set to local", function()
      leave_unfinished()
      remote.set_current(remote.resolve({}, { mode = "local" }))
      answer(own_origin(), { ok = false, code = 2, stderr = "error: No such remote 'origin'" })
      picks = { 1, false }
      wizard.open()

      assert.matches("was interrupted", questions[#questions])
      assert.equals(1, vim.fn.filereadable(tmp .. "/vault" .. MARKER))
      assert.is_nil(call_of("gh repo create"))
      assert.is_nil(remote.read_state().repo)
    end)

    it("does not clone an empty repository", function()
      answer("gh repo view", { stdout = '{"isEmpty":true,"name":"data"}' })
      picks = { 1, true }
      wizard.open()

      assert.is_nil(call_of("gh repo clone"))
      assert.matches("exists but is empty", notes[#notes])
    end)

    it("offers to move an older workflow pin, and leaves it when declined", function()
      vim.fn.mkdir(tmp .. "/vault/.git", "p")
      vim.fn.mkdir(tmp .. "/vault/.github/workflows", "p")
      vim.fn.writefile({ '  PLUGIN_REF: "main"' }, tmp .. "/vault/.github/workflows/collect.yml")
      remote.set_current(remote.resolve({ storage = { repo = "me/data" } }, {}))
      answer("git -C " .. tmp .. "/vault status --porcelain -- .github", { stdout = " M .github/workflows/collect.yml" })
      answer("gh secret list", { stdout = '[{"name":"GH_STATS_TOKEN"}]' })
      picks = { true, false }
      wizard.open()
      assert.matches("runs github_stats.nvim at main", questions[1])
      assert.equals(remote.COLLECT_REF, remote.workflow_ref(remote.current() --[[@as GHStats.Storage]]))
      assert.is_not_nil(call_of("git -C " .. tmp .. "/vault commit --quiet -m workflow:"))
      assert.is_not_nil(call_of("git -C " .. tmp .. "/vault push"))

      -- declined: nothing is written
      vim.fn.writefile({ '  PLUGIN_REF: "main"' }, tmp .. "/vault/.github/workflows/collect.yml")
      calls, questions = {}, {}
      picks = { false, false }
      wizard.open()
      assert.equals("main", remote.workflow_ref(remote.current() --[[@as GHStats.Storage]]))
      assert.is_nil(call_of("git -C " .. tmp .. "/vault commit"))
    end)

    it("explains how to log in when gh cannot", function()
      answer("gh api user", { ok = false, code = 1, stderr = "not logged in" })
      picks = { 1 }
      wizard.open()
      assert.matches("gh auth login", notes[#notes])
      assert.is_nil(remote.read_state().mode)
    end)

    it("takes the history over from a data_dir outside config_dir", function()
      local cfg, history = tmp .. "/cfg", tmp .. "/history"
      vim.fn.mkdir(cfg, "p")
      vim.fn.mkdir(history .. "/me_x/clones", "p")
      vim.fn.writefile({ '{"repos":["me/x"]}' }, cfg .. "/config.json")
      vim.fn.writefile({ "{}" }, history .. "/me_x/clones/2026-11-01T00-00-00.json")
      local config = require("github_stats.config")
      config.init({ config_dir = cfg, data_dir = history })
      answer("gh repo view", { ok = false, code = 1, stderr = "not found" })
      picks = { 1, "Take it over", true, "I set it myself" }

      wizard.open()

      config.init({ config_dir = cfg })
      assert.equals(1, vim.fn.filereadable(tmp .. "/vault/data/me_x/clones/2026-11-01T00-00-00.json"))
      assert.equals(1, vim.fn.filereadable(tmp .. "/vault/config.json"))
      local asked = table.concat(questions, "\n"):gsub("\\", "/")
      assert.is_truthy(asked:find(history, 1, true), "the question names the folder of the history")
    end)

    it("shows how to set the secret when the user does it", function()
      answer("gh repo view", { ok = true })
      answer("gh secret list", { stdout = "[]" })
      answer("gh repo clone", function(cmd)
        vim.fn.mkdir(cmd[5] .. "/.git", "p")
        return {}
      end)
      picks = { 1, true, "I set it myself" }
      wizard.open()
      assert.is_nil(call_of("gh secret set"))
      assert.is_nil(call_of("gh workflow run"))
      assert.matches("gh secret set GH_STATS_TOKEN", notes[#notes])
    end)

    it("opens by itself only in remote mode with nothing decided, and with a UI", function()
      local s = remote.resolve({}, {})
      -- headless: no UI
      assert.is_false(wizard.should_auto_open(s))
      local real_uis = vim.api.nvim_list_uis
      vim.api.nvim_list_uis = function()
        return { {} }
      end
      local unset = wizard.should_auto_open(s)
      leave_unfinished()
      local interrupted = wizard.should_auto_open(remote.resolve({}, { repo = "me/data" }))
      local explicit = wizard.should_auto_open(remote.resolve({ storage = "remote" }, {}))
      local deferred = wizard.should_auto_open(remote.resolve({}, { deferred = true }))
      vim.api.nvim_list_uis = real_uis
      assert.is_true(unset)
      assert.is_true(interrupted)
      assert.is_false(explicit)
      assert.is_false(deferred)
    end)
  end)
end)
